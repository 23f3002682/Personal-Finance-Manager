import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

// Structural checks of the import and profile JSON, and per-batch claims
// (TASK-076, P2-7). Synthetic data only.

const _password = 'correct horse battery staple';
const _audit = '2024-03-01T12:00:00.000Z';
typedef _Json = Map<String, Object?>;

void main() {
  late _Side source;
  late _Side target;
  late Uint8List backup;
  late _Unlocked unlocked;
  late String before;

  setUpAll(() async {
    source = await _Side.create();
    await _seed(source.db);
    backup = await source.service.export(passphrase: _password);
    unlocked = await _Unlocked.open(backup);
  });
  tearDownAll(() => source.close());
  setUp(() async {
    target = await _Side.create();
    await _seed(target.db);
    await target.db.customStatement(
      "UPDATE ledger_entries SET note = 'target' WHERE id = 'man-1'",
    );
    before = await _snapshot(target.db);
  });
  tearDown(() => target.close());

  test('a batch whose rows each claim different entries restores', () async {
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(await _snapshot(target.db), await _snapshot(source.db));
  });

  final attacks = <String, void Function(_Json)>{
    'profile config_json is a list': (p) =>
        _row(p, 'bank_profiles', 'csv-profile')['config_json'] = '[]',
    'profile config_json is {"version":1}': (p) =>
        _row(p, 'bank_profiles', 'csv-profile')['config_json'] =
            '{"version":1}',
    'PDF profile whose config kind is csv': (p) =>
        _row(p, 'bank_profiles', 'pdf-profile')['config_json'] =
            _csvProfile().configJson,
    'PDF profile whose layout is creditCard while the row says bank': (p) =>
        _row(p, 'bank_profiles', 'pdf-profile')['config_json'] = jsonEncode({
          'kind': 'pdf',
          'config': _layout(StatementType.creditCard).toJson(),
        }),
    'batch evidence_json is {}': (p) =>
        _row(p, 'import_batches', 'batch')['evidence_json'] = '{}',
    'batch evidence_json without metadata': (p) =>
        _row(p, 'import_batches', 'batch')['evidence_json'] = jsonEncode(
          _batchEvidence()..remove('metadata'),
        ),
    'batch summary.openingChange is not a bool': (p) =>
        _row(p, 'import_batches', 'batch')['evidence_json'] = jsonEncode({
          ..._batchEvidence(),
          'summary': {'openingChange': 'no'},
        }),
    'row evidence_json is a list': (p) =>
        _row(p, 'import_rows', 'row-0')['evidence_json'] = '[]',
    'row evidence ordinal differs from the row ordinal': (p) =>
        _row(p, 'import_rows', 'row-0')['evidence_json'] = jsonEncode(
          _parsed(1, 1000).toJson(),
        ),
    'row decision_json with an unknown action': (p) =>
        _row(p, 'import_rows', 'row-0')['decision_json'] = '{"action":"merge"}',
    'row issues_json is an object': (p) =>
        _row(p, 'import_rows', 'row-0')['issues_json'] = '{}',
    'row issues_json holds a number': (p) =>
        _row(p, 'import_rows', 'row-0')['issues_json'] = '[1]',
    'matched entry on another account than the batch': (p) =>
        _claim(_row(p, 'import_rows', 'row-2'), 'other'),
    'two rows of one batch with the same matched_entry_id': (p) =>
        _claim(_row(p, 'import_rows', 'row-3'), 'man-1'),
    'two rows of one batch with the same ledger_entry_id': (p) =>
        _row(p, 'import_rows', 'row-1')['ledger_entry_id'] = 'imp-1',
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

CsvMapping get _mapping => const CsvMapping(
  dateColumn: 'Date',
  narrationColumn: 'Narration',
  debitColumn: 'Debit',
  creditColumn: 'Credit',
);

PdfLayout _layout(StatementType type) => PdfLayout(
  statementType: type,
  columns: [
    LayoutColumn(field: LayoutField.date, left: 10, right: 80),
    LayoutColumn(field: LayoutField.narration, left: 80, right: 300),
    LayoutColumn(field: LayoutField.debit, left: 300, right: 360),
    LayoutColumn(field: LayoutField.credit, left: 360, right: 420),
  ],
);

BankProfile _csvProfile() => BankProfile(
  id: 'csv-profile',
  name: 'Synthetic CSV',
  statementType: StatementType.bank,
  sourceFormat: SourceFormat.csv,
  csvMapping: _mapping,
  createdAt: DateTime.utc(2024, 3),
  updatedAt: DateTime.utc(2024, 3),
);

BankProfile _pdfProfile() => BankProfile(
  id: 'pdf-profile',
  name: 'Synthetic PDF',
  statementType: StatementType.bank,
  sourceFormat: SourceFormat.pdf,
  pdfLayout: _layout(StatementType.bank),
  createdAt: DateTime.utc(2024, 3),
  updatedAt: DateTime.utc(2024, 3),
);

_Json _batchEvidence() => {
  'parserId': 'synthetic/v1',
  'metadata': StatementMetadata(
    periodStart: LocalDate.parse('2024-02-01'),
    periodEnd: LocalDate.parse('2024-02-29'),
  ).toJson(),
  'issues': <Object?>[],
  'summary': {'openingChange': false},
};

ParsedRow _parsed(int ordinal, int paise) => ParsedRow(
  ordinal: ordinal,
  narration: 'SYNTH ROW $ordinal',
  date: LocalDate.parse('2024-02-10'),
  amount: Money(paise),
  direction: EntryDirection.debit,
  raw: {'line': 'SYNTH ROW $ordinal'},
);

/// Points an `adoptExisting` row (column and decision) at [entryId].
void _claim(_Json row, String entryId) {
  row['matched_entry_id'] = entryId;
  row['decision_json'] = jsonEncode(
    RowDecision(
      action: RowAction.adoptExisting,
      matchedEntryId: entryId,
    ).toJson(),
  );
}

Future<void> _seed(AppDatabase db) async {
  Future<void> insert(String table, _Json row) => db.customStatement(
    'INSERT INTO "$table" (${row.keys.map((k) => '"$k"').join(',')}) '
    'VALUES (${List.filled(row.length, '?').join(',')})',
    row.values.toList(),
  );
  for (final (id, tracking) in [('bank', 'statement'), ('bank2', 'manual')]) {
    await insert('accounts', {
      'id': id,
      'name': 'Synthetic $id',
      'type': 'bank',
      'opening_date': '2024-01-01',
      'opening_paise': 0,
      'tracking': tracking,
    });
  }
  for (final profile in [_csvProfile(), _pdfProfile()]) {
    await insert('bank_profiles', {
      'id': profile.id,
      'name': profile.name,
      'statement_type': profile.statementType.wire,
      'source_format': profile.sourceFormat.wire,
      'config_json': profile.configJson,
      'created_at': _audit,
      'updated_at': _audit,
    });
  }
  await insert('import_batches', {
    'id': 'batch',
    'account_id': 'bank',
    'file_hash': 'a' * 64,
    'parser_id': 'synthetic/v1',
    'status': 'committed',
    'period_start': '2024-02-01',
    'period_end': '2024-02-29',
    'evidence_json': jsonEncode(_batchEvidence()),
    'created_at': _audit,
    'profile_id': 'csv-profile',
    'statement_type': 'bank',
    'reconcile_status': 'reconciled',
    'committed_at': _audit,
  });
  for (final (id, account, batch, paise) in [
    ('imp-1', 'bank', 'batch', 1000),
    ('imp-2', 'bank', 'batch', 2000),
    ('man-1', 'bank', null, 3000),
    ('man-2', 'bank', null, 4000),
    ('other', 'bank2', null, 3000),
  ]) {
    await insert('ledger_entries', {
      'id': id,
      'account_id': account,
      'date': '2024-02-10',
      'amount_paise': paise,
      'direction': 'debit',
      'kind': 'unclassified',
      'import_batch_id': batch,
      'source': batch == null ? 'manual' : 'import',
      'narration': 'SYNTH $id',
      'created_at': _audit,
      'updated_at': _audit,
    });
  }
  for (final (ordinal, paise, ledger, matched) in [
    (0, 1000, 'imp-1', null),
    (1, 2000, 'imp-2', null),
    (2, 3000, null, 'man-1'),
    (3, 4000, null, 'man-2'),
  ]) {
    await insert('import_rows', {
      'id': 'row-$ordinal',
      'batch_id': 'batch',
      'ordinal': ordinal,
      'evidence_json': jsonEncode(_parsed(ordinal, paise).toJson()),
      'decision_json': jsonEncode(
        (matched == null
                ? RowDecision(action: RowAction.create)
                : RowDecision(
                    action: RowAction.adoptExisting,
                    matchedEntryId: matched,
                  ))
            .toJson(),
      ),
      'issues_json': '[]',
      'ledger_entry_id': ledger,
      'matched_entry_id': matched,
    });
  }
}

_Json _row(_Json p, String table, String id) =>
    (((p['tables']! as _Json)[table]! as _Json)['rows']! as List<Object?>)
        .cast<_Json>()
        .singleWhere((r) => r['id'] == id);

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
    final root = await Directory.systemTemp.createTemp('backup-import-test-');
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
