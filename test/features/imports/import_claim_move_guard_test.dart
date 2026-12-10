import 'dart:io';

import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

// An entry an import row claims (adoptExisting) cannot be moved to another
// account or direction: the claim must stay on its batch's account, which a
// backup restore also requires (TASK-076). Synthetic data only.

const _message =
    'This entry is matched by an import. Change that import row or undo the '
    'import first.';

void main() {
  late ImportRepoHarness h;
  late Account bank;
  late Account other;
  late LedgerTransaction manual;

  setUp(() async {
    h = await ImportRepoHarness.create();
    bank = await h.createBankAccount(openingBalance: m(50000));
    other = await h.createBankAccount(name: 'Second Bank');
    manual = await h.personal.addManual(
      accountId: bank.id,
      date: d('2026-04-10'),
      amount: m(5000),
      direction: EntryDirection.debit,
      kind: TransactionKind.unclassified,
      narration: 'SYNTH MANUAL',
    );
  });
  tearDown(() => h.db.close());

  /// Stages a statement whose one row adopts [manual]; commits it if asked.
  Future<String> adopt({required bool commit}) async {
    final batchId = await h.imports.stage(
      accountId: bank.id,
      fileHash: hashOf('claim-guard'),
      sourceName: 'apr.csv',
      statementType: StatementType.bank,
      statement: buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(50000),
        closingBalance: m(45000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(5000))],
      ),
    );
    await h.imports.setDecision(
      batchId,
      0,
      RowDecision(action: RowAction.adoptExisting, matchedEntryId: manual.id),
    );
    if (commit) await h.imports.commit(batchId);
    return batchId;
  }

  Future<void> edit({
    String? accountId,
    EntryDirection? direction,
    int paise = 5000,
  }) => h.personal.editManual(
    id: manual.id,
    accountId: accountId ?? bank.id,
    date: manual.date,
    amount: m(paise),
    direction: direction ?? manual.direction,
    kind: manual.kind,
    narration: manual.narration,
    merchant: manual.merchant,
    note: manual.note,
  );

  Future<LedgerTransaction> entry() async =>
      (await h.personal.transactions()).singleWhere((t) => t.id == manual.id);

  Future<void> refused(Future<void> Function() action) async {
    final before = await dumpAllTables(h.db);
    await expectLater(
      action(),
      throwsA(isA<StateError>().having((e) => e.message, 'message', _message)),
    );
    expect(await dumpAllTables(h.db), before);
  }

  for (final commit in [false, true]) {
    final state = commit ? 'committed' : 'staged';

    test('moving an entry adopted by a $state batch to another account '
        'is refused and changes nothing', () async {
      await adopt(commit: commit);
      await refused(() => edit(accountId: other.id));
    });

    test('flipping the direction of an entry adopted by a $state batch '
        'is refused and changes nothing', () async {
      await adopt(commit: commit);
      await refused(() => edit(direction: EntryDirection.credit));
    });
  }

  test('an amount-only edit of an adopted entry is still allowed', () async {
    await adopt(commit: false);
    await edit(paise: 4000);
    expect((await entry()).amount, m(4000));
  });

  test('after undo releases the claim the entry can move', () async {
    final batchId = await adopt(commit: true);
    await h.imports.undo(batchId);
    await edit(accountId: other.id);
    expect((await entry()).accountId, other.id);
  });

  test('a refused move keeps the database exportable as a backup', () async {
    await adopt(commit: true);
    await refused(() => edit(accountId: other.id));
    final root = await Directory.systemTemp.createTemp('claim-guard-');
    addTearDown(() => root.delete(recursive: true));
    final backups = BackupService(
      database: h.db,
      files: EncryptedFileStore(
        directory: Directory('${root.path}/attachments'),
        keyStore: InMemoryKeyStore(),
      ),
    );
    expect(
      await backups.export(passphrase: 'correct horse battery staple'),
      isNotEmpty,
    );
  });
}
