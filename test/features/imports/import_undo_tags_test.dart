import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  Future<void> insertTag(String id, String name) => h.db.customStatement(
    'INSERT INTO tags (id, name) VALUES (?, ?)',
    [id, name],
  );

  Future<void> link(String entryId, String tagId) => h.db.customStatement(
    'INSERT INTO entry_tags (entry_id, tag_id) VALUES (?, ?)',
    [entryId, tagId],
  );

  Future<int> count(String table) async =>
      (await h.db
              .customSelect('SELECT COUNT(*) AS n FROM "$table"')
              .getSingle())
          .read<int>('n');

  Future<List<String>> entryIdsOf(String batchId) async =>
      (await h.db
              .customSelect(
                'SELECT id FROM ledger_entries WHERE import_batch_id = ? '
                'ORDER BY id',
                variables: [Variable(batchId)],
              )
              .get())
          .map((r) => r.read<String>('id'))
          .toList();

  Future<String> batchStatus(String batchId) async =>
      (await h.db
              .customSelect(
                'SELECT status FROM import_batches WHERE id = ?',
                variables: [Variable(batchId)],
              )
              .getSingle())
          .read<String>('status');

  /// A bank account whose balance on 2026-04-01 is 1,000.00 after an
  /// optional manual debit of 25.00 on 2026-03-15.
  Future<Account> bankAccount({bool withManualDebit = false}) =>
      h.createBankAccount(
        openingBalance: m(withManualDebit ? 102500 : 100000),
        openingDate: d('2026-03-01'),
      );

  Future<LedgerTransaction> manualDebit(String accountId) =>
      h.personal.addManual(
        accountId: accountId,
        date: d('2026-03-15'),
        amount: m(2500),
        direction: EntryDirection.debit,
        kind: TransactionKind.unclassified,
        narration: 'Manual debit',
      );

  /// A committed bank batch of plain, unclassified debits.
  Future<String> commitPlainBatch(String accountId, {int rows = 1}) async {
    final batchId = await h.imports.stage(
      accountId: accountId,
      fileHash: hashOf('plain-$rows'),
      sourceName: 'plain.csv',
      statementType: StatementType.bank,
      statement: buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(100000),
        closingBalance: m(100000 - 1000 * rows),
        rows: [
          for (var i = 0; i < rows; i++)
            bankRow(ordinal: i, date: d('2026-04-1$i'), debit: m(1000)),
        ],
      ),
    );
    await h.imports.commit(batchId);
    return batchId;
  }

  test(
    'a tagged imported entry needs confirmation and nothing changes',
    () async {
      final bank = await bankAccount();
      final batchId = await commitPlainBatch(bank.id, rows: 2);
      final entries = await entryIdsOf(batchId);
      await insertTag('tag-goa', 'Goa trip');
      await link(entries.first, 'tag-goa');
      final before = await dumpAllTables(h.db);

      Object? error;
      try {
        await h.imports.undo(batchId);
      } on UndoNeedsConfirmation catch (e) {
        error = e;
      }

      expect(error, isA<UndoNeedsConfirmation>());
      final confirmation = error! as UndoNeedsConfirmation;
      expect(confirmation.tagged, 1);
      expect(confirmation.classified, 0);
      expect(confirmation.attachments, 0);
      expect(confirmation.scheduleMatches, 0);
      expect(confirmation.toString(), contains('tagged: 1'));
      expect(confirmation.toString(), isNot(contains('Goa')));
      expect(await dumpAllTables(h.db), before);
      expect(await batchStatus(batchId), 'committed');
      expect(await entryIdsOf(batchId), entries);
      expect(await count('entry_tags'), 1);
    },
  );

  test('two tags on one entry count as one tagged entry', () async {
    final bank = await bankAccount();
    final batchId = await commitPlainBatch(bank.id);
    final entry = (await entryIdsOf(batchId)).single;
    await insertTag('tag-goa', 'Goa trip');
    await insertTag('tag-tax', 'Tax deductible');
    await link(entry, 'tag-goa');
    await link(entry, 'tag-tax');

    await expectLater(
      h.imports.undo(batchId),
      throwsA(
        isA<UndoNeedsConfirmation>().having((e) => e.tagged, 'tagged', 1),
      ),
    );
    expect(await count('entry_tags'), 2);
  });

  test('a tagged derived leg of the batch counts too', () async {
    final bank = await bankAccount();
    final cash = await h.createCashAccount();
    final batchId = await h.imports.stage(
      accountId: bank.id,
      fileHash: hashOf('transfer'),
      sourceName: 'transfer.csv',
      statementType: StatementType.bank,
      statement: buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(100000),
        closingBalance: m(90000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-20'), debit: m(10000))],
      ),
    );
    await h.imports.setDecision(
      batchId,
      0,
      RowDecision(
        action: RowAction.create,
        movement: RowMovement(
          counterAccountId: cash.id,
          kind: TransactionKind.transfer,
        ),
      ),
    );
    await h.imports.commit(batchId);
    final derived =
        (await h.db
                .customSelect(
                  "SELECT id FROM ledger_entries WHERE source = 'derived' "
                  'AND import_batch_id = ?',
                  variables: [Variable(batchId)],
                )
                .get())
            .single
            .read<String>('id');
    await insertTag('tag-work', 'Work reimbursable');
    await link(derived, 'tag-work');

    await expectLater(
      h.imports.undo(batchId),
      throwsA(
        isA<UndoNeedsConfirmation>().having((e) => e.tagged, 'tagged', 1),
      ),
    );
    expect(await count('entry_tags'), 1);

    await h.imports.undo(batchId, confirmLoss: true);
    expect(await count('entry_tags'), 0);
    expect(await count('tags'), 1);
  });

  test('confirmed undo removes the entries and their links; the tags remain '
      'and a manual entry keeps its tag', () async {
    final bank = await bankAccount(withManualDebit: true);
    final manual = await manualDebit(bank.id);
    final batchId = await commitPlainBatch(bank.id, rows: 2);
    final entries = await entryIdsOf(batchId);
    await insertTag('tag-goa', 'Goa trip');
    await insertTag('tag-old', 'Old project');
    await h.db.customStatement(
      "UPDATE tags SET archived = 1 WHERE id = 'tag-old'",
    );
    await link(entries[0], 'tag-goa');
    await link(entries[1], 'tag-old');
    await link(manual.id, 'tag-goa');

    await h.imports.undo(batchId, confirmLoss: true);

    expect(await batchStatus(batchId), 'undone');
    expect(await entryIdsOf(batchId), isEmpty);
    final links = await h.db.select(h.db.entryTags).get();
    expect(links.map((l) => (l.entryId, l.tagId)), [(manual.id, 'tag-goa')]);
    final tags = await h.db.select(h.db.tags).get();
    expect(tags.map((t) => t.id).toSet(), {'tag-goa', 'tag-old'});
  });

  test('a batch with no tags, classifications or attachments undoes without '
      'confirmation; a tagged manual entry is untouched', () async {
    final bank = await bankAccount(withManualDebit: true);
    final manual = await manualDebit(bank.id);
    await insertTag('tag-goa', 'Goa trip');
    await link(manual.id, 'tag-goa');
    final batchId = await commitPlainBatch(bank.id);

    await h.imports.undo(batchId);

    expect(await batchStatus(batchId), 'undone');
    final links = await h.db.select(h.db.entryTags).get();
    expect(links.map((l) => (l.entryId, l.tagId)), [(manual.id, 'tag-goa')]);
  });
}
