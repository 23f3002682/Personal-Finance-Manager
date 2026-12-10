import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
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
import 'package:expense_manager/features/investments/domain/cas_evidence.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/domain/rule_codec.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_close.dart';
import '../../helpers/synthetic_history.dart';

const _password = 'correct horse battery staple';
const _audit = '2024-03-01T12:00:00.000Z';
final _receipt = Uint8List.fromList(
  utf8.encode('PRIVATE receipt and account 8675309'),
);
typedef _Json = Map<String, Object?>;

void main() {
  late _Harness source;
  late _Harness target;
  late Uint8List backup;
  late _Unlocked unlocked;
  late String before;
  late Map<String, Uint8List> oldFiles;

  setUpAll(() async {
    source = await _Harness.create();
    await source.seed('source');
    backup = await source.service.export(passphrase: _password);
    unlocked = await _Unlocked.open(backup);
  });
  tearDownAll(() => source.close());
  setUp(() async {
    target = await _Harness.create();
    await target.seed('old');
    before = await target.snapshot();
    oldFiles = {
      for (final row in await target.db.select(target.db.attachments).get())
        row.fileId: await target.files.read(row.fileId),
    };
  });
  tearDown(() => target.close());

  Future<void> unchanged() async {
    target.keys.failReadAt = null;
    target.keys.failAfter = null;
    expect(await target.snapshot(), before);
    for (final entry in oldFiles.entries) {
      expect(await target.files.read(entry.key), entry.value);
    }
  }

  Future<void> rejects(
    Uint8List bytes, {
    String password = _password,
    BackupError? code,
  }) async {
    await expectLater(
      target.service.restore(bytes: bytes, passphrase: password),
      throwsA(
        isA<BackupException>().having(
          (e) => e.code,
          'code',
          code == null ? isA<BackupError>() : equals(code),
        ),
      ),
    );
    await unchanged();
  }

  test('all 28 backed-up tables round-trip across independent attachment '
      'keys and prices are emptied', () async {
    expect(source.db.allTables.length, 30);
    for (final table in source.db.allTables) {
      expect(
        (await source.db
                .customSelect(
                  'SELECT COUNT(*) AS n FROM "${table.actualTableName}"',
                )
                .getSingle())
            .read<int>('n'),
        greaterThan(0),
      );
    }
    final sourceKey = await source.keys.read(KeyNames.attachments);
    final targetKey = await target.keys.read(KeyNames.attachments);
    expect(sourceKey, isNot(targetKey));
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(
      await target.snapshot(ignoreFileIds: true, excludePrices: true),
      await source.snapshot(ignoreFileIds: true, excludePrices: true),
    );
    expect(await target.count('prices'), 0);
    expect(await target.count('ai_insights'), 0);
    final sourceRows = await source.db.select(source.db.attachments).get();
    final targetRows = await target.db.select(target.db.attachments).get();
    for (final row in targetRows) {
      final original = sourceRows.singleWhere((a) => a.id == row.id);
      expect(row.fileId, isNot(original.fileId));
      expect(
        await target.files.read(row.fileId),
        await source.files.read(original.fileId),
      );
      final onDisk = await File('${target.directory.path}/${row.fileId}.enc')
          .readAsBytes();
      expect(latin1.decode(onDisk), isNot(contains('PRIVATE receipt')));
    }
    for (final id in oldFiles.keys) {
      expect(await File('${target.directory.path}/$id.enc').exists(), isFalse);
    }
    expect(await target.keys.read(KeyNames.attachments), targetKey);
    expect(
      (await target.db.customSelect('PRAGMA foreign_key_check').get()),
      isEmpty,
    );
    expect(
      (await target.db.customSelect('PRAGMA foreign_keys').getSingle())
          .read<int>('foreign_keys'),
      1,
    );
    expect(
      (await target.db.customSelect('PRAGMA defer_foreign_keys').getSingle())
          .read<int>('defer_foreign_keys'),
      0,
    );
    // Re-export restored content as a portable backup, not source ciphertext.
    final second = await target.service.export(passphrase: _password);
    expect(second, isNot(backup));
    expect(
      (await _Unlocked.open(second)).json['manifest'],
      unlocked.json['manifest'],
    );
  });

  test(
    'backup ciphertext contains no plaintext, passphrase or device keys',
    () async {
      final raw = latin1.decode(backup);
      for (final secret in [
        'PRIVATE',
        'source bank',
        'source expense',
        'accounts',
        _password,
      ]) {
        expect(raw, isNot(contains(secret)));
      }
      expect(
        _contains(backup, (await source.keys.read(KeyNames.attachments))!),
        isFalse,
      );
      expect(
        unlocked.json.keys,
        unorderedEquals([
          'formatVersion',
          'schemaVersion',
          'manifest',
          'tables',
          'attachments',
        ]),
      );
      expect(unlocked.json.toString(), isNot(contains(KeyNames.attachments)));
      expect(unlocked.json.toString(), isNot(contains(KeyNames.database)));
    },
  );

  test('export uses fresh salt, nonce and ciphertext', () async {
    final next = await source.service.export(passphrase: _password);
    expect(next.sublist(12, 28), isNot(backup.sublist(12, 28)));
    expect(next.sublist(28, 40), isNot(backup.sublist(28, 40)));
    expect(next.sublist(46), isNot(backup.sublist(46)));
  });

  test(
    'wrong passphrase fails unchanged',
    () => rejects(
      backup,
      password: 'incorrect horse battery staple',
      code: BackupError.authenticationFailed,
    ),
  );
  test(
    'passphrase is not silently trimmed',
    () => rejects(
      backup,
      password: ' $_password ',
      code: BackupError.authenticationFailed,
    ),
  );
  for (final length in [0, 4, 45, 61, 100]) {
    test(
      'truncation to $length bytes fails unchanged',
      () => rejects(Uint8List.sublistView(backup, 0, length)),
    );
  }
  for (final offset in [12, 28, 46, -1]) {
    test('tamper at $offset fails unchanged', () async {
      final corrupt = Uint8List.fromList(backup);
      corrupt[offset < 0 ? corrupt.length - 1 : offset] ^= 1;
      await rejects(corrupt, code: BackupError.authenticationFailed);
    });
  }
  test('unknown version fails unchanged', () async {
    final corrupt = Uint8List.fromList(backup)..[4] = 2;
    await rejects(corrupt, code: BackupError.unsupportedVersion);
  });
  for (final offset in [0, 5, 6, 7, 8, 40, 44]) {
    test(
      'unsupported header field at $offset is rejected before KDF',
      () async {
        final corrupt = Uint8List.fromList(backup)..[offset] ^= 0x80;
        await rejects(corrupt);
      },
    );
  }
  test(
    'trailing bytes fail unchanged',
    () => rejects(Uint8List.fromList([...backup, 0])),
  );
  test(
    'oversized input fails unchanged',
    () => rejects(
      Uint8List(BackupService.maxBackupBytes + 1),
      code: BackupError.tooLarge,
    ),
  );
  for (final pass in ['short', 'x' * 1025, '\ud800' * 12]) {
    test(
      'invalid passphrase is rejected for both APIs (${pass.length} units)',
      () async {
        await rejects(
          backup,
          password: pass,
          code: BackupError.invalidPassphrase,
        );
        await expectLater(
          target.service.export(passphrase: pass),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupError.invalidPassphrase,
            ),
          ),
        );
      },
    );
  }

  final attacks = <String, void Function(_Json)>{
    'missing table': (p) => _tables(p).remove('categories'),
    'extra table': (p) => _tables(p)['device_keys'] = {},
    'missing column': (p) =>
        _rows(p, 'ledger_entries').first.remove('narration'),
    'extra column': (p) => _rows(p, 'accounts').first['secret'] = 'PRIVATE',
    'changed column manifest': (p) =>
        (_tables(p)['accounts']! as _Json)['columns'] = ['id'],
    'wrong primitive': (p) =>
        _rows(p, 'ledger_entries').first['amount_paise'] = '100',
    'boolean as integer': (p) => _rows(p, 'accounts').first['archived'] = 0,
    'null required': (p) => _rows(p, 'accounts').first['name'] = null,
    'invalid enum': (p) => _rows(p, 'accounts').first['type'] = 'crypto',
    'invalid calendar date': (p) =>
        _rows(p, 'accounts').first['opening_date'] = '2024-02-30',
    'non UTC audit': (p) => _rows(p, 'ledger_entries').first['created_at'] =
        '2024-03-01T12:00:00.000+00:00',
    'normalized audit date': (p) =>
        _rows(p, 'ledger_entries').first['created_at'] =
            '2024-02-30T12:00:00.000Z',
    'reversed audit chronology': (p) =>
        _rows(p, 'ledger_entries').first['updated_at'] =
            '2023-01-01T00:00:00.000Z',
    'broken FK': (p) =>
        _rows(p, 'ledger_entries').first['account_id'] = 'absent',
    'negative amount': (p) =>
        _rows(p, 'ledger_entries').first['amount_paise'] = -1,
    'unbalanced movement': (p) =>
        _entry(p, 'transfer-debit')['amount_paise'] = 999,
    'movement link kind': (p) => _rows(
      p,
      'movement_links',
    ).singleWhere((row) => row['kind'] == 'transfer')['kind'] = 'cardPayment',
    'card as transfer target': (p) =>
        _entry(p, 'transfer-credit')['account_id'] = 'source-card',
    'same account movement': (p) =>
        _entry(p, 'transfer-credit')['account_id'] = 'source-bank',
    'orphan movement': (p) =>
        _rows(p, 'movement_links').add({'id': 'orphan', 'kind': 'transfer'}),
    'return before expense': (p) =>
        _entry(p, 'a-refund')['date'] = '2024-01-01',
    'refund over original': (p) =>
        _entry(p, 'a-refund')['amount_paise'] = 10001,
    'non-expense original': (p) =>
        _entry(p, 'a-refund')['original_transaction_id'] =
            'source-transfer-debit',
    'pre-opening entry': (p) => _entry(p, 'z-expense')['date'] = '2023-12-31',
    'invalid setting': (p) =>
        _rows(p, 'app_settings').first['value_json'] = '13',
    'invalid nested JSON': (p) =>
        _rows(p, 'import_rows').first['issues_json'] = '{',
    'mismatched import decision': (p) =>
        _rows(p, 'import_rows').first['ledger_entry_id'] =
            'source-transfer-debit',
    'attachment size mismatch': (p) =>
        _rows(p, 'attachments').first['size_bytes'] = 1,
    'attachment hash mismatch': (p) =>
        _rows(p, 'attachments').first['sha256'] = '0' * 64,
    'attachment path': (p) =>
        _rows(p, 'attachments').first['file_id'] = '../private',
    'missing attachment': (p) =>
        (p['attachments']! as List<Object?>).removeLast(),
    'oversized attachment declaration': (p) =>
        _rows(p, 'attachments').first['size_bytes'] =
            BackupService.maxAttachmentBytes + 1,
    'oversized text': (p) => _entry(p, 'z-expense')['narration'] =
        'x' * (BackupService.maxTextBytes + 1),
    'manifest mismatch': (p) =>
        (p['manifest']! as _Json)['attachmentBytes'] = 123,
    'investment on a credit card': (p) =>
        _entry(p, 'investment')['account_id'] = 'source-card',
    'investment on a loan': (p) =>
        _entry(p, 'investment')['account_id'] = 'source-loan',
    'card payment from a loan': (p) =>
        _entry(p, 'cardPayment-debit')['account_id'] = 'source-loan',
    'loan used as card payment target': (p) =>
        _entry(p, 'cardPayment-credit')['account_id'] = 'source-loan',
    'profiles without the default profile': (p) {
      _rows(p, 'profiles').single['id'] = 'other';
      for (final table in [
        'accounts',
        'categories',
        'bank_profiles',
        'ledger_entries',
      ]) {
        for (final row in _rows(p, table)) {
          row['owner_id'] = 'other';
        }
      }
    },
    'owner of a missing profile': (p) =>
        _rows(p, 'accounts').first['owner_id'] = 'absent',
    'blank merchant': (p) => _entry(p, 'investment')['merchant'] = '  ',
    'three-level category chain': (p) => _rows(p, 'categories').add({
      'id': 'grandchild',
      'name': 'Grandchild',
      'archived': false,
      'owner_id': defaultProfileId,
      'type': 'expense',
      'parent_id': 'source-child-category',
    }),
    'category parent of the other type': (p) =>
        _category(p, 'child-category')['type'] = 'income',
    'category that is its own parent': (p) =>
        _category(p, 'category')['parent_id'] = 'source-category',
    'category with a missing parent': (p) =>
        _category(p, 'child-category')['parent_id'] = 'absent',
    'invalid category type': (p) =>
        _category(p, 'category')['type'] = 'transfer',
    'expense entry with an income category': (p) =>
        _entry(p, 'z-expense')['category_id'] = 'source-income-category',
    'income entry with an expense category': (p) =>
        _entry(p, 'income')['category_id'] = 'source-category',
    'refund with an income category': (p) =>
        _entry(p, 'a-refund')['category_id'] = 'source-income-category',
    'movement legs 8 days apart': (p) =>
        _entry(p, 'transfer-credit')['date'] = '2024-02-09',
    'matched_entry_id pointing at its own batch entry': (p) =>
        _rows(p, 'import_rows').add({
          'id': 'source-self-match',
          'batch_id': 'source-import',
          'ordinal': 1,
          'evidence_json': _rowEvidence(1, 'source', paise: 10000),
          'decision_json': _decision(
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: 'source-z-expense',
            ),
          ),
          'issues_json': '[]',
          'ledger_entry_id': null,
          'matched_entry_id': 'source-z-expense',
        }),
    'import_row with both ledger_entry_id and matched_entry_id': (p) =>
        _rows(p, 'import_rows').first['matched_entry_id'] = 'source-income',
    'committed batch without committed_at': (p) =>
        _rows(p, 'import_batches').first['committed_at'] = null,
    'committed batch with pending reconcile_status': (p) =>
        _rows(p, 'import_batches').first['reconcile_status'] = 'pending',
    'committed batch with undone_at': (p) =>
        _rows(p, 'import_batches').first['undone_at'] = _audit,
    'staged batch with committed_at': (p) {
      final batch = _rows(p, 'import_batches').first;
      batch['status'] = 'staged';
      batch['reconcile_status'] = 'pending';
    },
    'staged batch with reconciled status': (p) {
      final batch = _rows(p, 'import_batches').first;
      batch['status'] = 'staged';
      batch['committed_at'] = null;
    },
    'undone batch without undone_at': (p) =>
        _rows(p, 'import_batches').first['status'] = 'undone',
    'non-UTC committed_at': (p) =>
        _rows(p, 'import_batches').first['committed_at'] =
            '2024-03-01T12:00:00.000+00:00',
    'non-UTC undone_at': (p) {
      final batch = _rows(p, 'import_batches').first;
      batch['status'] = 'undone';
      batch['undone_at'] = '2024-03-01T12:00:00Z';
    },
    'committed_at before created_at': (p) =>
        _rows(p, 'import_batches').first['committed_at'] =
            '2024-02-28T12:00:00.000Z',
    'undone_at before committed_at': (p) {
      final batch = _rows(p, 'import_batches').first;
      batch['status'] = 'undone';
      batch['undone_at'] = '2024-02-28T12:00:00.000Z';
    },
    'derived leg without link_group_id': (p) =>
        _entry(p, 'z-expense')['source'] = 'derived',
    'derived leg linked to manual entry': (p) {
      final batchId = 'source-import';
      final debit = _entry(p, 'transfer-debit');
      debit['source'] = 'derived';
      debit['import_batch_id'] = batchId;
    },
    'derived leg linked to import row of different batch': (p) {
      final otherBatchId = 'source-other-batch';
      _rows(p, 'import_batches').add({
        'id': otherBatchId,
        'account_id': 'source-cash',
        'file_hash': 'b' * 64,
        'parser_id': 'generic-v1',
        'status': 'committed',
        'period_start': '2024-01-01',
        'period_end': '2024-03-01',
        'evidence_json': _batchEvidence('generic-v1'),
        'created_at': _audit,
        'profile_id': null,
        'source_name': 'cash.csv',
        'statement_type': 'bank',
        'opening_paise': null,
        'closing_paise': null,
        'reconcile_status': 'reconciled',
        'committed_at': _audit,
        'undone_at': null,
      });
      final debit = _entry(p, 'transfer-debit');
      debit['source'] = 'derived';
      debit['import_batch_id'] = 'source-import';
      final credit = _entry(p, 'transfer-credit');
      credit['source'] = 'import';
      credit['import_batch_id'] = otherBatchId;
    },
    'import entry on different account than its batch': (p) =>
        _entry(p, 'z-expense')['account_id'] = 'source-cash',
    'manual entry with import_batch_id': (p) =>
        _entry(p, 'income')['import_batch_id'] = 'source-import',
    'invalid account number_last4': (p) =>
        _rows(p, 'accounts').first['number_last4'] = '12a4',
    'invalid account tracking': (p) =>
        _rows(p, 'accounts').first['tracking'] = 'auto',
    'invalid bank profile format': (p) =>
        _rows(p, 'bank_profiles').first['source_format'] = 'xls',
    'non-integer nullable opening_paise': (p) =>
        _rows(p, 'import_batches').first['opening_paise'] = 12.5,
    'rule with an unknown source': (p) =>
        _rule(p, 'source-rule')['source'] = 'ai',
    'rule with a blank name': (p) => _rule(p, 'source-rule')['name'] = '  ',
    'rule priority above 1000': (p) =>
        _rule(p, 'source-rule')['priority'] = 1001,
    'rule priority below -1000': (p) =>
        _rule(p, 'source-rule')['priority'] = -1001,
    'rule with a blank condition_key': (p) =>
        _rule(p, 'source-rule')['condition_key'] = '',
    'builtin rule without the id prefix': (p) =>
        _rule(p, 'builtin.source')['id'] = 'source-swiggy',
    'builtin id prefix on a manual rule': (p) =>
        _rule(p, 'source-hint-rule')['id'] = 'builtin.hint',
    'duplicate rule condition key within a source': (p) => _rows(
      p,
      'rules',
    ).add({..._rule(p, 'source-hint-rule'), 'id': 'source-hint-rule-2'}),
    'rule conditions of an unknown codec version': (p) =>
        _rule(p, 'source-rule')['conditions_json'] = '{"version":2,"all":[]}',
    'rule conditions that fail the Rule constructor': (p) =>
        _rule(p, 'source-rule')['conditions_json'] = '{"version":1,"all":[]}',
    'rule actions without any action': (p) =>
        _rule(p, 'source-rule')['actions_json'] = '{"version":1}',
    'rule condition_key that is not the recomputed key': (p) =>
        _rule(p, 'source-rule')['condition_key'] = 'payeeEquals:tampered',
    'rule pointing at a missing category': (p) =>
        _rule(p, 'source-rule')['actions_json'] =
            '{"version":1,"categoryId":"absent"}',
    'rule pointing at a missing income source': (p) =>
        _rule(p, 'source-income-rule')['actions_json'] =
            '{"version":1,"kind":"income","incomeSourceId":"absent"}',
    'rule pointing at a missing counter account': (p) =>
        _rule(p, 'source-hint-rule')['actions_json'] = '{"version":1,"movementHint":{"kind":"cardPayment","counterAccountId":"absent"}}',
    'income source with an unknown type': (p) =>
        _incomeSource(p, 'income-source')['type'] = 'lottery',
    'income source with a blank name': (p) =>
        _incomeSource(p, 'income-source')['name'] = ' ',
    'duplicate income source name': (p) =>
        _incomeSource(p, 'archived-source')['name'] = _incomeSource(
          p,
          'income-source',
        )['name'],
    'rule_id on a manual entry': (p) =>
        _entry(p, 'income')['rule_id'] = 'source-rule',
    'rule_id on a derived entry': (p) {
      // A valid derived cash leg of the bank batch's imported debit, except
      // that it carries a rule.
      final debit = _entry(p, 'transfer-debit');
      debit['source'] = 'import';
      debit['import_batch_id'] = 'source-import';
      final credit = _entry(p, 'transfer-credit');
      credit['source'] = 'derived';
      credit['import_batch_id'] = 'source-import';
      credit['rule_id'] = 'source-rule';
    },
    'rule_id pointing at a missing rule': (p) =>
        _entry(p, 'z-expense')['rule_id'] = 'absent',
    'income_source_id on an expense': (p) =>
        _entry(p, 'z-expense')['income_source_id'] = 'source-income-source',
    'income_source_id pointing at a missing source': (p) =>
        _entry(p, 'income')['income_source_id'] = 'absent',
    'schedule with an unknown type': (p) =>
        _schedule(p, 'sip')['type'] = 'loan',
    'schedule with a blank name': (p) => _schedule(p, 'sip')['name'] = '  ',
    'schedule on day 0': (p) => _schedule(p, 'sip')['day_of_month'] = 0,
    'schedule on day 32': (p) => _schedule(p, 'sip')['day_of_month'] = 32,
    'schedule with a blank match_key': (p) =>
        _schedule(p, 'sip')['match_key'] = ' ',
    'schedule match_key that is not lower-case': (p) =>
        _schedule(p, 'salary')['match_key'] = 'Private Employer',
    'schedule match_key that is not trimmed': (p) =>
        _schedule(p, 'salary')['match_key'] = ' private employer',
    'schedule match_key that is not a payee key (ACME Tech)': (p) =>
        _schedule(p, 'salary')['match_key'] = 'ACME Tech',
    'schedule match_key that keeps a UPI rail prefix': (p) =>
        _schedule(p, 'salary')['match_key'] = 'upi/private employer',
    'schedule tolerance above 10000': (p) =>
        _schedule(p, 'sub')['amount_tolerance_bp'] = 10001,
    'schedule tolerance below 0': (p) =>
        _schedule(p, 'sub')['amount_tolerance_bp'] = -1,
    'schedule start_month 2024-13': (p) {
      _schedule(p, 'sub')['start_month'] = '2024-13';
      _changes(p, 'sub').single['effective_month'] = '2024-13';
    },
    'schedule start_month 2024-1': (p) {
      _schedule(p, 'sub')['start_month'] = '2024-1';
      _changes(p, 'sub').single['effective_month'] = '2024-1';
    },
    'schedule start_month 24-01': (p) {
      _schedule(p, 'sub')['start_month'] = '24-01';
      _changes(p, 'sub').single['effective_month'] = '24-01';
    },
    'schedule end_month 2024-00': (p) =>
        _schedule(p, 'emi')['end_month'] = '2024-00',
    'schedule end_month before start_month': (p) =>
        _schedule(p, 'emi')['end_month'] = '2023-12',
    'salary schedule without a match_key': (p) =>
        _schedule(p, 'salary')['match_key'] = null,
    'emi schedule without a counter account': (p) =>
        _schedule(p, 'emi')['counter_account_id'] = null,
    'non-emi schedule with a counter account': (p) =>
        _schedule(p, 'sip')['counter_account_id'] = 'source-loan',
    'schedule counter account equal to its account': (p) =>
        _schedule(p, 'emi')['counter_account_id'] = 'source-bank',
    'income source on a sip schedule': (p) =>
        _schedule(p, 'sip')['income_source_id'] = 'source-income-source',
    'schedule pointing at a missing owner': (p) =>
        _schedule(p, 'sip')['owner_id'] = 'absent',
    'schedule pointing at a missing account': (p) =>
        _schedule(p, 'sub')['account_id'] = 'absent',
    'schedule pointing at a missing counter account': (p) =>
        _schedule(p, 'emi')['counter_account_id'] = 'absent',
    'schedule pointing at a missing category': (p) =>
        _schedule(p, 'sip')['category_id'] = 'absent',
    'schedule pointing at a missing income source': (p) =>
        _schedule(p, 'salary')['income_source_id'] = 'absent',
    'schedule change of amount 0': (p) =>
        _changes(p, 'sip').last['amount_paise'] = 0,
    'schedule change of a negative amount': (p) =>
        _changes(p, 'sip').last['amount_paise'] = -5000,
    'schedule change with a fractional amount': (p) =>
        _changes(p, 'sip').last['amount_paise'] = 50.5,
    'schedule change in month 2024-13': (p) =>
        _changes(p, 'sip').last['effective_month'] = '2024-13',
    'duplicate schedule change month': (p) {
      _rows(p, 'schedule_changes').add({..._changes(p, 'sip').last});
      _recount(p);
    },
    'schedule change pointing at a missing schedule': (p) {
      _rows(
        p,
        'schedule_changes',
      ).add({..._changes(p, 'sip').last, 'schedule_id': 'absent'});
      _recount(p);
    },
    'schedule without any change': (p) {
      _rows(
        p,
        'schedule_changes',
      ).removeWhere((r) => r['schedule_id'] == 'source-sched-sub');
      _recount(p);
    },
    'earliest schedule change after start_month': (p) =>
        _changes(p, 'sub').single['effective_month'] = '2024-02',
    'schedule change after end_month': (p) {
      _rows(
        p,
        'schedule_changes',
      ).add({..._changes(p, 'emi').single, 'effective_month': '2025-01'});
      _recount(p);
    },
    'outcome in month 2024-13': (p) => _outcome(p, 'emi')['month'] = '2024-13',
    'outcome in month 2024-1': (p) => _outcome(p, 'emi')['month'] = '2024-1',
    'outcome with an unknown status': (p) =>
        _outcome(p, 'emi')['status'] = 'pending',
    'matched outcome without an entry': (p) =>
        _outcome(p, 'sip')['ledger_entry_id'] = null,
    'skipped outcome with an entry': (p) =>
        _outcome(p, 'emi')['ledger_entry_id'] = 'source-transfer-debit',
    'second outcome for the same schedule-month': (p) {
      _rows(
        p,
        'expected_entries',
      ).add({..._outcome(p, 'emi'), 'id': 'source-outcome-emi-2'});
      _recount(p);
    },
    'one entry matched by two schedule-months': (p) {
      _rows(p, 'expected_entries').add({
        ..._outcome(p, 'sip'),
        'id': 'source-outcome-sip-2',
        'month': '2024-03',
      });
      _recount(p);
    },
    'skipped outcome one month before start_month': (p) =>
        _outcome(p, 'emi')['month'] = '2023-12',
    'skipped outcome one month after end_month': (p) =>
        _outcome(p, 'emi')['month'] = '2025-01',
    'outcome pointing at a missing schedule': (p) =>
        _outcome(p, 'emi')['schedule_id'] = 'absent',
    'outcome pointing at a missing entry': (p) =>
        _outcome(p, 'sip')['ledger_entry_id'] = 'absent',
    'matched entry on another account than the schedule': (p) =>
        _schedule(p, 'sip')['account_id'] = 'source-cash',
    'matched entry against the schedule direction': (p) =>
        _outcome(p, 'salary')['ledger_entry_id'] = 'source-transfer-debit',
    'matched entry of an undone import batch': (p) => _undoImport(p),
    'import entry of a staged batch': (p) {
      // No outcome uses the batch, so only the ledger rule can refuse it.
      final batch = _rows(p, 'import_batches').single;
      batch['status'] = 'staged';
      batch['reconcile_status'] = 'pending';
      batch['committed_at'] = null;
      _rows(
        p,
        'expected_entries',
      ).removeWhere((r) => r['id'] == 'source-outcome-sub');
      _recount(p);
    },
    'derived entry of an undone batch': (p) {
      // A valid derived cash leg of the bank batch's imported debit, on a
      // batch that has been undone.
      final debit = _entry(p, 'transfer-debit');
      debit['source'] = 'import';
      debit['import_batch_id'] = 'source-import';
      final credit = _entry(p, 'transfer-credit');
      credit['source'] = 'derived';
      credit['import_batch_id'] = 'source-import';
      _undoImport(p);
      _rows(
        p,
        'expected_entries',
      ).removeWhere((r) => r['id'] == 'source-outcome-sub');
      _recount(p);
    },
    'matched entry of a staged import batch': (p) {
      final batch = _rows(p, 'import_batches').single;
      batch['status'] = 'staged';
      batch['reconcile_status'] = 'pending';
      batch['committed_at'] = null;
    },
  };
  for (final attack in attacks.entries) {
    test('authenticated malicious payload: ${attack.key}', () async {
      final json = unlocked.clone();
      attack.value(json);
      await rejects(await unlocked.seal(json));
      expect(
        (await target.files.list()).map((f) => f.id).toSet(),
        oldFiles.keys.toSet(),
      );
    });
  }

  // Tag restore rules (TASK-062, D-040).
  final tagAttacks = <String, void Function(_Json)>{
    'tag name with a leading space': (p) => _tag(p)['name'] = ' Goa trip',
    'tag name with a trailing space': (p) => _tag(p)['name'] = 'Goa trip ',
    'tag name with a double inner space': (p) => _tag(p)['name'] = 'Goa  trip',
    'tag name with a tab': (p) => _tag(p)['name'] = 'Goa\ttrip',
    'tag name with a non-breaking space': (p) =>
        _tag(p)['name'] = 'Goa\u00A0trip',
    'blank tag name': (p) => _tag(p)['name'] = '',
    'whitespace-only tag name': (p) => _tag(p)['name'] = '   ',
    'tag name with a control character': (p) =>
        _tag(p)['name'] = 'Goa\u0001trip',
    'tag name with a C1 control character': (p) =>
        _tag(p)['name'] = 'Goa\u0085trip',
    'tag name of 41 runes': (p) => _tag(p)['name'] = 'a' * 41,
    'tag name of 41 emoji': (p) => _tag(p)['name'] = '\u{1F334}' * 41,
    'two tags differing only in ASCII case': (p) {
      _rows(
        p,
        'tags',
      ).add({..._tag(p), 'id': 'source-tag-2', 'name': 'goa TRIP'});
      _recount(p);
    },
    'two tags with the same name': (p) {
      _rows(p, 'tags').add({..._tag(p), 'id': 'source-tag-2'});
      _recount(p);
    },
    'tag pointing at a missing owner': (p) => _tag(p)['owner_id'] = 'absent',
    'duplicate entry tag link': (p) {
      _rows(p, 'entry_tags').add({..._entryTag(p)});
      _recount(p);
    },
    'entry tag link to a missing tag': (p) => _entryTag(p)['tag_id'] = 'absent',
    'entry tag link to a missing entry': (p) =>
        _entryTag(p)['entry_id'] = 'absent',
    'entry tag link whose tag belongs to another profile': (p) {
      _rows(p, 'profiles').add({'id': 'other', 'name': 'Other'});
      _rows(
        p,
        'tags',
      ).add({..._tag(p), 'id': 'source-tag-other', 'owner_id': 'other'});
      _rows(
        p,
        'entry_tags',
      ).add({..._entryTag(p), 'tag_id': 'source-tag-other'});
      _recount(p);
    },
  };
  for (final attack in tagAttacks.entries) {
    test('authenticated malicious payload: ${attack.key}', () async {
      final json = unlocked.clone();
      attack.value(json);
      await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    });
  }

  // Investment restore rules (TASK-069, D-055). Each attack keeps every SQL
  // constraint and every other rule satisfied, so its own rule is what rejects.
  final investmentAttacks = <String, void Function(_Json)>{
    'fd_accrual holding without terms': (p) => _holding(p, 'fd')
      ..['rate_bp'] = null
      ..['compounding'] = null
      ..['payout'] = null,
    'fd_accrual holding with payout': (p) =>
        _holding(p, 'fd')['payout'] = 'payout',
    'fd_accrual holding without maturity': (p) =>
        _holding(p, 'fd')['maturity_date'] = null,
    'principal holding with cumulative terms': (p) => _holding(p, 'principal')
      ..['rate_bp'] = 700
      ..['compounding'] = 'none'
      ..['payout'] = 'cumulative',
    'nav holding with terms': (p) => _holding(p, 'nav')
      ..['rate_bp'] = 700
      ..['compounding'] = 'none'
      ..['payout'] = 'payout',
    'adjust_add on a manual holding': (p) {
      _rows(p, 'investment_txns').add({
        ..._itx(p, 'ppf'),
        'id': 'source-itx-adjust',
        'type': 'adjust_add',
        'units_micro': 1000000,
        'amount_paise': null,
      });
      _recount(p);
    },
    'units on a principal holding': (p) =>
        _itx(p, 'loan')['units_micro'] = 1000000,
    'buy on a nav holding without units': (p) {
      _rows(p, 'investment_txns').add({
        ..._itx(p, 'buy'),
        'id': 'source-itx-no-units',
        'units_micro': null,
        'price_micro': null,
        'source': 'manual',
        'cas_batch_id': null,
      });
      _recount(p);
    },
    'dividend_reinvest with an amount': (p) {
      _rows(p, 'investment_txns').add({
        ..._itx(p, 'buy'),
        'id': 'source-itx-reinvest',
        'type': 'dividend_reinvest',
        'units_micro': 100000,
        'amount_paise': 100,
      });
      _recount(p);
    },
    'sell without amount': (p) => _itx(p, 'sell')['amount_paise'] = null,
    'transaction dated before its holding was opened': (p) =>
        _itx(p, 'fd')['date'] = '2024-01-09',
    'valuation dated before its holding was opened': (p) =>
        _valuation(p)['date'] = '2024-01-09',
    'sell that makes units negative on its date': (p) =>
        _itx(p, 'sell')['units_micro'] = 10000001,
    'cas transaction whose batch is undone': (p) =>
        _rows(p, 'cas_batches').single
          ..['status'] = 'undone'
          ..['undone_at'] = _audit,
    'cas transaction whose batch belongs to another profile': (p) {
      _rows(p, 'profiles').add({'id': 'other', 'name': 'Other'});
      _rows(p, 'cas_batches').single['owner_id'] = 'other';
      _recount(p);
    },
    'linked transaction whose amount differs from its entry by one paisa':
        (p) => _itx(p, 'buy')
          ..['ledger_entry_id'] = 'source-investment'
          ..['amount_paise'] =
              (_entry(p, 'investment')['amount_paise']! as int) + 1,
    'valuation on a nav holding': (p) =>
        _valuation(p)['holding_id'] = 'source-hold-nav',
    'payload with a prices table': (p) {
      _tables(p)['prices'] = {
        'columns': ['instrument_id', 'date', 'price_micro', 'source'],
        'rows': [
          {
            'instrument_id': 'source-ins-nav',
            'date': '2024-03-28',
            'price_micro': 56000000,
            'source': 'amfi',
          },
        ],
      };
      ((p['manifest']! as _Json)['rowCounts']! as _Json)['prices'] = 1;
    },
    'instrument category name with tab only (E-01)': (p) =>
        _rows(p, 'instrument_categories').first['name'] = '\t',
    'instrument symbol with leading tab (E-01)': (p) => _rows(
      p,
      'instruments',
    ).firstWhere((r) => r['symbol'] != null)['symbol'] = '\tSYNFUND',
    'holding account_ref with trailing tab (E-01)': (p) =>
        _holding(p, 'nav')['account_ref'] = 'PRIVATE-FOLIO-1\t',
    'cas batch undone before created_at (E-02)': (p) {
      _rows(p, 'investment_txns').removeWhere((r) => r['cas_batch_id'] != null);
      _rows(p, 'cas_batches').single
        ..['status'] = 'undone'
        ..['undone_at'] = '2024-01-01T00:00:00.000Z';
      _recount(p);
    },
  };
  for (final attack in investmentAttacks.entries) {
    test('authenticated malicious payload: ${attack.key}', () async {
      final json = unlocked.clone();
      attack.value(json);
      await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    });
  }

  Future<void> restores(_Json json) async => target.service.restore(
    bytes: await unlocked.seal(json),
    passphrase: _password,
  );

  // Ledger links (TASK-086, design §10): two valid groups, then one rule
  // break per attack on top of them, so the link rule is what rejects.
  test('valid ledger links restore with their links', () async {
    final json = unlocked.clone();
    _addLinkGroups(json);
    await restores(json);
    final linked = {
      for (final t in await target.db.select(target.db.investmentTxns).get())
        if (t.ledgerEntryId != null) t.id: t.ledgerEntryId,
    };
    expect(linked, {
      'source-itx-buy': 'source-link-buy',
      'source-itx-div': 'source-link-div',
    });
  });

  final linkAttacks = <String, void Function(_Json)>{
    'link amount off by one paisa': (p) =>
        _entry(p, 'link-buy')['amount_paise'] = 50001,
    'link with the wrong direction': (p) =>
        _entry(p, 'link-buy')['direction'] = 'credit',
    'link 8 days apart': (p) => _entry(p, 'link-buy')['date'] = '2024-02-09',
    'link to an entry of kind expense': (p) => _entry(p, 'link-buy')
      ..['kind'] = 'expense'
      ..['category_id'] = 'source-category',
    'link to an entry on the credit card': (p) =>
        _entry(p, 'link-div')['account_id'] = 'source-card',
    'a linked switch_in': (p) {
      _rows(p, 'investment_txns').add({
        ..._itx(p, 'buy'),
        'id': 'source-itx-switch',
        'type': 'switch_in',
        'units_micro': 1000000,
        'price_micro': null,
        'amount_paise': 1000,
        'source': 'manual',
        'cas_batch_id': null,
        'ledger_entry_id': 'source-link-buy',
      });
      _entry(p, 'link-buy')['amount_paise'] = 51000;
      _recount(p);
    },
    'a linked transaction whose holding belongs to another profile': (p) {
      _rows(p, 'profiles').add({'id': 'other', 'name': 'Other'});
      _holding(p, 'manual')['owner_id'] = 'other';
      _recount(p);
    },
  };
  for (final attack in linkAttacks.entries) {
    test('authenticated malicious payload: ${attack.key}', () async {
      final json = unlocked.clone();
      _addLinkGroups(json);
      attack.value(json);
      await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    });
  }

  // SIP schedule → holding (TASK-087).
  test('a SIP schedule keeps its holding_id through a restore', () async {
    final json = unlocked.clone();
    _schedule(json, 'sip')['holding_id'] = 'source-hold-nav';
    await restores(json);
    final sip = await (target.db.select(
      target.db.recurringSchedules,
    )..where((t) => t.id.equals('source-sched-sip'))).getSingle();
    expect(sip.holdingId, 'source-hold-nav');
  });

  test('recurring_schedules exports holding_id after income_source_id', () {
    final columns =
        (_tables(unlocked.json)['recurring_schedules']! as _Json)['columns']!
            as List;
    expect(
      columns.indexOf('holding_id'),
      columns.indexOf('income_source_id') + 1,
    );
  });

  final scheduleHoldingAttacks = <String, void Function(_Json)>{
    'holding_id on a non-sip schedule': (p) =>
        _schedule(p, 'sub')['holding_id'] = 'source-hold-nav',
    'a SIP schedule naming a holding of another profile': (p) {
      _rows(p, 'profiles').add({'id': 'other', 'name': 'Other'});
      _rows(p, 'holdings').add({
        ..._holding(p, 'manual'),
        'id': 'source-hold-other',
        'owner_id': 'other',
        'account_ref': 'PRIVATE-OTHER',
      });
      _schedule(p, 'sip')['holding_id'] = 'source-hold-other';
      _recount(p);
    },
    'a SIP schedule naming a missing holding': (p) =>
        _schedule(p, 'sip')['holding_id'] = 'absent',
  };
  for (final attack in scheduleHoldingAttacks.entries) {
    test('authenticated malicious payload: ${attack.key}', () async {
      final json = unlocked.clone();
      attack.value(json);
      await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    });
  }

  test('the synthetic history keeps the holding of its SIP schedule', () async {
    final from = await _Harness.create();
    final to = await _Harness.create();
    addTearDown(from.close);
    addTearDown(to.close);
    await seedSyntheticHistory(from.db, months: 6);
    final bytes = await from.service.export(passphrase: _password);
    await to.service.restore(bytes: bytes, passphrase: _password);
    final schedules = {
      for (final row in await to.db.select(to.db.recurringSchedules).get())
        row.id: row.holdingId,
    };
    expect(schedules['syn-sched-sip'], 'syn-hold-flexi');
    expect(
      schedules.entries
          .where((e) => e.key != 'syn-sched-sip')
          .map((e) => e.value),
      everyElement(isNull),
    );
  });

  test('a sell and a buy of the same units on one date restore in either '
      'row order', () async {
    for (final sellFirst in [true, false]) {
      final json = unlocked.clone();
      _rows(json, 'holdings').add({
        ..._holding(json, 'nav'),
        'id': 'source-hold-nav-2',
        'account_ref': 'PRIVATE-FOLIO-2',
      });
      Map<String, Object?> row(String type) => {
        ..._itx(json, 'sell'),
        'id': 'source-itx-same-$type',
        'holding_id': 'source-hold-nav-2',
        'date': '2024-01-10',
        'type': type,
        'units_micro': 5000000,
      };
      _rows(json, 'investment_txns').addAll(
        sellFirst ? [row('sell'), row('buy')] : [row('buy'), row('sell')],
      );
      _recount(json);
      await restores(json);
      expect(await target.count('investment_txns'), 7);
    }
  });

  test(
    'a closed interest-payout FD with a later interest row restores',
    () async {
      final json = unlocked.clone();
      _rows(json, 'holdings').add({
        ..._holding(json, 'principal'),
        'id': 'source-hold-fd-payout',
        'account_ref': 'PRIVATE-FD-2',
        'closed_on': '2024-06-30',
        'rate_bp': 700,
        'maturity_date': '2024-06-30',
        'compounding': 'none',
        'payout': 'payout',
      });
      _rows(json, 'investment_txns').addAll([
        {
          ..._itx(json, 'fd'),
          'id': 'source-itx-fd-payout-buy',
          'holding_id': 'source-hold-fd-payout',
        },
        {
          ..._itx(json, 'fd'),
          'id': 'source-itx-fd-payout-interest',
          'holding_id': 'source-hold-fd-payout',
          'date': '2024-07-15',
          'type': 'interest',
          'amount_paise': 5000,
        },
      ]);
      _recount(json);
      await restores(json);
      final holding = await (target.db.select(
        target.db.holdings,
      )..where((h) => h.id.equals('source-hold-fd-payout'))).getSingle();
      expect(holding.closedOn, '2024-06-30');
      expect(await target.count('investment_txns'), 7);
    },
  );

  test('a loan with only a maturity date, an archived instrument without '
      'holdings and an opening without amount restore', () async {
    final json = unlocked.clone();
    _rows(json, 'investment_txns').add({
      ..._itx(json, 'buy'),
      'id': 'source-itx-opening',
      'date': '2024-01-10',
      'type': 'opening',
      'units_micro': 2000000,
      'price_micro': null,
      'amount_paise': null,
      'source': 'manual',
      'cas_batch_id': null,
    });
    _recount(json);
    await restores(json);
    final loan = await (target.db.select(
      target.db.holdings,
    )..where((h) => h.id.equals('source-hold-principal'))).getSingle();
    expect(loan.maturityDate, '2026-01-10');
    expect([loan.rateBp, loan.compounding, loan.payout], [null, null, null]);
    final archived = await (target.db.select(
      target.db.instruments,
    )..where((i) => i.id.equals('source-ins-archived'))).getSingle();
    expect(archived.archived, isTrue);
    expect(
      await (target.db.select(
        target.db.holdings,
      )..where((h) => h.instrumentId.equals('source-ins-archived'))).get(),
      isEmpty,
    );
    final opening = await (target.db.select(
      target.db.investmentTxns,
    )..where((t) => t.id.equals('source-itx-opening'))).getSingle();
    expect(opening.amountPaise, isNull);
  });

  test(
    'a committed and an undone CAS batch with the same hash restore',
    () async {
      final json = unlocked.clone();
      _rows(json, 'cas_batches').add({
        ..._rows(json, 'cas_batches').single,
        'id': 'source-cas-undone',
        'status': 'undone',
        'undone_at': _audit,
      });
      _recount(json);
      await restores(json);
      expect(await target.count('cas_batches'), 2);
    },
  );

  test('investment tables export in spec order; prices are never '
      'exported', () async {
    final p = unlocked.json;
    final names = _tables(p).keys.toList();
    expect(names, hasLength(28));
    expect(names, isNot(contains('prices')));
    final start = names.indexOf('entry_tags') + 1;
    expect(names.sublist(start, start + 9), [
      'budget_templates',
      'budgets',
      'networth_snapshots',
      'instrument_categories',
      'instruments',
      'holdings',
      'cas_batches',
      'investment_txns',
      'valuations',
    ]);
    final counts = (p['manifest']! as _Json)['rowCounts']! as _Json;
    expect(counts, hasLength(28));
    expect(counts, isNot(contains('prices')));
    expect(await source.count('prices'), 1);
    expect((_tables(p)['holdings']! as _Json)['columns'], [
      'id',
      'owner_id',
      'instrument_id',
      'account_ref',
      'opened_on',
      'closed_on',
      'rate_bp',
      'maturity_date',
      'compounding',
      'payout',
    ]);
    expect(_itx(p, 'buy')['units_micro'], 10000000);
  });

  test('ai_insights is never exported (TASK-116)', () async {
    final p = unlocked.json;
    expect(_tables(p).keys, isNot(contains('ai_insights')));
    final counts = (p['manifest']! as _Json)['rowCounts']! as _Json;
    expect(counts, isNot(contains('ai_insights')));
    expect(await source.count('ai_insights'), 1);
  });

  test('a payload with an ai_insights table is rejected', () async {
    final json = unlocked.clone();
    _tables(json)['ai_insights'] = {
      'columns': [
        'id',
        'owner_id',
        'month',
        'kind',
        'input_hash',
        'prompt_version',
        'model',
        'text_or_json',
        'created_at',
      ],
      'rows': [
        {
          'id': 'source-ai',
          'owner_id': 'default',
          'month': '2024-03',
          'kind': 'monthlyReview',
          'input_hash': 'b' * 64,
          'prompt_version': 'review-v1',
          'model': 'm',
          'text_or_json': 't',
          'created_at': _audit,
        },
      ],
    };
    ((json['manifest']! as _Json)['rowCounts']! as _Json)['ai_insights'] = 1;
    await rejects(await unlocked.seal(json), code: BackupError.invalidData);
  });

  test('restoring empties the target ai_insights cache', () async {
    expect(await target.count('ai_insights'), 1);
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(await target.count('ai_insights'), 0);
  });

  test('a failed restore leaves the target ai_insights unchanged', () async {
    final json = unlocked.clone();
    _itx(json, 'buy')
      ..['ledger_entry_id'] = 'source-investment'
      ..['amount_paise'] =
          (_entry(json, 'investment')['amount_paise']! as int) + 1;
    final rows = await target.db.select(target.db.aiInsights).get();
    expect(rows.single.id, 'old-ai-review');
    await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    expect(await target.db.select(target.db.aiInsights).get(), rows);
  });

  test('restoring empties the target prices cache', () async {
    expect(await target.count('prices'), 1);
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(await target.count('prices'), 0);
  });

  test('restore empties prices itself, before deleting instruments', () async {
    // The instruments delete would also cascade to prices; this pins the
    // explicit excluded-table delete that runs first.
    await target.db.customStatement(
      'CREATE TRIGGER prices_first BEFORE DELETE ON instruments '
      'WHEN (SELECT COUNT(*) FROM prices) > 0 '
      "BEGIN SELECT RAISE(ABORT, 'prices were not emptied first'); END",
    );
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(await target.count('prices'), 0);
    expect(await target.count('instruments'), 5);
  });

  test('a failed restore leaves the target prices unchanged', () async {
    final json = unlocked.clone();
    _itx(json, 'buy')
      ..['ledger_entry_id'] = 'source-investment'
      ..['amount_paise'] =
          (_entry(json, 'investment')['amount_paise']! as int) + 1;
    final prices = await target.db.select(target.db.prices).get();
    expect(prices.single.instrumentId, 'old-ins-nav');
    await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    expect(await target.db.select(target.db.prices).get(), prices);
  });

  test(
    'restore clears prices.* settings while preserving other app_settings',
    () async {
      // Seed prices.* keys both in the backup payload and on the target DB.
      await target.insert('app_settings', {
        'key': 'prices.amfi.lastOk',
        'value_json': '{"atUtc":"2024-03-01T12:00:00.000Z"}',
      });
      final json = unlocked.clone();
      final settings =
          (_tables(json)['app_settings']! as _Json)['rows']! as List;
      settings.addAll([
        {'key': 'prices.amfi.last', 'value_json': '{"result":"ok"}'},
        {'key': 'prices.amfi.lastOk', 'value_json': '{"rowsWritten":1}'},
        {'key': 'prices.exchange.backfillMisses', 'value_json': '{}'},
      ]);
      final counts = (json['manifest']! as _Json)['rowCounts']! as _Json;
      counts['app_settings'] = settings.length;

      await target.service.restore(
        bytes: await unlocked.seal(json),
        passphrase: _password,
      );

      final rows = await target.db.select(target.db.appSettings).get();
      final byKey = {for (final r in rows) r.key: r.valueJson};
      expect(byKey.keys.where((k) => k.startsWith('prices.')), isEmpty);
      expect(byKey['financialYearStartMonth'], '4');
      expect(byKey['theme'], '{"mode":"dark"}');
    },
  );

  test('a failed restore leaves target prices.* settings unchanged', () async {
    await target.insert('app_settings', {
      'key': 'prices.amfi.lastOk',
      'value_json': '{"rowsWritten":2}',
    });
    before = await target.snapshot();
    final json = unlocked.clone();
    _itx(json, 'buy')['ledger_entry_id'] = 'source-investment';
    await rejects(await unlocked.seal(json), code: BackupError.invalidData);
    final rows = await target.db.select(target.db.appSettings).get();
    expect(rows.any((r) => r.key == 'prices.amfi.lastOk'), isTrue);
  });

  test('tags and entry tags export in key order and round-trip', () async {
    final p = unlocked.json;
    expect((_tables(p)['tags']! as _Json)['columns'], [
      'id',
      'owner_id',
      'name',
      'archived',
    ]);
    expect((_tables(p)['entry_tags']! as _Json)['columns'], [
      'entry_id',
      'tag_id',
    ]);
    final names = _tables(p).keys.toList();
    expect(names.indexOf('tags'), names.indexOf('income_sources') + 1);
    expect(names.indexOf('entry_tags'), names.indexOf('expected_entries') + 1);
    expect(_tag(p)['name'], 'Goa trip');
    expect(_tag(p)['archived'], isFalse);
    await target.service.restore(bytes: backup, passphrase: _password);
    final links = await target.db.select(target.db.entryTags).get();
    expect(links.map((l) => (l.entryId, l.tagId)), [
      ('source-investment', 'source-tag'),
    ]);
  });

  test('an archived tag with links, an unused tag, a multi-tag entry and a '
      'second profile with its own tag restore', () async {
    final json = unlocked.clone();
    _tag(json)['archived'] = true;
    _rows(json, 'tags').addAll([
      {
        'id': 'source-tag-unused',
        'owner_id': defaultProfileId,
        'name': 'Caf\u00E9 visits',
        'archived': false,
      },
      {
        'id': 'source-tag-tax',
        'owner_id': defaultProfileId,
        'name': 'Tax deductible',
        'archived': false,
      },
      {
        'id': 'source-tag-other',
        'owner_id': 'other',
        'name': 'Goa trip',
        'archived': false,
      },
    ]);
    _rows(json, 'profiles').add({'id': 'other', 'name': 'Other'});
    _rows(json, 'entry_tags').addAll([
      {'entry_id': 'source-investment', 'tag_id': 'source-tag-tax'},
      {'entry_id': 'source-z-expense', 'tag_id': 'source-tag'},
    ]);
    _recount(json);
    await target.service.restore(
      bytes: await unlocked.seal(json),
      passphrase: _password,
    );
    final tags = await target.db.select(target.db.tags).get();
    expect(tags, hasLength(4));
    expect(tags.singleWhere((t) => t.id == 'source-tag').archived, isTrue);
    expect(
      tags.singleWhere((t) => t.id == 'source-tag-other').ownerId,
      'other',
    );
    expect(await target.db.select(target.db.entryTags).get(), hasLength(3));
  });

  test('tags differing only in non-ASCII case restore', () async {
    final json = unlocked.clone();
    _tag(json)['name'] = '\u00C9clair';
    _rows(
      json,
      'tags',
    ).add({..._tag(json), 'id': 'source-tag-2', 'name': '\u00E9clair'});
    _recount(json);
    await target.service.restore(
      bytes: await unlocked.seal(json),
      passphrase: _password,
    );
    final names = (await target.db.select(target.db.tags).get())
        .map((t) => t.name)
        .toSet();
    expect(names, {'\u00C9clair', '\u00E9clair'});
  });

  test('a 40-rune tag name of emoji restores', () async {
    final json = unlocked.clone();
    _tag(json)['name'] = '\u{1F334}' * 40;
    await target.service.restore(
      bytes: await unlocked.seal(json),
      passphrase: _password,
    );
    expect(
      (await target.db.select(target.db.tags).getSingle()).name.runes.length,
      40,
    );
  });

  test('backup carries profiles and the new ledger columns', () async {
    final profiles = _rows(unlocked.json, 'profiles');
    expect(profiles, [
      {'id': defaultProfileId, 'name': 'Me'},
    ]);
    final investment = _entry(unlocked.json, 'investment');
    expect(investment['kind'], 'investment');
    expect(investment['category_id'], isNull);
    expect(investment['merchant'], 'Broker');
    expect(investment['note'], 'Monthly SIP');
    expect(investment['reviewed'], isTrue);
    expect(investment['owner_id'], defaultProfileId);
    expect(_entry(unlocked.json, 'z-expense')['merchant'], isNull);
    expect(_entry(unlocked.json, 'z-expense')['reviewed'], isFalse);
  });
  test('rules, income sources and ledger provenance round-trip', () async {
    expect(_entry(unlocked.json, 'z-expense')['rule_id'], 'source-rule');
    expect(_entry(unlocked.json, 'z-expense')['income_source_id'], isNull);
    expect(
      _entry(unlocked.json, 'income')['income_source_id'],
      'source-income-source',
    );
    expect(
      _entry(unlocked.json, 'old-income')['income_source_id'],
      'source-archived-source',
    );
    expect(_rule(unlocked.json, 'builtin.source')['source'], 'builtin');
    expect(_rule(unlocked.json, 'source-rule')['enabled'], isFalse);
    expect(_incomeSource(unlocked.json, 'archived-source')['archived'], isTrue);
    await target.service.restore(bytes: backup, passphrase: _password);
    final restored = await (target.db.select(
      target.db.ledgerEntries,
    )..where((t) => t.id.equals('source-z-expense'))).getSingle();
    expect(restored.ruleId, 'source-rule');
    final rule = await (target.db.select(
      target.db.rules,
    )..where((t) => t.id.equals('source-rule'))).getSingle();
    expect(
      rule.conditionKey,
      _rule(unlocked.json, 'source-rule')['condition_key'],
    );
    expect(await target.db.select(target.db.incomeSources).get(), hasLength(2));
  });
  test('schedules, amount changes and outcomes round-trip', () async {
    final p = unlocked.json;
    expect((_tables(p)['schedule_changes']! as _Json)['columns'], [
      'schedule_id',
      'effective_month',
      'amount_paise',
    ]);
    // Exported in primary-key order.
    expect(_changes(p, 'sip').map((r) => r['effective_month']), [
      '2024-01',
      '2024-03',
    ]);
    expect(_changes(p, 'sip').map((r) => r['amount_paise']), [5000, 6000]);
    expect(_schedule(p, 'salary')['match_key'], 'private employer');
    expect(_schedule(p, 'salary')['income_source_id'], 'source-income-source');
    expect(_schedule(p, 'emi')['counter_account_id'], 'source-loan');
    expect(_schedule(p, 'emi')['end_month'], '2024-12');
    expect(_schedule(p, 'emi')['active'], isFalse);
    expect(_schedule(p, 'sip')['active'], isTrue);
    expect(_schedule(p, 'sub')['amount_tolerance_bp'], 1500);
    expect(_outcome(p, 'sip')['status'], 'matched');
    expect(_outcome(p, 'sip')['ledger_entry_id'], 'source-investment');
    expect(_outcome(p, 'emi')['status'], 'skipped');
    expect(_outcome(p, 'emi')['ledger_entry_id'], isNull);
    // No table carries a pending expectation or a running total.
    for (final table in [
      'recurring_schedules',
      'schedule_changes',
      'expected_entries',
    ]) {
      final columns = ((_tables(p)[table]! as _Json)['columns']! as List)
          .cast<String>();
      expect(
        columns.where(
          (c) => c.contains('total') || c.contains('balance') || c == 'amount',
        ),
        isEmpty,
      );
    }
    expect(_rows(p, 'expected_entries').map((r) => r['status']).toSet(), {
      'matched',
      'skipped',
    });
    await target.service.restore(bytes: backup, passphrase: _password);
    final schedules = await target.db
        .select(target.db.recurringSchedules)
        .get();
    expect(schedules.map((s) => s.id), hasLength(4));
    final emi = schedules.singleWhere((s) => s.id == 'source-sched-emi');
    expect(emi.active, isFalse);
    expect(emi.endMonth, '2024-12');
    expect(
      await target.db.select(target.db.scheduleChanges).get(),
      hasLength(5),
    );
    final outcomes = await target.db.select(target.db.expectedEntries).get();
    expect(
      outcomes.singleWhere((o) => o.id == 'source-outcome-sub').ledgerEntryId,
      'source-z-expense',
    );
    expect(outcomes.where((o) => o.status == 'skipped'), hasLength(1));
  });
  test('payee-key match keys in the synthetic history restore', () async {
    final key = _schedule(unlocked.json, 'salary')['match_key']! as String;
    expect(key, normalizePayee(key));
    await target.service.restore(bytes: backup, passphrase: _password);
    final salary = await (target.db.select(
      target.db.recurringSchedules,
    )..where((t) => t.id.equals('source-sched-salary'))).getSingle();
    expect(salary.matchKey, 'private employer');
  });
  test('an undone import batch restores once no outcome uses it', () async {
    // The control for the "undone import batch" attack: the same backup is
    // accepted when the outcome matched to that batch's entry is gone.
    final p = unlocked.clone();
    _undoImport(p);
    _rows(
      p,
      'expected_entries',
    ).removeWhere((r) => r['id'] == 'source-outcome-sub');
    // A real undo leaves no entries of the batch behind: drop them, and every
    // row that points at one of them.
    const batchId = 'source-import';
    final entries = _rows(p, 'ledger_entries');
    final removed = {
      for (final row in entries)
        if (row['import_batch_id'] == batchId) row['id'],
    };
    // Returns linked to a removed entry (the seed's refund and reimbursement
    // of source-z-expense) go with it.
    removed.addAll([
      for (final row in entries)
        if (removed.contains(row['original_transaction_id'])) row['id'],
    ]);
    entries.removeWhere((r) => removed.contains(r['id']));
    final linkIds = {
      for (final row in entries)
        if (row['link_group_id'] != null) row['link_group_id'],
    };
    _rows(p, 'movement_links').removeWhere((r) => !linkIds.contains(r['id']));
    _rows(
      p,
      'expected_entries',
    ).removeWhere((r) => removed.contains(r['ledger_entry_id']));
    _rows(
      p,
      'attachment_links',
    ).removeWhere((r) => removed.contains(r['ledger_entry_id']));
    for (final row in _rows(p, 'import_rows')) {
      if (row['batch_id'] == batchId) {
        row['ledger_entry_id'] = null;
        row['matched_entry_id'] = null;
      }
    }
    _recount(p);
    await target.service.restore(
      bytes: await unlocked.seal(p),
      passphrase: _password,
    );
    // The seed's four outcomes minus source-outcome-sub, the only one matched
    // to an entry of the undone batch.
    expect(
      await target.db.select(target.db.expectedEntries).get(),
      hasLength(3),
    );
  });
  test('a committed batch on a manual account is rejected', () async {
    final p = unlocked.clone();
    _rows(
      p,
      'accounts',
    ).singleWhere((r) => r['id'] == 'source-bank')['tracking'] = 'manual';
    await rejects(await unlocked.seal(p), code: BackupError.invalidData);
  });
  test('an undone batch on a manual account restores', () async {
    // Control for the rule above: undone batches impose no tracking.
    final p = unlocked.clone();
    _undoImportFully(p);
    _rows(
      p,
      'accounts',
    ).singleWhere((r) => r['id'] == 'source-bank')['tracking'] = 'manual';
    await target.service.restore(
      bytes: await unlocked.seal(p),
      passphrase: _password,
    );
    final batch = await target.db.select(target.db.importBatches).getSingle();
    expect(batch.status, 'undone');
  });
  test('an undone batch row with matched_entry_id is rejected', () async {
    final p = unlocked.clone();
    _undoImportFully(p);
    _rows(p, 'import_rows').singleWhere(
      (r) => r['batch_id'] == 'source-import',
    )['matched_entry_id'] = 'source-income';
    await rejects(await unlocked.seal(p), code: BackupError.invalidData);
  });
  test('the same condition key in another rule source restores', () async {
    final p = unlocked.clone();
    _rows(p, 'rules').add({
      ..._rule(p, 'source-hint-rule'),
      'id': 'source-hint-learned',
      'source': 'learned',
    });
    final rowCounts = (p['manifest']! as _Json)['rowCounts']! as _Json;
    rowCounts['rules'] = _rows(p, 'rules').length;
    await target.service.restore(
      bytes: await unlocked.seal(p),
      passphrase: _password,
    );
    expect(await target.db.select(target.db.rules).get(), hasLength(5));
  });
  test('category type and parent survive a backup round trip', () async {
    expect(_category(unlocked.json, 'category')['type'], 'expense');
    expect(_category(unlocked.json, 'category')['parent_id'], isNull);
    expect(
      _category(unlocked.json, 'child-category')['parent_id'],
      'source-category',
    );
    expect(_category(unlocked.json, 'income-category')['type'], 'income');
    await target.service.restore(bytes: backup, passphrase: _password);
    final restored = {
      for (final c in await target.db.select(target.db.categories).get())
        c.id: c,
    };
    expect(restored['source-child-category']!.parentId, 'source-category');
    expect(restored['source-child-category']!.type, 'expense');
    expect(restored['source-income-category']!.type, 'income');
    expect(restored['source-category']!.parentId, isNull);
  });
  test('a loan to bank transfer (disbursement) restores', () async {
    final p = unlocked.clone();
    _entry(p, 'transfer-debit')['account_id'] = 'source-loan';
    _entry(p, 'transfer-credit')['account_id'] = 'source-bank';
    await target.service.restore(
      bytes: await unlocked.seal(p),
      passphrase: _password,
    );
    final restored = await (target.db.select(
      target.db.ledgerEntries,
    )..where((t) => t.id.equals('source-transfer-debit'))).getSingle();
    expect(restored.accountId, 'source-loan');
  });
  // The seed's transfer becomes an imported bank credit plus its derived cash
  // debit, and the EMI schedule sits on the derived leg's account (PAR-1).
  _Json derivedLegPayload() {
    final p = unlocked.clone();
    final credit = _entry(p, 'transfer-credit');
    credit['account_id'] = 'source-bank';
    credit['source'] = 'import';
    credit['import_batch_id'] = 'source-import';
    final debit = _entry(p, 'transfer-debit');
    debit['account_id'] = 'source-cash';
    debit['source'] = 'derived';
    debit['import_batch_id'] = 'source-import';
    final emi = _schedule(p, 'emi');
    emi['account_id'] = 'source-cash';
    emi['counter_account_id'] = 'source-bank';
    return p;
  }

  test('a derived leg with a skipped schedule outcome restores (PAR-1 '
      'control)', () async {
    await target.service.restore(
      bytes: await unlocked.seal(derivedLegPayload()),
      passphrase: _password,
    );
    final restored = await (target.db.select(
      target.db.ledgerEntries,
    )..where((t) => t.id.equals('source-transfer-debit'))).getSingle();
    expect(restored.source, 'derived');
  });
  test('a matched outcome on a derived leg is refused (PAR-1)', () async {
    final p = derivedLegPayload();
    final outcome = _outcome(p, 'emi');
    outcome['status'] = 'matched';
    outcome['ledger_entry_id'] = 'source-transfer-debit';
    await rejects(await unlocked.seal(p), code: BackupError.invalidData);
  });
  test('excessive JSON nesting is bounded before decode', () async {
    await rejects(
      await unlocked.sealText('${'[' * 40}0${']' * 40}'),
      code: BackupError.tooLarge,
    );
  });
  test('duplicate JSON keys are rejected rather than guessed', () async {
    final text = jsonEncode(
      unlocked.json,
    ).replaceFirst('"formatVersion":1', '"formatVersion":99,"formatVersion":1');
    await rejects(await unlocked.sealText(text), code: BackupError.invalidData);
  });
  test('too many logical rows is bounded', () async {
    final p = unlocked.clone();
    final rows = _rows(p, 'categories');
    final row = Map<String, Object?>.from(rows.first);
    rows.addAll(List.generate(BackupService.maxRowsPerTable, (_) => row));
    await rejects(await unlocked.seal(p), code: BackupError.tooLarge);
  });
  test('file write failure after one staged file leaves active DB and files unchanged', () async {
    target.keys.failReadAt = target.keys.reads + 2;
    await rejects(backup, code: BackupError.storageFailure);
    expect(
      (await target.files.list()).map((f) => f.id).toSet(),
      oldFiles.keys.toSet(),
    );
  });
  test(
    'active SQL failure rolls back all deletes/inserts and staged files',
    () async {
      await target.db.customStatement(
        "CREATE TRIGGER reject_restore BEFORE INSERT ON accounts BEGIN SELECT RAISE(ABORT, 'PRIVATE SQL financial data'); END",
      );
      await rejects(backup, code: BackupError.databaseFailure);
      expect(
        (await target.files.list()).map((f) => f.id).toSet(),
        oldFiles.keys.toSet(),
      );
      await target.db.customStatement('DROP TRIGGER reject_restore');
      await target.service.restore(bytes: backup, passphrase: _password);
      expect(
        await target.snapshot(ignoreFileIds: true, excludePrices: true),
        await source.snapshot(ignoreFileIds: true, excludePrices: true),
      );
    },
  );
  test('cleanup failure after commit still returns success', () async {
    target.keys.failAfter = target.keys.reads + 2;
    await target.service.restore(bytes: backup, passphrase: _password);
    expect(
      await target.snapshot(ignoreFileIds: true, excludePrices: true),
      await source.snapshot(ignoreFileIds: true, excludePrices: true),
    );
    target.keys.failAfter = null;
    expect((await target.files.list()).length, oldFiles.length + 2);
    for (final row in await target.db.select(target.db.attachments).get()) {
      await target.files.read(row.fileId);
    }
  });
  test('restore snapshots caller-owned bytes at invocation', () async {
    final bytes = Uint8List.fromList(backup);
    final restored = target.service.restore(
      bytes: bytes,
      passphrase: _password,
    );
    bytes.fillRange(0, bytes.length, 0);
    await restored;
    expect(
      await target.snapshot(ignoreFileIds: true, excludePrices: true),
      await source.snapshot(ignoreFileIds: true, excludePrices: true),
    );
  });
  test('failed queued call does not poison later calls', () async {
    final failed = target.service.restore(
      bytes: Uint8List(0),
      passphrase: _password,
    );
    final successful = target.service.restore(
      bytes: backup,
      passphrase: _password,
    );
    await expectLater(failed, throwsA(isA<BackupException>()));
    await successful;
    expect(
      await target.snapshot(ignoreFileIds: true, excludePrices: true),
      await source.snapshot(ignoreFileIds: true, excludePrices: true),
    );
  });
  test('errors and failure paths log no secrets', () async {
    final logs = <String>[];
    await runZoned(
      () async {
        await rejects(backup, password: 'PRIVATE wrong password');
        final p = unlocked.clone();
        _rows(p, 'ledger_entries').first['account_id'] =
            'PRIVATE missing account';
        await rejects(await unlocked.seal(p));
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, text) => logs.add(text),
      ),
    );
    expect(logs, isEmpty);
    for (final code in BackupError.values) {
      expect(BackupException(code).toString(), 'BackupException(${code.name})');
    }
  });
  test('export refuses missing receipt rather than omitting it', () async {
    final row = (await target.db.select(target.db.attachments).get()).first;
    await target.files.delete(row.fileId);
    await expectLater(
      target.service.export(passphrase: _password),
      throwsA(
        isA<BackupException>().having(
          (e) => e.code,
          'code',
          BackupError.storageFailure,
        ),
      ),
    );
    expect(await target.snapshot(), before);
  });
  test('export refuses incomplete cross-row state', () async {
    await target.db.customStatement(
      "DELETE FROM ledger_entries WHERE id = 'old-transfer-credit'",
    );
    await expectLater(
      target.service.export(passphrase: _password),
      throwsA(
        isA<BackupException>().having(
          (e) => e.code,
          'code',
          BackupError.invalidData,
        ),
      ),
    );
  });
  test(
    'empty database round-trip is supported without touching device keys',
    () async {
      final empty = await _Harness.create();
      try {
        final bytes = await empty.service.export(passphrase: _password);
        await target.service.restore(bytes: bytes, passphrase: _password);
        expect(await target.snapshot(), await empty.snapshot());
        expect(await empty.keys.read(KeyNames.attachments), isNull);
      } finally {
        await empty.close();
      }
    },
  );
  test('import schema additions (profile, batch state, matched row, 3-day legs, derived leg) round-trip', () async {
    final custom = await _Harness.create();
    addTearDown(custom.close);
    await custom.seed('custom');
    // The card holds a committed batch, so it is statement-tracked (D-044).
    await custom.db.customStatement(
      "UPDATE accounts SET tracking = 'statement' WHERE id = 'custom-card'",
    );
    // Add an account with statement tracking + number_last4, a second batch on
    // the card, a 3-day-apart cardPayment pair, a derived cash leg, a matched
    // import row pointing at a manual entry, and an undone batch.
    await custom.insert('accounts', {
      'id': 'custom-bank-2',
      'name': 'Custom Bank 2',
      'type': 'bank',
      'opening_date': '2024-01-01',
      'opening_paise': 500000,
      'number_last4': '4321',
      'tracking': 'statement',
    });
    await custom.insert('bank_profiles', {
      'id': 'custom-ai-profile',
      'owner_id': defaultProfileId,
      'name': 'Card AI Profile',
      'institution': 'Card Issuer',
      'statement_type': 'creditCard',
      'source_format': 'pdf',
      'config_json': jsonEncode({
        'kind': 'pdf',
        'config': PdfLayout(
          statementType: StatementType.creditCard,
          columns: [
            LayoutColumn(field: LayoutField.date, left: 10, right: 80),
            LayoutColumn(field: LayoutField.narration, left: 80, right: 300),
            LayoutColumn(field: LayoutField.amount, left: 300, right: 400),
          ],
        ).toJson(),
      }),
      'signature': 'CARD SUMMARY',
      'origin': 'ai',
      'archived': 0,
      'created_at': _audit,
      'updated_at': _audit,
    });
    await custom.insert('import_batches', {
      'id': 'custom-card-batch',
      'account_id': 'custom-card',
      'file_hash': 'c' * 64,
      'parser_id': 'pdf/v1',
      'status': 'committed',
      'period_start': '2024-02-01',
      'period_end': '2024-02-29',
      'evidence_json': _batchEvidence('pdf/v1', type: StatementType.creditCard),
      'created_at': _audit,
      'profile_id': 'custom-ai-profile',
      'source_name': 'card_feb.pdf',
      'statement_type': 'creditCard',
      'opening_paise': -10000,
      'closing_paise': -5000,
      'reconcile_status': 'reconciled',
      'committed_at': _audit,
    });
    await custom.insert('import_batches', {
      'id': 'custom-undone-batch',
      'account_id': 'custom-bank-2',
      'file_hash': 'd' * 64,
      'evidence_json': _batchEvidence('generic-v1'),
      'status': 'undone',
      'reconcile_status': 'acceptedIncomplete',
      'created_at': _audit,
      'committed_at': _audit,
      'undone_at': '2024-03-02T12:00:00.000Z',
    });
    // A second committed batch on the bank, whose entry another batch's row
    // matches (a matched entry is always on the matching batch's account).
    await custom.insert('import_batches', {
      'id': 'custom-bank-batch-2',
      'account_id': 'custom-bank',
      'file_hash': 'e' * 64,
      'evidence_json': _batchEvidence('generic-v1'),
      'status': 'committed',
      'reconcile_status': 'acceptedIncomplete',
      'created_at': _audit,
      'committed_at': _audit,
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-other-batch-credit',
      'account_id': 'custom-bank',
      'date': '2024-02-13',
      'amount_paise': 25000,
      'direction': 'credit',
      'kind': 'income',
      'category_id': 'custom-income-category',
      'merchant': null,
      'note': '',
      'reviewed': 0,
      'rule_id': null,
      'income_source_id': 'custom-income-source',
      'link_group_id': null,
      'original_transaction_id': null,
      'import_batch_id': 'custom-bank-batch-2',
      'source': 'import',
      'narration': 'MATCHED OTHER',
      'created_at': _audit,
      'updated_at': _audit,
    });
    // Movement pair 3 days apart across two committed batches.
    await custom.insert('movement_links', {
      'id': 'custom-pair-3d',
      'kind': 'cardPayment',
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-pair-debit',
      'account_id': 'custom-bank',
      'date': '2024-02-10',
      'amount_paise': 25000,
      'direction': 'debit',
      'kind': 'cardPayment',
      'link_group_id': 'custom-pair-3d',
      'import_batch_id': 'custom-import',
      'source': 'import',
      'narration': 'CC BILL PAY',
      'created_at': _audit,
      'updated_at': _audit,
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-pair-credit',
      'account_id': 'custom-card',
      'date': '2024-02-13',
      'amount_paise': 25000,
      'direction': 'credit',
      'kind': 'cardPayment',
      'link_group_id': 'custom-pair-3d',
      'import_batch_id': 'custom-card-batch',
      'source': 'import',
      'narration': 'PAYMENT RECEIVED',
      'created_at': _audit,
      'updated_at': _audit,
    });
    // Derived counter-leg on manual cash account linked to import leg of same batch.
    await custom.insert('movement_links', {
      'id': 'custom-derived-link',
      'kind': 'transfer',
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-atm-import',
      'account_id': 'custom-bank',
      'date': '2024-02-15',
      'amount_paise': 5000,
      'direction': 'debit',
      'kind': 'transfer',
      'link_group_id': 'custom-derived-link',
      'import_batch_id': 'custom-import',
      'source': 'import',
      'narration': 'ATM WDL',
      'created_at': _audit,
      'updated_at': _audit,
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-atm-derived',
      'account_id': 'custom-cash',
      'date': '2024-02-15',
      'amount_paise': 5000,
      'direction': 'credit',
      'kind': 'transfer',
      'link_group_id': 'custom-derived-link',
      'import_batch_id': 'custom-import',
      'source': 'derived',
      'narration': 'ATM WDL',
      'created_at': _audit,
      'updated_at': _audit,
    });
    // Import row matching an existing manual entry, and one matching another batch's entry.
    await custom.insert('import_rows', {
      'id': 'custom-matched-row',
      'batch_id': 'custom-import',
      'ordinal': 1,
      'evidence_json': _rowEvidence(
        1,
        'MATCHED',
        paise: 7000,
        direction: EntryDirection.credit,
      ),
      'decision_json': _decision(
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: 'custom-income',
        ),
      ),
      'matched_entry_id': 'custom-income',
    });
    await custom.insert('import_rows', {
      'id': 'custom-matched-other-row',
      'batch_id': 'custom-import',
      'ordinal': 2,
      'evidence_json': _rowEvidence(
        2,
        'MATCHED OTHER',
        paise: 25000,
        direction: EntryDirection.credit,
      ),
      'decision_json': _decision(
        RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: 'custom-other-batch-credit',
        ),
      ),
      'matched_entry_id': 'custom-other-batch-credit',
    });
    // Movement pair at exact 7-day boundary.
    await custom.insert('movement_links', {
      'id': 'custom-pair-7d',
      'kind': 'transfer',
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-pair-7d-debit',
      'account_id': 'custom-bank',
      'date': '2024-02-10',
      'amount_paise': 1500,
      'direction': 'debit',
      'kind': 'transfer',
      'link_group_id': 'custom-pair-7d',
      'source': 'manual',
      'narration': 'BOUNDARY 7D',
      'created_at': _audit,
      'updated_at': _audit,
    });
    await custom.insert('ledger_entries', {
      'id': 'custom-pair-7d-credit',
      'account_id': 'custom-bank-2',
      'date': '2024-02-17',
      'amount_paise': 1500,
      'direction': 'credit',
      'kind': 'transfer',
      'link_group_id': 'custom-pair-7d',
      'source': 'manual',
      'narration': 'BOUNDARY 7D',
      'created_at': _audit,
      'updated_at': _audit,
    });

    final exported = await custom.service.export(passphrase: _password);
    await target.service.restore(bytes: exported, passphrase: _password);
    expect(
      await target.snapshot(ignoreFileIds: true, excludePrices: true),
      await custom.snapshot(ignoreFileIds: true, excludePrices: true),
    );
    final restoredProfile = await (target.db.select(
      target.db.bankProfiles,
    )..where((t) => t.id.equals('custom-ai-profile'))).getSingle();
    expect(restoredProfile.origin, 'ai');
    final restoredBatch = await (target.db.select(
      target.db.importBatches,
    )..where((t) => t.id.equals('custom-card-batch'))).getSingle();
    expect(restoredBatch.reconcileStatus, 'reconciled');
    expect(restoredBatch.profileId, 'custom-ai-profile');
    final restoredMatched = await (target.db.select(
      target.db.importRows,
    )..where((t) => t.id.equals('custom-matched-row'))).getSingle();
    expect(restoredMatched.matchedEntryId, 'custom-income');
    final restoredDerived = await (target.db.select(
      target.db.ledgerEntries,
    )..where((t) => t.id.equals('custom-atm-derived'))).getSingle();
    expect(restoredDerived.source, 'derived');
  });
}

_Json _tables(_Json p) => p['tables']! as _Json;
List<_Json> _rows(_Json p, String name) =>
    ((_tables(p)[name]! as _Json)['rows']! as List<Object?>).cast<_Json>();
_Json _entry(_Json p, String suffix) =>
    _rows(p, 'ledger_entries').singleWhere((r) => r['id'] == 'source-$suffix');
_Json _category(_Json p, String suffix) =>
    _rows(p, 'categories').singleWhere((r) => r['id'] == 'source-$suffix');
_Json _rule(_Json p, String id) =>
    _rows(p, 'rules').singleWhere((r) => r['id'] == id);
_Json _incomeSource(_Json p, String suffix) =>
    _rows(p, 'income_sources').singleWhere((r) => r['id'] == 'source-$suffix');
_Json _schedule(_Json p, String suffix) => _rows(
  p,
  'recurring_schedules',
).singleWhere((r) => r['id'] == 'source-sched-$suffix');
List<_Json> _changes(_Json p, String suffix) => _rows(
  p,
  'schedule_changes',
).where((r) => r['schedule_id'] == 'source-sched-$suffix').toList();
_Json _tag(_Json p) =>
    _rows(p, 'tags').singleWhere((r) => r['id'] == 'source-tag');
_Json _entryTag(_Json p) => _rows(p, 'entry_tags').single;
_Json _outcome(_Json p, String suffix) => _rows(
  p,
  'expected_entries',
).singleWhere((r) => r['id'] == 'source-outcome-$suffix');

_Json _holding(_Json p, String suffix) =>
    _rows(p, 'holdings').singleWhere((r) => r['id'] == 'source-hold-$suffix');
_Json _itx(_Json p, String suffix) => _rows(
  p,
  'investment_txns',
).singleWhere((r) => r['id'] == 'source-itx-$suffix');
_Json _valuation(_Json p) => _rows(p, 'valuations').single;

/// One row in every investment table, including a `prices` row, and one
/// holding per kind of terms (TASK-069). Part of [_Harness.seed].
Future<void> _seedInvestments(_Harness h, String prefix) async {
  String id(String name) => '$prefix-$name';
  await h.insert('instrument_categories', {
    'id': id('icat'),
    'name': 'PRIVATE funds',
    'asset_class': 'equity',
  });
  for (final (name, method, archived) in const [
    ('ins-nav', 'nav', false),
    ('ins-fd', 'fd_accrual', false),
    ('ins-principal', 'principal', false),
    ('ins-manual', 'manual', false),
    ('ins-archived', 'nav', true),
  ]) {
    await h.insert('instruments', {
      'id': id(name),
      'category_id': id('icat'),
      'name': 'PRIVATE $name',
      'isin': name == 'ins-nav' ? 'INF000S01011' : null,
      'amfi_code': name == 'ins-nav' ? '900001' : null,
      'symbol': name == 'ins-nav' ? 'SYNFUND' : null,
      'valuation_method': method,
      'archived': archived ? 1 : 0,
    });
  }
  Future<void> holding(
    String name,
    String instrument, {
    String ref = '',
    int? rateBp,
    String? maturity,
    String? compounding,
    String? payout,
  }) => h.insert('holdings', {
    'id': id(name),
    'instrument_id': id(instrument),
    'account_ref': ref,
    'opened_on': '2024-01-10',
    'rate_bp': rateBp,
    'maturity_date': maturity,
    'compounding': compounding,
    'payout': payout,
  });
  await holding('hold-nav', 'ins-nav', ref: 'PRIVATE-FOLIO-1');
  await holding(
    'hold-fd',
    'ins-fd',
    ref: 'PRIVATE-FD-1',
    rateBp: 725,
    maturity: '2025-01-10',
    compounding: 'quarterly',
    payout: 'cumulative',
  );
  // A loan given: only a maturity date, no FD terms.
  await holding('hold-principal', 'ins-principal', maturity: '2026-01-10');
  await holding('hold-manual', 'ins-manual', ref: 'PRIVATE-PPF');
  await h.insert('cas_batches', {
    'id': id('cas'),
    'file_hash': 'a' * 64,
    'cas_type': 'rta',
    'period_start': '2024-01-01',
    'period_end': '2024-03-31',
    'status': 'committed',
    'evidence_json': const CasBatchEvidence(
      parserVersion: 'synthetic-v1',
      ready: 1,
      nothingToDo: 0,
      blocked: 0,
      blockedSchemes: [],
      txnsCreated: 1,
      duplicatesSkipped: 0,
      ignoredLines: 0,
      createdInstrumentIds: [],
      createdHoldingIds: [],
      insertedPrices: [],
    ).toJsonString(),
    'created_at': _audit,
  });
  Future<void> txn(
    String name,
    String holding,
    String date,
    String type, {
    int? units,
    int? price,
    int? amount,
    bool cas = false,
  }) => h.insert('investment_txns', {
    'id': id(name),
    'holding_id': id(holding),
    'date': date,
    'type': type,
    'units_micro': units,
    'price_micro': price,
    'amount_paise': amount,
    'source': cas ? 'cas' : 'manual',
    'cas_batch_id': cas ? id('cas') : null,
    // The only CAS row is the batch's file line 1.
    'evidence_json': cas
        ? jsonEncode({'line': 1, 'raw': 'PRIVATE CAS ROW 1'})
        : '{}',
    'note': 'PRIVATE note',
    'created_at': _audit,
    'updated_at': _audit,
  });
  await txn(
    'itx-buy',
    'hold-nav',
    '2024-02-01',
    'buy',
    units: 10000000,
    price: 50000000,
    amount: 50000,
    cas: true,
  );
  await txn(
    'itx-sell',
    'hold-nav',
    '2024-02-15',
    'sell',
    units: 4000000,
    price: 55000000,
    amount: 22000,
  );
  await txn('itx-fd', 'hold-fd', '2024-01-10', 'buy', amount: 10000000);
  await txn(
    'itx-loan',
    'hold-principal',
    '2024-01-10',
    'opening',
    amount: 5000000,
  );
  await txn('itx-ppf', 'hold-manual', '2024-01-10', 'buy', amount: 150000);
  await h.insert('valuations', {
    'id': id('val'),
    'holding_id': id('hold-manual'),
    'date': '2024-03-31',
    'value_paise': 160000,
    'note': 'PRIVATE passbook',
  });
  await h.insert('prices', {
    'instrument_id': id('ins-nav'),
    'date': '2024-02-29',
    'price_micro': 55000000,
    'source': 'amfi',
  });
}

/// Turns the seed's import batch into a consistent `undone` state, as a real
/// undo leaves it: no entries of the batch, nothing pointing at them, and no
/// outcome matched to them.
void _undoImportFully(_Json p) {
  _undoImport(p);
  _rows(
    p,
    'expected_entries',
  ).removeWhere((r) => r['id'] == 'source-outcome-sub');
  const batchId = 'source-import';
  final entries = _rows(p, 'ledger_entries');
  final removed = {
    for (final row in entries)
      if (row['import_batch_id'] == batchId) row['id'],
  };
  removed.addAll([
    for (final row in entries)
      if (removed.contains(row['original_transaction_id'])) row['id'],
  ]);
  entries.removeWhere((r) => removed.contains(r['id']));
  final linkIds = {
    for (final row in entries)
      if (row['link_group_id'] != null) row['link_group_id'],
  };
  _rows(p, 'movement_links').removeWhere((r) => !linkIds.contains(r['id']));
  _rows(
    p,
    'expected_entries',
  ).removeWhere((r) => removed.contains(r['ledger_entry_id']));
  _rows(
    p,
    'attachment_links',
  ).removeWhere((r) => removed.contains(r['ledger_entry_id']));
  for (final row in _rows(p, 'import_rows')) {
    if (row['batch_id'] == batchId) {
      row['ledger_entry_id'] = null;
      row['matched_entry_id'] = null;
    }
  }
  _recount(p);
}

void _undoImport(_Json p) {
  final batch = _rows(p, 'import_batches').single;
  batch['status'] = 'undone';
  batch['undone_at'] = _audit;
}

/// Adds two valid link groups (TASK-086): the CAS `buy` ↔ a same-day ₹500
/// bank investment debit, and a new `dividend_payout` on the manual holding ↔
/// a same-day bank income credit.
void _addLinkGroups(_Json p) {
  _rows(p, 'ledger_entries').addAll([
    {
      ..._entry(p, 'investment'),
      'id': 'source-link-buy',
      'date': '2024-02-01',
      'amount_paise': 50000,
    },
    {
      ..._entry(p, 'income'),
      'id': 'source-link-div',
      'date': '2024-02-20',
      'amount_paise': 1000,
    },
  ]);
  _itx(p, 'buy')['ledger_entry_id'] = 'source-link-buy';
  _rows(p, 'investment_txns').add({
    ..._itx(p, 'ppf'),
    'id': 'source-itx-div',
    'date': '2024-02-20',
    'type': 'dividend_payout',
    'amount_paise': 1000,
    'ledger_entry_id': 'source-link-div',
  });
  _recount(p);
}

/// Makes the manifest agree with the rows after an attack added or removed
/// some, so the rule under test is what rejects the backup.
void _recount(_Json p) {
  final counts = (p['manifest']! as _Json)['rowCounts']! as _Json;
  for (final name in counts.keys.toList()) {
    counts[name] = _rows(p, name).length;
  }
}

/// An import batch `evidence_json` shaped like the repository's (TASK-076).
String _batchEvidence(
  String parserId, {
  StatementType type = StatementType.bank,
  int? opening,
  int? closing,
}) => jsonEncode({
  'parserId': parserId,
  'metadata': StatementMetadata(
    type: type,
    openingBalance: opening == null ? null : Money(opening),
    closingBalance: closing == null ? null : Money(closing),
  ).toJson(),
  'issues': const <Object?>[],
  'summary': {'openingChange': false},
});

/// An `import_rows.evidence_json` from a real [ParsedRow]; [raw] is its text.
String _rowEvidence(
  int ordinal,
  String raw, {
  required int paise,
  EntryDirection direction = EntryDirection.debit,
}) => jsonEncode(
  ParsedRow(
    ordinal: ordinal,
    narration: 'SYNTH ROW $ordinal',
    date: LocalDate.parse('2024-02-01'),
    amount: Money(paise),
    direction: direction,
    raw: {'raw': raw},
  ).toJson(),
);

String _decision(RowDecision decision) => jsonEncode(decision.toJson());

/// A `rules` row whose JSON and condition key come from the real codec.
_Json _ruleRow(
  String id,
  String name,
  RuleSource source,
  List<RuleCondition> conditions,
  RuleActions actions, {
  bool enabled = true,
}) {
  final rule = Rule(
    id: id,
    name: name,
    source: source,
    enabled: enabled,
    conditions: conditions,
    actions: actions,
  );
  return {
    'id': rule.id,
    'owner_id': defaultProfileId,
    'name': rule.name,
    'source': rule.source.name,
    'priority': rule.priority,
    'enabled': rule.enabled ? 1 : 0,
    'conditions_json': jsonEncode(encodeConditions(rule.conditions)),
    'actions_json': jsonEncode(encodeActions(rule.actions)),
    'condition_key': rule.conditionKey,
    'created_at': _audit,
    'updated_at': _audit,
  };
}

bool _contains(Uint8List haystack, Uint8List needle) {
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var match = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) return true;
  }
  return false;
}

final class _Unlocked {
  _Unlocked(this.header, this.key, this.json);
  final Uint8List header;
  final SecretKey key;
  final _Json json;
  static Future<_Unlocked> open(Uint8List backup) async {
    final key =
        await Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 210000,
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
  Future<Uint8List> seal(_Json value) => sealText(jsonEncode(value));
  Future<Uint8List> sealText(String text) async {
    final bytes = utf8.encode(text);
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

final class _FailingKeys extends InMemoryKeyStore {
  int reads = 0;
  int? failReadAt;
  int? failAfter;
  @override
  Future<Uint8List?> read(String name) async {
    reads++;
    if (reads == failReadAt || (failAfter != null && reads > failAfter!)) {
      throw StateError('PRIVATE key storage path');
    }
    return super.read(name);
  }
}

final class _Harness {
  _Harness(this.root, this.directory, this.db, this.keys, this.files)
    : service = BackupService(database: db, files: files);
  final Directory root;
  final Directory directory;
  final AppDatabase db;
  final _FailingKeys keys;
  final EncryptedFileStore files;
  final BackupService service;
  static Future<_Harness> create() async {
    final root = await Directory.systemTemp.createTemp('backup-test-');
    final directory = Directory('${root.path}/attachments');
    final keys = _FailingKeys();
    return _Harness(
      root,
      directory,
      AppDatabase(NativeDatabase.memory()),
      keys,
      EncryptedFileStore(directory: directory, keyStore: keys),
    );
  }

  Future<void> close() async {
    await db.close();
    await root.delete(recursive: true);
  }

  Future<void> insert(String table, _Json row) => db.customStatement(
    'INSERT INTO "$table" (${row.keys.map((k) => '"$k"').join(',')}) '
    'VALUES (${List.filled(row.length, '?').join(',')})',
    row.values.toList(),
  );
  Future<int> count(String table) async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM "$table"').getSingle())
          .read<int>('n');
  Future<String> snapshot({
    bool ignoreFileIds = false,
    bool excludePrices = false,
  }) async {
    final tables = <String, Object?>{};
    for (final table in db.allTables) {
      final name = table.actualTableName;
      // Both excluded tables (prices, ai_insights) are emptied by a restore.
      if (excludePrices && (name == 'prices' || name == 'ai_insights')) {
        continue;
      }
      final rows =
          (await db
                  .customSelect(
                    'SELECT * FROM "$name" ORDER BY ${switch (name) {
                      'app_settings' => '"key"',
                      'schedule_changes' => '"schedule_id", "effective_month"',
                      'prices' => '"instrument_id", "date"',
                      'entry_tags' => '"entry_id", "tag_id"',
                      'budget_templates' => '"category_id"',
                      'budgets' => '"owner_id", "month", "category_id"',
                      'networth_snapshots' => '"owner_id", "month"',
                      _ => '"id"',
                    }}',
                  )
                  .get())
              .map((r) => Map<String, Object?>.from(r.data))
              .toList();
      if (ignoreFileIds && name == 'attachments') {
        for (final row in rows) {
          row.remove('file_id');
        }
      }
      tables[name] = rows;
    }
    return jsonEncode(tables);
  }

  Future<void> seed(String prefix) async {
    String id(String name) => '$prefix-$name';
    for (final type in ['bank', 'cash', 'creditCard', 'loan']) {
      await insert('accounts', {
        'id': id(type == 'creditCard' ? 'card' : type),
        'name': '$prefix $type',
        'type': type,
        'opening_date': '2024-01-01',
        'opening_paise': type == 'bank' ? 9223372036854775807 : -100,
        'archived': 1,
        // The bank account holds the committed import batch (D-044).
        if (type == 'bank') 'tracking': 'statement',
      });
    }
    await insert('categories', {
      'id': id('category'),
      'name': 'PRIVATE groceries',
      'archived': 1,
    });
    await insert('categories', {
      'id': id('child-category'),
      'name': 'PRIVATE delivery',
      'parent_id': id('category'),
    });
    await insert('categories', {
      'id': id('income-category'),
      'name': 'PRIVATE salary',
      'type': 'income',
    });
    await insert('income_sources', {
      'id': id('income-source'),
      'name': 'PRIVATE employer',
      'type': 'salary',
    });
    await insert('income_sources', {
      'id': id('archived-source'),
      'name': 'PRIVATE old employer',
      'type': 'other',
      'archived': 1,
    });
    await insert(
      'rules',
      _ruleRow(
        id('rule'),
        'Shop mart',
        RuleSource.manual,
        [PayeeEquals('shop mart')],
        RuleActions(kind: TransactionKind.expense, categoryId: id('category')),
        enabled: false,
      ),
    );
    await insert(
      'rules',
      _ruleRow(
        'builtin.$prefix',
        'Swiggy',
        RuleSource.builtin,
        [NarrationContains('swiggy order')],
        RuleActions(kind: TransactionKind.expense, categoryId: id('category')),
      ),
    );
    await insert(
      'rules',
      _ruleRow(
        id('income-rule'),
        'Salary credit',
        RuleSource.learned,
        [
          NarrationContains('salary credit'),
          const DirectionIs(EntryDirection.credit),
        ],
        RuleActions(
          kind: TransactionKind.income,
          categoryId: id('income-category'),
          incomeSourceId: id('income-source'),
        ),
      ),
    );
    await insert(
      'rules',
      _ruleRow(
        id('hint-rule'),
        'Card bill',
        RuleSource.manual,
        [NarrationContains('card bill pay')],
        RuleActions(
          movementHint: MovementHint(
            kind: TransactionKind.cardPayment,
            counterAccountId: id('card'),
          ),
        ),
      ),
    );
    await insert('bank_profiles', {
      'id': id('profile'),
      'owner_id': defaultProfileId,
      'name': '$prefix bank profile',
      'institution': 'Test Bank',
      'statement_type': 'bank',
      'source_format': 'csv',
      'config_json': jsonEncode({
        'kind': 'csv',
        'config': const CsvMapping(
          dateColumn: 'date',
          narrationColumn: 'narration',
          debitColumn: 'debit',
          creditColumn: 'credit',
        ).toJson(),
      }),
      'signature': 'date,narration,debit,credit',
      'origin': 'manual',
      'archived': 0,
      'created_at': _audit,
      'updated_at': _audit,
    });
    await insert('import_batches', {
      'id': id('import'),
      'account_id': id('bank'),
      'file_hash': 'a' * 64,
      'parser_id': 'generic-v1',
      'status': 'committed',
      'period_start': '2024-01-01',
      'period_end': '2024-03-01',
      'evidence_json': _batchEvidence(
        'generic-v1',
        opening: 100000,
        closing: 90000,
      ),
      'created_at': _audit,
      'profile_id': id('profile'),
      'source_name': 'statement.csv',
      'statement_type': 'bank',
      'opening_paise': 100000,
      'closing_paise': 90000,
      'reconcile_status': 'reconciled',
      'committed_at': _audit,
    });
    Future<void> ledger(
      String name, {
      String category = 'category',
      String account = 'bank',
      String kind = 'expense',
      String direction = 'debit',
      int amount = 10000,
      String? link,
      String? original,
      String? import,
      String date = '2024-02-01',
      bool withCategory = true,
      String? merchant,
      String note = '',
      bool reviewed = false,
      String? rule,
      String? incomeSource,
    }) => insert('ledger_entries', {
      'id': id(name),
      'account_id': id(account),
      'date': date,
      'amount_paise': amount,
      'direction': direction,
      'kind': kind,
      'category_id': withCategory ? id(category) : null,
      'merchant': merchant,
      'note': note,
      'reviewed': reviewed ? 1 : 0,
      'rule_id': rule == null ? null : id(rule),
      'income_source_id': incomeSource == null ? null : id(incomeSource),
      'link_group_id': link == null ? null : id(link),
      'original_transaction_id': original == null ? null : id(original),
      'import_batch_id': import == null ? null : id(import),
      'source': import == null ? 'manual' : 'import',
      'narration': '$prefix expense PRIVATE',
      'created_at': _audit,
      'updated_at': _audit,
    });
    await ledger('z-expense', import: 'import', rule: 'rule');
    await ledger(
      'old-income',
      kind: 'income',
      direction: 'credit',
      category: 'income-category',
      amount: 3000,
      incomeSource: 'archived-source',
    );
    await ledger(
      'investment',
      kind: 'investment',
      withCategory: false,
      merchant: 'Broker',
      note: 'Monthly SIP',
      reviewed: true,
      amount: 5000,
    );
    await ledger(
      'income',
      kind: 'income',
      direction: 'credit',
      category: 'income-category',
      amount: 7000,
      incomeSource: 'income-source',
    );
    await ledger(
      'a-refund',
      kind: 'refund',
      direction: 'credit',
      amount: 500,
      original: 'z-expense',
      date: '2024-02-02',
    );
    await ledger(
      'reimbursement',
      kind: 'reimbursement',
      direction: 'credit',
      amount: 15000,
      original: 'z-expense',
      date: '2024-02-02',
    );
    for (final kind in ['transfer', 'cardPayment']) {
      await insert('movement_links', {'id': id(kind), 'kind': kind});
      await ledger('$kind-debit', kind: kind, link: kind, amount: 123);
      await ledger(
        '$kind-credit',
        kind: kind,
        link: kind,
        amount: 123,
        account: kind == 'transfer' ? 'cash' : 'card',
        direction: 'credit',
      );
    }
    await insert('import_rows', {
      'id': id('import-row'),
      'batch_id': id('import'),
      'ordinal': 0,
      'evidence_json': _rowEvidence(0, 'PRIVATE', paise: 10000),
      'decision_json': _decision(RowDecision(action: RowAction.create)),
      'ledger_entry_id': id('z-expense'),
    });
    Future<void> schedule(
      String name,
      String type, {
      String? counter,
      String? category,
      String? incomeSource,
      String? matchKey,
      int tolerance = 0,
      String? end,
      bool active = true,
      required Map<String, int> amounts,
    }) async {
      await insert('recurring_schedules', {
        'id': id(name),
        'type': type,
        'name': 'PRIVATE $name',
        'day_of_month': 31,
        'account_id': id('bank'),
        'counter_account_id': counter == null ? null : id(counter),
        'category_id': category == null ? null : id(category),
        'income_source_id': incomeSource == null ? null : id(incomeSource),
        'match_key': matchKey,
        'amount_tolerance_bp': tolerance,
        'start_month': '2024-01',
        'end_month': end,
        'active': active ? 1 : 0,
        'created_at': _audit,
        'updated_at': _audit,
      });
      for (final amount in amounts.entries) {
        await insert('schedule_changes', {
          'schedule_id': id(name),
          'effective_month': amount.key,
          'amount_paise': amount.value,
        });
      }
    }

    Future<void> outcome(String name, String schedule, {String? entry}) =>
        insert('expected_entries', {
          'id': id(name),
          'schedule_id': id(schedule),
          'month': '2024-02',
          'status': entry == null ? 'skipped' : 'matched',
          'ledger_entry_id': entry == null ? null : id(entry),
          'created_at': _audit,
        });
    await schedule(
      'sched-sip',
      'sip',
      amounts: {'2024-01': 5000, '2024-03': 6000},
    );
    await schedule(
      'sched-salary',
      'salary',
      category: 'income-category',
      incomeSource: 'income-source',
      matchKey: 'private employer',
      amounts: {'2024-01': 7000},
    );
    await schedule(
      'sched-emi',
      'emi',
      counter: 'loan',
      end: '2024-12',
      active: false,
      amounts: {'2024-01': 123},
    );
    await schedule(
      'sched-sub',
      'subscription',
      tolerance: 1500,
      amounts: {'2024-01': 9000},
    );
    await outcome('outcome-sip', 'sched-sip', entry: 'investment');
    await outcome('outcome-salary', 'sched-salary', entry: 'income');
    await outcome('outcome-emi', 'sched-emi');
    // Matched to an imported entry of a committed batch.
    await outcome('outcome-sub', 'sched-sub', entry: 'z-expense');
    await insert('tags', {'id': id('tag'), 'name': 'Goa trip'});
    await insert('entry_tags', {
      'entry_id': id('investment'),
      'tag_id': id('tag'),
    });
    // Budgets of an archived top-level category are valid in a backup (D-065).
    await insert('budget_templates', {
      'category_id': id('category'),
      'amount_paise': 0,
    });
    await insert('budgets', {
      'month': '2024-01',
      'category_id': id('category'),
      'planned_paise': 9223372036854775807,
    });
    // A close record (TASK-118); its totals come from the strict v1 encoder.
    await insert('networth_snapshots', {
      'month': '2021-04',
      'totals_json': syntheticCloseRecords(months: 1).single['totals_json'],
      'closed_at': _audit,
    });
    await _seedInvestments(this, prefix);
    // Regenerable AI cache (TASK-116): excluded from backups.
    await insert('ai_insights', {
      'id': id('ai-review'),
      'month': '2024-03',
      'kind': 'monthlyReview',
      'input_hash': 'a' * 64,
      'prompt_version': 'review-v1',
      'model': 'PRIVATE-model',
      'text_or_json': 'PRIVATE review text',
      'created_at': _audit,
    });
    for (final name in ['receipt', 'empty']) {
      final bytes = name == 'empty' ? Uint8List(0) : _receipt;
      final fileId = await files.store(bytes);
      await insert('attachments', {
        'id': id(name),
        'file_id': fileId,
        'sha256': crypto.sha256.convert(bytes).toString(),
        'display_name': '$name.pdf',
        'media_type': 'application/pdf',
        'size_bytes': bytes.length,
        'created_at': _audit,
      });
      await insert('attachment_links', {
        'id': id('link-$name'),
        'attachment_id': id(name),
        'ledger_entry_id': id('z-expense'),
      });
    }
    await insert('change_logs', {
      'id': id('change'),
      'entity_type': 'transaction',
      'entity_id': id('z-expense'),
      'action': 'edit',
      'previous_json': '{"amountPaise":500}',
      'created_at': _audit,
    });
    await insert('app_settings', {
      'key': 'financialYearStartMonth',
      'value_json': '4',
    });
    await insert('app_settings', {
      'key': 'theme',
      'value_json': '{"mode":"dark"}',
    });
  }
}
