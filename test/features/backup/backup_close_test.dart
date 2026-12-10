import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/networth/domain/close_record.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_close.dart';
import '../../helpers/synthetic_history.dart';

// Restore rules of `networth_snapshots` (D-068 a, TASK-118). Synthetic data
// only.

const _password = 'correct horse battery staple';
typedef _Json = Map<String, Object?>;

void main() {
  late _Side source;
  late _Side target;
  late Uint8List backup;
  late _Unlocked unlocked;
  late String before;

  setUpAll(() async {
    source = await _Side.create();
    await seedSyntheticHistory(source.db, months: 12);
    backup = await source.service.export(passphrase: _password);
    unlocked = await _Unlocked.open(backup);
  });
  tearDownAll(() => source.close());
  setUp(() async {
    target = await _Side.create();
    final mine = syntheticCloseRecords(months: 1).single;
    await target.db.customStatement(
      'INSERT INTO networth_snapshots (month, totals_json, closed_at) '
      'VALUES (?, ?, ?)',
      [mine['month'], mine['totals_json'], '2020-01-01T00:00:00.000Z'],
    );
    before = await _snapshot(target.db);
  });
  tearDown(() => target.close());

  test('synthetic close rows cover every state and parse strictly', () {
    final rows = syntheticCloseRecords(months: 60);
    expect(rows.map((r) => r['month']), ['2021-04', '2021-05', '2021-06']);
    final totals = [
      for (final r in rows) CloseTotals.tryParse(r['totals_json']! as String)!,
    ];
    expect(totals[0].flags.isClean, isTrue);
    expect(totals[0].investmentsByCategory, isNotEmpty);
    expect(totals[1].liabilitiesByAccountType, isNotEmpty);
    expect(totals[1].flags.missingStatementMonths, 1);
    expect(totals[2].flags.unknownValues, isTrue);
    expect(totals[2].categoriesWithUnknown, hasLength(1));
    expect(totals[2].investmentsAsOf!.isBefore(totals[2].date), isTrue);
    expect(syntheticCloseRecords(months: 2), hasLength(2));
  });

  test('the synthetic history round-trips networth_snapshots', () async {
    await target.service.restore(bytes: backup, passphrase: _password);
    final rows = await _rows(target.db);
    expect(rows, hasLength(3));
    expect(rows, await _rows(source.db));
    final names = (unlocked.json['tables']! as _Json).keys.toList();
    expect(names[names.indexOf('budgets') + 1], 'networth_snapshots');
  });

  final attacks = <String, void Function(_Json)>{
    'month 2024-13': (p) => _row(p, 0)['month'] = '2024-13',
    'month 2021-4': (p) => _row(p, 0)['month'] = '2021-4',
    'month 0000-01': (p) => _row(p, 0)['month'] = '0000-01',
    'closed_at without Z': (p) =>
        _row(p, 0)['closed_at'] = '2021-05-02T10:00:00.000',
    'closed_at with an offset': (p) =>
        _row(p, 0)['closed_at'] = '2021-05-02T10:00:00.000+05:30',
    'totals version 2': (p) => _totals(p, 0, (t) => t['version'] = 2),
    'totals with a broken identity': (p) =>
        _totals(p, 0, (t) => t['netWorth'] = (t['netWorth']! as int) + 1),
    'totals dated before the month end': (p) =>
        _totals(p, 1, (t) => t['date'] = '2021-05-30'),
    'totals of another month': (p) => _row(p, 1)['month'] = '2021-07',
    'totals with an extra key': (p) => _totals(p, 0, (t) => t['extra'] = 0),
    'totals that are not an object': (p) => _row(p, 0)['totals_json'] = '[]',
    // CL-3: both still parse; only the canonical byte check refuses them.
    'totals with a duplicate key': (p) {
      final raw = _row(p, 0)['totals_json']! as String;
      final edited = '{"version":2,${raw.substring(1)}';
      expect(CloseTotals.tryParse(edited), isNotNull);
      _row(p, 0)['totals_json'] = edited;
    },
    'totals with non-canonical whitespace': (p) {
      final raw = _row(p, 0)['totals_json']! as String;
      final edited = raw.replaceFirst('":', '": ');
      expect(edited, isNot(raw));
      expect(CloseTotals.tryParse(edited), isNotNull);
      _row(p, 0)['totals_json'] = edited;
    },
    'a duplicate (owner, month)': (p) {
      _row(p, 1)['month'] = _row(p, 0)['month'];
      _row(p, 1)['totals_json'] = _row(p, 0)['totals_json'];
    },
  };
  for (final attack in attacks.entries) {
    test('refused with invalidData: ${attack.key}', () async {
      final json = unlocked.clone();
      attack.value(json);
      await expectLater(
        target.service.restore(
          bytes: await unlocked.seal(json),
          passphrase: _password,
        ),
        throwsA(
          isA<BackupException>().having(
            (e) => e.code,
            'code',
            BackupError.invalidData,
          ),
        ),
      );
      expect(await _snapshot(target.db), before);
    });
  }
}

_Json _row(_Json p, int index) =>
    (((p['tables']! as _Json)['networth_snapshots']! as _Json)['rows']!
            as List<Object?>)[index]!
        as _Json;

/// Edits the decoded `totals_json` of row [index] and writes it back.
void _totals(_Json p, int index, void Function(_Json totals) edit) {
  final row = _row(p, index);
  final totals = jsonDecode(row['totals_json']! as String) as _Json;
  edit(totals);
  row['totals_json'] = jsonEncode(totals);
}

Future<List<Map<String, Object?>>> _rows(AppDatabase db) async => [
  for (final row
      in await db
          .customSelect(
            'SELECT * FROM networth_snapshots ORDER BY owner_id, month',
          )
          .get())
    row.data,
];

/// Every table's rows, order-independent.
Future<String> _snapshot(AppDatabase db) async {
  final tables = <String, Object?>{};
  for (final table in db.allTables) {
    final name = table.actualTableName;
    final rows = [
      for (final row in await db.customSelect('SELECT * FROM "$name"').get())
        jsonEncode(row.data),
    ]..sort();
    tables[name] = rows;
  }
  return jsonEncode(tables);
}

final class _Side {
  _Side(this.root, this.db, this.service);
  final Directory root;
  final AppDatabase db;
  final BackupService service;

  static Future<_Side> create() async {
    final root = await Directory.systemTemp.createTemp('backup-close-test-');
    final db = AppDatabase(NativeDatabase.memory());
    final files = EncryptedFileStore(
      directory: Directory('${root.path}/attachments'),
      keyStore: InMemoryKeyStore(),
    );
    return _Side(root, db, BackupService(database: db, files: files));
  }

  Future<void> close() async {
    await db.close();
    await root.delete(recursive: true);
  }
}

/// Decrypts a backup with the test passphrase and re-seals edited payloads,
/// so each attack is authenticated and reaches validation.
final class _Unlocked {
  _Unlocked(this.header, this.key, this.json);
  final Uint8List header;
  final SecretKey key;
  final _Json json;

  static Future<_Unlocked> open(Uint8List backup) async {
    final key =
        await Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: BackupService.pbkdf2Iterations,
          bits: 256,
        ).deriveKey(
          secretKey: SecretKey(utf8.encode(_password)),
          nonce: backup.sublist(12, 28),
        );
    final header = Uint8List.fromList(backup.sublist(0, 46));
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(
        backup.sublist(46, backup.length - 16),
        nonce: backup.sublist(28, 40),
        mac: Mac(backup.sublist(backup.length - 16)),
      ),
      secretKey: key,
      aad: header,
    );
    return _Unlocked(header, key, jsonDecode(utf8.decode(clear)) as _Json);
  }

  _Json clone() => jsonDecode(jsonEncode(json)) as _Json;

  Future<Uint8List> seal(_Json value) async {
    final bytes = utf8.encode(jsonEncode(value));
    final nextHeader = Uint8List.fromList(header)
      ..setRange(28, 40, AesGcm.with256bits().newNonce());
    ByteData.sublistView(nextHeader).setUint32(40, bytes.length);
    final box = await AesGcm.with256bits().encrypt(
      bytes,
      secretKey: key,
      nonce: nextHeader.sublist(28, 40),
      aad: nextHeader,
    );
    return Uint8List.fromList([
      ...nextHeader,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }
}
