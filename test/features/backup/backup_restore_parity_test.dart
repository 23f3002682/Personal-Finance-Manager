import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/investments/domain/cas_evidence.dart';
import 'package:flutter_test/flutter_test.dart';

// Restore parity with the writers (TASK-090): CAS evidence JSON (CAS-3) and
// linked entries matched to schedules (NA-1, CDA-5). Synthetic data only.

const _password = 'correct horse battery staple';
const _audit = '2024-03-01T12:00:00.000Z';
final _liveHash = 'c' * 64;
final _undoneHash = 'd' * 64;
const _raw = 'SYNTH CAS ROW 1';
const _openingJson = '{"derived":"opening"}';
const _lineJson = '{"line":1,"raw":"$_raw"}';
typedef _Json = Map<String, Object?>;

/// Text that must never reach an error.
final _secrets = [
  'PRIVATE',
  'SYNTH',
  'cas-live',
  'cas-undone',
  _liveHash,
  _undoneHash,
  _raw,
];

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
      "UPDATE ledger_entries SET note = 'target' WHERE id = 'tr-debit'",
    );
    before = await _snapshot(target.db);
  });
  tearDown(() => target.close());

  test('the parity seed restores unchanged: CAS evidence, a manual row with '
      '{} and a transfer leg matched to its loan EMI', () async {
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(await _snapshot(target.db), await _snapshot(source.db));
  });

  void batchEvidence(_Json p, String id, Object? value) =>
      _row(p, 'cas_batches', id)['evidence_json'] = value is String
      ? value
      : jsonEncode(value);
  void txnEvidence(_Json p, String id, String json) =>
      _row(p, 'investment_txns', id)['evidence_json'] = json;

  final attacks = <String, void Function(_Json)>{
    'committed batch evidence {}': (p) => batchEvidence(p, 'cas-live', '{}'),
    'committed batch evidence {"version":99}': (p) =>
        batchEvidence(p, 'cas-live', '{"version":99}'),
    'committed batch evidence v1 with an extra key': (p) =>
        batchEvidence(p, 'cas-live', {..._v1(1), 'extra': 1}),
    'committed batch evidence v1 without insertedPrices': (p) =>
        batchEvidence(p, 'cas-live', _v1(1)..remove('insertedPrices')),
    'committed batch evidence that is not JSON': (p) =>
        batchEvidence(p, 'cas-live', 'not json'),
    'committed batch evidence with an unknown blocked issue': (p) =>
        batchEvidence(p, 'cas-live', {
          ..._v1(1),
          'blocked': 1,
          'blockedSchemes': [
            {'folio': 0, 'scheme': 0, 'issue': 'bogusIssue'},
          ],
        }),
    'undone batch evidence {}': (p) => batchEvidence(p, 'cas-undone', '{}'),
    'CAS row evidence {}': (p) => txnEvidence(p, 'itx-cas-sip', '{}'),
    'CAS row evidence with line 0': (p) =>
        txnEvidence(p, 'itx-cas-sip', '{"line":0,"raw":"x"}'),
    'CAS row evidence with line "1"': (p) =>
        txnEvidence(p, 'itx-cas-sip', '{"line":"1","raw":"x"}'),
    'CAS row evidence without raw': (p) =>
        txnEvidence(p, 'itx-cas-sip', '{"line":1}'),
    'CAS row evidence with an extra key': (p) =>
        txnEvidence(p, 'itx-cas-sip', '{"line":1,"raw":"x","extra":1}'),
    'CAS opening row with file-row evidence': (p) =>
        txnEvidence(p, 'itx-cas-open', '{"line":1,"raw":"x"}'),
    'CAS sip row with derived-opening evidence': (p) =>
        txnEvidence(p, 'itx-cas-sip', '{"derived":"opening"}'),
    'linked transfer leg matched to a rent schedule (NA-1)': (p) =>
        _row(p, 'expected_entries', 'out-emi1')['schedule_id'] = 'rent',
    'linked transfer leg matched to the EMI of another loan (NA-1)': (p) =>
        _row(p, 'expected_entries', 'out-emi1')['schedule_id'] = 'emi2',
    'linked cardPayment leg matched to the card EMI (NA-1)': (p) {
      _rows(p, 'expected_entries').add({
        ..._row(p, 'expected_entries', 'out-emi1'),
        'id': 'out-emi3',
        'schedule_id': 'emi3',
        'ledger_entry_id': 'cp-debit',
      });
      _recount(p);
    },
  };
  for (final attack in attacks.entries) {
    test('refused with invalidData: ${attack.key}', () async {
      final json = unlocked.clone();
      attack.value(json);
      final sealed = await unlocked.seal(json);
      final error = await target.service
          .restore(bytes: sealed, passphrase: _password)
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(
        error,
        isA<BackupException>().having(
          (e) => e.code,
          'code',
          BackupError.invalidData,
        ),
      );
      for (final secret in _secrets) {
        expect(error.toString(), isNot(contains(secret)));
      }
      expect(await _snapshot(target.db), before);
    });
  }
}

/// Version-1 batch evidence the CAS commit writes, as a JSON object.
_Json _v1(int txnsCreated) => jsonDecode(
  CasBatchEvidence(
    parserVersion: 'synthetic-v1',
    ready: 1,
    nothingToDo: 0,
    blocked: 0,
    blockedSchemes: const [],
    txnsCreated: txnsCreated,
    duplicatesSkipped: 0,
    ignoredLines: 0,
    createdInstrumentIds: const [],
    createdHoldingIds: const [],
    insertedPrices: const [],
  ).toJsonString(),
) as _Json;

Future<void> _seed(AppDatabase db) async {
  Future<void> insert(String table, _Json row) => db.customStatement(
    'INSERT INTO "$table" (${row.keys.map((k) => '"$k"').join(',')}) '
    'VALUES (${List.filled(row.length, '?').join(',')})',
    row.values.toList(),
  );
  for (final (id, type) in [
    ('bank', 'bank'),
    ('loan1', 'loan'),
    ('loan2', 'loan'),
    ('card', 'creditCard'),
  ]) {
    await insert('accounts', {
      'id': id,
      'name': 'PRIVATE $id',
      'type': type,
      'opening_date': '2024-01-01',
      'opening_paise': 0,
    });
  }
  await insert('categories', {
    'id': 'housing',
    'name': 'PRIVATE housing',
    'type': 'expense',
  });
  // A transfer (bank → loan1) and a card payment (bank → card).
  for (final (link, kind, credit, date, paise) in [
    ('tr', 'transfer', 'loan1', '2024-02-05', 1500000),
    ('cp', 'cardPayment', 'card', '2024-02-20', 300000),
  ]) {
    await insert('movement_links', {'id': link, 'kind': kind});
    for (final (leg, account) in [('debit', 'bank'), ('credit', credit)]) {
      await insert('ledger_entries', {
        'id': '$link-$leg',
        'account_id': account,
        'date': date,
        'amount_paise': paise,
        'direction': leg,
        'kind': kind,
        'link_group_id': link,
        'narration': 'SYNTH $link $leg',
        'created_at': _audit,
        'updated_at': _audit,
      });
    }
  }
  for (final (id, type, counter, category) in [
    ('emi1', 'emi', 'loan1', null),
    ('emi2', 'emi', 'loan2', null),
    ('emi3', 'emi', 'card', null),
    ('rent', 'rent', null, 'housing'),
  ]) {
    await insert('recurring_schedules', {
      'id': id,
      'type': type,
      'name': 'PRIVATE $id',
      'day_of_month': 5,
      'account_id': 'bank',
      'counter_account_id': counter,
      'category_id': category,
      'start_month': '2024-01',
      'created_at': _audit,
      'updated_at': _audit,
    });
    await insert('schedule_changes', {
      'schedule_id': id,
      'effective_month': '2024-01',
      'amount_paise': 1500000,
    });
  }
  // NA-1's positive case: the transfer's bank leg matches its own loan's EMI.
  await insert('expected_entries', {
    'id': 'out-emi1',
    'schedule_id': 'emi1',
    'month': '2024-02',
    'status': 'matched',
    'ledger_entry_id': 'tr-debit',
    'created_at': _audit,
  });

  await insert('instrument_categories', {
    'id': 'icat',
    'name': 'PRIVATE funds',
    'asset_class': 'equity',
  });
  await insert('instruments', {
    'id': 'ins-nav',
    'category_id': 'icat',
    'name': 'PRIVATE fund',
    'valuation_method': 'nav',
  });
  await insert('holdings', {
    'id': 'hold-nav',
    'instrument_id': 'ins-nav',
    'account_ref': 'PRIVATE-FOLIO',
    'opened_on': '2024-01-10',
  });
  for (final (id, hash, status, txns) in [
    ('cas-live', _liveHash, 'committed', 2),
    ('cas-undone', _undoneHash, 'undone', 0),
  ]) {
    await insert('cas_batches', {
      'id': id,
      'file_hash': hash,
      'cas_type': 'rta',
      'period_start': '2024-01-01',
      'period_end': '2024-03-31',
      'status': status,
      'evidence_json': jsonEncode(_v1(txns)),
      'created_at': _audit,
      if (status == 'undone') 'undone_at': _audit,
    });
  }
  // A derived opening (5 units) and two 10-unit SIPs at ₹50; manual evidence
  // is not checked, so the column default `{}` restores.
  for (final (id, date, type, batch, evidence) in [
    ('itx-cas-open', '2024-01-10', 'opening', 'cas-live', _openingJson),
    ('itx-cas-sip', '2024-02-10', 'sip', 'cas-live', _lineJson),
    ('itx-manual', '2024-03-10', 'sip', null, '{}'),
  ]) {
    final sip = type == 'sip';
    await insert('investment_txns', {
      'id': id,
      'holding_id': 'hold-nav',
      'date': date,
      'type': type,
      'units_micro': sip ? 10000000 : 5000000,
      'price_micro': sip ? 50000000 : null,
      'amount_paise': sip ? 50000 : null,
      'source': batch == null ? 'manual' : 'cas',
      'cas_batch_id': batch,
      'evidence_json': evidence,
      'created_at': _audit,
      'updated_at': _audit,
    });
  }
}

List<_Json> _rows(_Json p, String table) =>
    (((p['tables']! as _Json)[table]! as _Json)['rows']! as List<Object?>)
        .cast<_Json>();

_Json _row(_Json p, String table, String id) =>
    _rows(p, table).singleWhere((r) => r['id'] == id);

/// Keeps the manifest's row counts in step with the edited tables.
void _recount(_Json p) {
  final counts = (p['manifest']! as _Json)['rowCounts']! as _Json;
  for (final name in counts.keys.toList()) {
    counts[name] = _rows(p, name).length;
  }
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
    final root = await Directory.systemTemp.createTemp('backup-parity-test-');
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
