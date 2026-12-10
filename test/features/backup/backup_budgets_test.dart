import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_budgets.dart';
import '../../helpers/synthetic_history.dart';

// Restore rules of `budget_templates` and `budgets` (D-065 a, TASK-100).
// Synthetic data only.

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
    for (final sql in [
      "INSERT INTO categories (id, name) VALUES ('mine', 'Mine')",
      "INSERT INTO budget_templates (category_id, amount_paise) VALUES ('mine', 5)",
      "INSERT INTO budgets (month, category_id, planned_paise) VALUES ('2020-01', 'mine', 5)",
    ]) {
      await target.db.customStatement(sql);
    }
    before = await _snapshot(target.db);
  });
  tearDown(() => target.close());

  test('the synthetic history round-trips both budget tables', () async {
    await target.service.restore(bytes: backup, passphrase: _password);
    for (final table in ['budget_templates', 'budgets']) {
      final rows = await _rows(target.db, table);
      expect(rows, isNotEmpty, reason: table);
      expect(rows, await _rows(source.db, table), reason: table);
    }
    // Rows of an archived category are valid in a backup.
    final archived = await target.db
        .customSelect(
          'SELECT COUNT(*) AS n FROM budgets b JOIN categories c '
          'ON c.id = b.category_id WHERE c.archived = 1',
        )
        .getSingle();
    expect(archived.read<int>('n'), 9);
  });

  test(
    'synthetic budgets cover a zero plan, a hand edit and archived history',
    () {
      final data = syntheticBudgets(months: 60);
      expect(data.templates, hasLength(5));
      expect(data.budgets, hasLength(60 * 4 + 9));
      int planned(String month, String id) =>
          data.budgets.singleWhere(
                (r) => r['month'] == month && r['category_id'] == id,
              )['planned_paise']!
              as int;
      expect(planned('2024-02', 'food'), 2000000);
      expect(planned('2024-03', 'food'), 1500000);
      expect(planned('2022-01', 'other'), 0);
      expect(planned('2021-12', 'syn-cat-archived'), 100000);
      expect(
        data.budgets.where(
          (r) =>
              r['category_id'] == 'syn-cat-archived' &&
              (r['month']! as String).compareTo('2021-12') > 0,
        ),
        isEmpty,
      );
      expect(syntheticBudgets(months: 3).budgets, hasLength(3 * 5));
    },
  );

  final attacks = <String, void Function(_Json)>{
    'template on a child category': (p) =>
        _rows0(p, 'budget_templates')[0]['category_id'] = 'food_delivery',
    'month budget on a child category': (p) =>
        _rows0(p, 'budgets')[0]['category_id'] = 'food_delivery',
    'template on an income category': (p) =>
        _rows0(p, 'budget_templates')[0]['category_id'] = 'salary',
    'month budget on an income category': (p) =>
        _rows0(p, 'budgets')[0]['category_id'] = 'salary',
    'template of another owner than its category': (p) {
      _addProfile(p);
      _rows0(p, 'budget_templates')[0]['owner_id'] = 'p2';
    },
    'month budget of another owner than its category': (p) {
      _addProfile(p);
      _rows0(p, 'budgets')[0]['owner_id'] = 'p2';
    },
    'negative template amount': (p) =>
        _rows0(p, 'budget_templates')[0]['amount_paise'] = -1,
    'negative planned amount': (p) =>
        _rows0(p, 'budgets')[0]['planned_paise'] = -1,
    'month 2024-13': (p) => _rows0(p, 'budgets')[0]['month'] = '2024-13',
    'month 2024-1': (p) => _rows0(p, 'budgets')[0]['month'] = '2024-1',
    'month 24-01': (p) => _rows0(p, 'budgets')[0]['month'] = '24-01',
    'month 0000-01': (p) => _rows0(p, 'budgets')[0]['month'] = '0000-01',
    'duplicate template category': (p) {
      final rows = _rows0(p, 'budget_templates');
      rows[1]['category_id'] = rows[0]['category_id'];
    },
    'duplicate month budget key': (p) {
      final rows = _rows0(p, 'budgets');
      rows[1]['category_id'] = rows[0]['category_id'];
      rows[1]['month'] = rows[0]['month'];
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

List<_Json> _rows0(_Json p, String table) =>
    (((p['tables']! as _Json)[table]! as _Json)['rows']! as List<Object?>)
        .cast<_Json>();

/// Adds a second profile and keeps the manifest's row counts in step.
void _addProfile(_Json p) {
  _rows0(p, 'profiles').add({'id': 'p2', 'name': 'Other'});
  final counts =
      (p['manifest']! as _Json)['rowCounts']! as Map<String, Object?>;
  counts['profiles'] = (counts['profiles']! as int) + 1;
}

Future<List<Map<String, Object?>>> _rows(AppDatabase db, String table) async {
  final order = table == 'budgets'
      ? 'owner_id, month, category_id'
      : 'category_id';
  return [
    for (final row
        in await db
            .customSelect('SELECT * FROM "$table" ORDER BY $order')
            .get())
      row.data,
  ];
}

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
    final root = await Directory.systemTemp.createTemp('backup-budgets-test-');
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
