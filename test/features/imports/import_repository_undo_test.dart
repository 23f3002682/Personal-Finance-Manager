import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/data/import_suggestions.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/expected.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/recurring/services/recurring_service.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  group('undo semantics, isolation, and cross-batch unlinking', () {
    test('undo removes only target batch entries/legs/links and keeps overlapping batches intact', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(50000),
        openingDate: d('2026-03-01'),
      );
      final cash = await h.createCashAccount();
      final manual = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-03-15'),
        amount: m(10000),
        direction: EntryDirection.credit,
        kind: TransactionKind.income,
        categoryId: 'salary',
        narration: 'Manual credit',
      );
      expect(manual.id, isNotEmpty);

      final batchA = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('apr-a'),
        sourceName: 'apr_a.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-15'),
          openingBalance: m(60000),
          closingBalance: m(55000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(5000))],
        ),
      );
      await h.imports.commit(batchA);
      final beforeBCommit = await dumpAllTables(h.db);

      final batchB = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('apr-b'),
        sourceName: 'apr_b.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-16'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(55000),
          closingBalance: m(45000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-20'), debit: m(10000))],
        ),
      );
      await h.imports.setDecision(
        batchB,
        0,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: cash.id,
            kind: TransactionKind.transfer,
          ),
        ),
      );
      await h.imports.commit(batchB);

      h.clock.advance(const Duration(minutes: 10));
      await h.imports.undo(batchB, confirmLoss: true);
      final afterUndo = await dumpAllTables(h.db);

      // Ledger, movement links, accounts, and batchA must match pre-batchB state identically.
      expect(afterUndo['ledger_entries'], beforeBCommit['ledger_entries']);
      expect(afterUndo['movement_links'], beforeBCommit['movement_links']);
      expect(afterUndo['accounts'], beforeBCommit['accounts']);

      final undoneBatch = await h.imports.draft(batchB);
      expect(undoneBatch.status, 'undone');
      final batchBLogs = await h.db
          .customSelect(
            "SELECT action FROM change_logs WHERE entity_type = 'import_batch' AND entity_id = ?",
            variables: [Variable(batchB)],
          )
          .get();
      expect(batchBLogs.map((r) => r.read<String>('action')).toList(), [
        'commit',
        'undo',
      ]);
    });

    test('undoing one half of cross-batch card payment reverts partner to unclassified and unlinked', () async {
      final bank = await h.createBankAccount(openingBalance: m(100000));
      final card = await h.createCardAccount();

      final cardBatch = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('card-side'),
        sourceName: 'card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(20000),
          closingBalance: m(0),
          rows: [bankRow(ordinal: 0, date: d('2026-04-20'), credit: m(20000))],
        ),
      );
      await h.imports.commit(cardBatch, setOpeningFromStatement: true);
      final cardEntryId = (await h.personal.transactions(accountId: card.id))
          .single
          .id;

      final bankBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bank-side'),
        sourceName: 'bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(80000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-18'), debit: m(20000))],
        ),
      );
      await h.imports.setDecision(
        bankBatch,
        0,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: card.id,
            kind: TransactionKind.cardPayment,
            pairEntryId: cardEntryId,
          ),
        ),
      );
      await h.imports.commit(bankBatch);

      // Undoing bankBatch unlinks cardEntryId and returns it to unclassified.
      // confirmLoss: true is needed because the bank leg itself became cardPayment on commit.
      await h.imports.undo(bankBatch, confirmLoss: true);

      final cardEntry = (await h.personal.transactions(accountId: card.id))
          .single;
      expect(cardEntry.kind, TransactionKind.unclassified);
      expect(cardEntry.linkGroupId, isNull);
      expect(cardEntry.reviewed, isFalse);
      expect((await h.imports.draft(cardBatch)).status, 'committed');
      expect(await h.db.select(h.db.movementLinks).get(), isEmpty);
    });
  });

  group('undo confirmation and dependency refusals', () {
    test('undo throws UndoNeedsConfirmation without modifying DB, then succeeds with confirmLoss retaining attachments', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('confirm-loss'),
        sourceName: 'loss.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(35000),
          rows: [
            bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(10000)),
            bankRow(ordinal: 1, date: d('2026-04-06'), debit: m(5000)),
          ],
        ),
      );
      await h.imports.commit(batchId);

      final txns = await h.personal.transactions(accountId: bank.id);
      await h.writer.classifyImported(
        txns[0].id,
        kind: TransactionKind.expense,
        categoryId: 'food',
        note: '',
        reviewed: true,
      );
      await h.db
          .into(h.db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-1',
              fileId: 'file-1',
              sha256: hashOf('receipt-bytes'),
              displayName: 'receipt.pdf',
              mediaType: 'application/pdf',
              sizeBytes: 128,
              createdAt: '2026-04-30T12:00:00.000Z',
            ),
          );
      await h.db
          .into(h.db.attachmentLinks)
          .insert(
            AttachmentLinksCompanion.insert(
              id: 'att-link-1',
              attachmentId: 'att-1',
              ledgerEntryId: txns[1].id,
            ),
          );
      final beforeRefusedUndo = await dumpAllTables(h.db);

      try {
        await h.imports.undo(batchId);
        fail('Expected UndoNeedsConfirmation');
      } on UndoNeedsConfirmation catch (e) {
        expect(e.attachments, 1);
        expect(e.classified, 1);
      }
      expect(await dumpAllTables(h.db), beforeRefusedUndo);

      await h.imports.undo(batchId, confirmLoss: true);
      expect(await h.personal.transactions(accountId: bank.id), isEmpty);
      expect(await h.db.select(h.db.attachmentLinks).get(), isEmpty);
      // Orphan attachment metadata row itself is preserved for GC / backup safety.
      expect((await h.db.select(h.db.attachments).get()).single.id, 'att-1');
    });

    test('undo refused when later batch matched_entry_id or manual refund points in', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final batchA = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('dep-a'),
        sourceName: 'a.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(10000))],
        ),
      );
      await h.imports.commit(batchA);
      final entryA = (await h.personal.transactions(accountId: bank.id)).single;

      // Case 1: staged later batch references entryA via matched_entry_id.
      final batchB = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('dep-b'),
        sourceName: 'b.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-05'),
          periodEnd: d('2026-05-05'),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(10000))],
        ),
      );
      await h.imports.setDecision(
        batchB,
        0,
        RowDecision(action: RowAction.skipDuplicate, matchedEntryId: entryA.id),
      );
      final beforeMatchedRefusal = await dumpAllTables(h.db);

      await expectLater(
        h.imports.undo(batchA, confirmLoss: true),
        throwsStateError,
      );
      expect(await dumpAllTables(h.db), beforeMatchedRefusal);
      await h.imports.discard(batchB);

      // Case 2: manual refund references entryA via original_transaction_id.
      await h.writer.classifyImported(
        entryA.id,
        kind: TransactionKind.expense,
        categoryId: 'food',
        note: '',
      );
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-12'),
        amount: m(2000),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        originalTransactionId: entryA.id,
        narration: 'Partial refund',
      );
      final beforeRefundRefusal = await dumpAllTables(h.db);

      await expectLater(
        h.imports.undo(batchA, confirmLoss: true),
        throwsStateError,
      );
      expect(await dumpAllTables(h.db), beforeRefundRefusal);
    });

    test('undo refused before any write while an investment transaction is '
        'linked to an entry; works after unlink (TASK-086)', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final batch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('link-a'),
        sourceName: 'a.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(10000))],
        ),
      );
      await h.imports.commit(batch);
      final entry = (await h.personal.transactions(accountId: bank.id)).single;
      await h.writer.classifyImported(
        entry.id,
        kind: TransactionKind.investment,
        note: '',
      );
      // A synthetic investment transaction linked to the entry directly; the
      // link rule itself is tested with InvestmentRepository.
      for (final sql in [
        'INSERT INTO instrument_categories (id, name, asset_class) '
            "VALUES ('cat-x', 'Synthetic', 'equity')",
        'INSERT INTO instruments (id, category_id, name, valuation_method) '
            "VALUES ('ins-x', 'cat-x', 'Synthetic fund', 'manual')",
        'INSERT INTO holdings (id, instrument_id, account_ref, opened_on) '
            "VALUES ('hold-x', 'ins-x', '', '2026-01-01')",
        'INSERT INTO investment_txns (id, holding_id, date, type, '
            'amount_paise, source, ledger_entry_id, created_at, updated_at) '
            "VALUES ('itx-x', 'hold-x', '2026-04-10', 'buy', ${m(10000).paise}, "
            "'manual', '${entry.id}', '2026-04-11T00:00:00.000Z', "
            "'2026-04-11T00:00:00.000Z')",
      ]) {
        await h.db.customStatement(sql);
      }
      final refused = throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'An investment transaction is linked to an entry of this import. '
              'Unlink it first.',
        ),
      );
      final before = await dumpAllTables(h.db);

      // Refused before the loss-confirmation step, with or without it.
      await expectLater(h.imports.undo(batch, confirmLoss: false), refused);
      await expectLater(h.imports.undo(batch, confirmLoss: true), refused);
      expect(await dumpAllTables(h.db), before);

      await h.db.customStatement(
        'UPDATE investment_txns SET ledger_entry_id = NULL',
      );
      await h.imports.undo(batch, confirmLoss: true);
      expect((await h.imports.draft(batch)).status, 'undone');
      expect(await h.personal.transactions(accountId: bank.id), isEmpty);
      final txns = await h.db.select(h.db.investmentTxns).get();
      expect(txns.single.ledgerEntryId, isNull);
    });
  });

  group('opening balance revert rules on undo', () {
    test('reverts opening only when batch changed it and no entries remain on account', () async {
      final bank = await h.personal.createAccount(
        name: 'Main Bank',
        type: AccountType.bank,
        openingBalance: m(0),
        openingDate: d('2026-05-01'),
        tracking: AccountTracking.statement,
      );
      final firstBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('open-1'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(25000),
          closingBalance: m(30000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), credit: m(5000))],
        ),
      );
      await h.imports.commit(firstBatch, setOpeningFromStatement: true);
      expect((await h.personal.accounts()).single.openingBalance, m(25000));
      expect((await h.personal.accounts()).single.openingDate, d('2026-04-01'));

      // Undo while NO other entries exist -> opening must revert and log audit row.
      await h.imports.undo(firstBatch);
      var account = (await h.personal.accounts()).single;
      expect(account.openingBalance, m(0));
      expect(account.openingDate, d('2026-05-01'));

      final revertLog = await h.db
          .customSelect(
            "SELECT action FROM change_logs WHERE entity_type = 'account' AND entity_id = ?",
            variables: [Variable(bank.id)],
          )
          .get();
      expect(revertLog.map((r) => r.read<String>('action')), [
        'opening_from_import',
        'opening_reverted_from_undo',
      ]);

      // Re-import first batch, add a later manual entry, then undo -> opening stays!
      final reimport = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('open-2'),
        sourceName: 'apr2.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(25000),
          closingBalance: m(30000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), credit: m(5000))],
        ),
      );
      await h.imports.commit(reimport, setOpeningFromStatement: true);
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-05'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Later coffee',
      );
      await h.imports.undo(reimport);

      account = (await h.personal.accounts()).single;
      expect(account.openingBalance, m(25000));
      expect(account.openingDate, d('2026-04-01'));
    });

    test('undoing a backfill restores opening and matches every pre-backfill table', () async {
      final bank = await h.personal.createAccount(
        name: 'Main Bank',
        type: AccountType.bank,
        openingBalance: m(50000),
        openingDate: d('2026-05-01'),
        tracking: AccountTracking.statement,
      );
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-10'),
        amount: m(2000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'May coffee',
      );
      final beforeBackfill = await dumpAllTables(h.db);

      final aprilId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('backfill-apr'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(40000),
          closingBalance: m(50000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-15'), credit: m(10000))],
        ),
      );
      await h.imports.commit(aprilId);

      var account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));

      await h.imports.undo(aprilId);

      account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-05-01'));
      expect(account.openingBalance, m(50000));

      final afterUndo = await dumpAllTables(h.db);
      for (final table in beforeBackfill.keys) {
        if (table == 'import_batches' ||
            table == 'import_rows' ||
            table == 'change_logs') {
          continue;
        }
        expect(afterUndo[table], beforeBackfill[table], reason: 'table $table');
      }
    });

    test('two backfills: out-of-order undo walks back to the original opening; reverse-order undo restores step by step', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(50000),
        openingDate: d('2026-05-01'),
      );
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-10'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'May entry',
      );

      final aprilId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bf-apr-2'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(40000),
          closingBalance: m(50000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-12'), credit: m(10000))],
        ),
      );
      h.clock.advance(const Duration(minutes: 1));
      await h.imports.commit(aprilId);

      final marchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bf-mar-2'),
        sourceName: 'mar.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-03-01'),
          periodEnd: d('2026-03-31'),
          openingBalance: m(35000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-03-20'), credit: m(5000))],
        ),
      );
      h.clock.advance(const Duration(minutes: 1));
      await h.imports.commit(marchId);

      // Case 1: undo April while March is still committed -> opening stays at Mar 1 / 35000.
      await h.imports.undo(aprilId);
      var account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-03-01'));
      expect(account.openingBalance, m(35000));

      // Undo March too: its previousOpening (Apr 1 / 40000) was set by the
      // undone April batch, so the walk goes back to April's previousOpening.
      await h.imports.undo(marchId);
      account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-05-01'));
      expect(account.openingBalance, m(50000));
      expect(await ledgerBalanceAt(h, bank.id, d('2026-05-31')), m(49000));

      // Case 2: fresh two-backfill sequence undone in reverse order (March then April).
      final bank2 = await h.createBankAccount(
        name: 'Bank 2',
        openingBalance: m(50000),
        openingDate: d('2026-05-01'),
      );
      await h.personal.addManual(
        accountId: bank2.id,
        date: d('2026-05-10'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'May entry 2',
      );
      final apr2 = await h.imports.stage(
        accountId: bank2.id,
        fileHash: hashOf('bf2-apr'),
        sourceName: 'apr2.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(40000),
          closingBalance: m(50000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-12'), credit: m(10000))],
        ),
      );
      await h.imports.commit(apr2);
      final mar2 = await h.imports.stage(
        accountId: bank2.id,
        fileHash: hashOf('bf2-mar'),
        sourceName: 'mar2.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-03-01'),
          periodEnd: d('2026-03-31'),
          openingBalance: m(35000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-03-20'), credit: m(5000))],
        ),
      );
      await h.imports.commit(mar2);

      await h.imports.undo(mar2);
      var account2 = (await h.personal.accounts()).firstWhere(
        (a) => a.id == bank2.id,
      );
      expect(account2.openingDate, d('2026-04-01'));
      expect(account2.openingBalance, m(40000));

      await h.imports.undo(apr2);
      account2 = (await h.personal.accounts()).firstWhere(
        (a) => a.id == bank2.id,
      );
      expect(account2.openingDate, d('2026-05-01'));
      expect(account2.openingBalance, m(50000));
    });

    test('backfill undo keeps opening when a remaining entry predates previousOpening', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(50000),
        openingDate: d('2026-05-01'),
      );
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-10'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'May entry',
      );
      final aprilId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bf-manual-apr'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(40000),
          closingBalance: m(50000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-12'), credit: m(10000))],
        ),
      );
      await h.imports.commit(aprilId);
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-15'),
        amount: m(500),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'April manual entry',
      );

      await h.imports.undo(aprilId);
      final account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));
    });

    test('summary JSON without openingChangeKind decodes as first; unknown kind throws FormatException', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(0),
        openingDate: d('2026-05-01'),
      );
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('legacy-sum'),
        sourceName: 'legacy.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(25000),
          closingBalance: m(30000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), credit: m(5000))],
        ),
      );
      await h.imports.commit(batchId, setOpeningFromStatement: true);

      final row = await (h.db.select(
        h.db.importBatches,
      )..where((t) => t.id.equals(batchId))).getSingle();
      final decoded = jsonDecode(row.evidenceJson) as Map<String, Object?>;
      final summary = Map<String, Object?>.from(
        decoded['summary']! as Map<String, Object?>,
      );
      summary.remove('openingChangeKind');
      summary.remove('appliedOpening');
      decoded['summary'] = summary;
      await h.db.customUpdate(
        'UPDATE import_batches SET evidence_json = ? WHERE id = ?',
        updates: {h.db.importBatches},
        variables: [Variable(jsonEncode(decoded)), Variable(batchId)],
      );

      // Treated as `first`: no other entries -> restores opening.
      await h.imports.undo(batchId);
      final account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-05-01'));
      expect(account.openingBalance, m(0));

      // Unknown kind string -> FormatException on decode.
      summary['openingChangeKind'] = 'unknownKind';
      decoded['summary'] = summary;
      await h.db.customUpdate(
        'UPDATE import_batches SET evidence_json = ? WHERE id = ?',
        updates: {h.db.importBatches},
        variables: [Variable(jsonEncode(decoded)), Variable(batchId)],
      );
      await expectLater(h.imports.draft(batchId), throwsFormatException);
    });

    test(
      'first kind with a later batch committed does not revert opening on undo',
      () async {
        final bank = await h.createBankAccount(
          openingBalance: m(0),
          openingDate: d('2026-05-01'),
        );
        final firstId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('first-1'),
          sourceName: 'apr.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(25000),
            closingBalance: m(30000),
            rows: [bankRow(ordinal: 0, date: d('2026-04-10'), credit: m(5000))],
          ),
        );
        await h.imports.commit(firstId, setOpeningFromStatement: true);

        final secondId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('second-1'),
          sourceName: 'may.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-05-01'),
            periodEnd: d('2026-05-31'),
            openingBalance: m(30000),
            closingBalance: m(32000),
            rows: [bankRow(ordinal: 0, date: d('2026-05-10'), credit: m(2000))],
          ),
        );
        await h.imports.commit(secondId);

        await h.imports.undo(firstId);
        final account = (await h.personal.accounts()).single;
        expect(account.openingDate, d('2026-04-01'));
        expect(account.openingBalance, m(25000));
      },
    );
  });

  group('undo walks back through undone opening changes (D-051a)', () {
    Future<Account> bankWithMayEntry() async {
      final bank = await h.createBankAccount(
        openingBalance: m(50000),
        openingDate: d('2026-05-01'),
      );
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-10'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'May entry',
      );
      return bank;
    }

    Future<String> commitStatement(
      String accountId,
      String tag, {
      required String start,
      required String end,
      required int opening,
      required int closing,
      required String rowDate,
      bool setOpeningFromStatement = false,
    }) async {
      final id = await h.imports.stage(
        accountId: accountId,
        fileHash: hashOf('walk-$tag'),
        sourceName: '$tag.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d(start),
          periodEnd: d(end),
          openingBalance: m(opening),
          closingBalance: m(closing),
          rows: [
            bankRow(
              ordinal: 0,
              date: d(rowDate),
              credit: closing >= opening ? m(closing - opening) : null,
              debit: closing < opening ? m(opening - closing) : null,
            ),
          ],
        ),
      );
      // Each commit gets its own instant, as on a real clock.
      h.clock.advance(const Duration(minutes: 1));
      await h.imports.commit(
        id,
        setOpeningFromStatement: setOpeningFromStatement,
      );
      return id;
    }

    Future<Account> accountOf(String id) async =>
        (await h.personal.accounts()).firstWhere((a) => a.id == id);

    test('first then backfill: undo first (no restore), then backfill '
        'restores the opening from before the first commit', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(0),
        openingDate: d('2026-05-01'),
      );
      final may = await commitStatement(
        bank.id,
        'first-may',
        start: '2026-05-01',
        end: '2026-05-31',
        opening: 50000,
        closing: 49000,
        rowDate: '2026-05-10',
        setOpeningFromStatement: true,
      );
      final april = await commitStatement(
        bank.id,
        'bf-april',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      var account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));

      await h.imports.undo(may);
      account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));

      await h.imports.undo(april);
      account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-05-01'));
      expect(account.openingBalance, m(0));
    });

    test('three chained backfills undone Mar, Apr, Feb restore the May '
        'opening', () async {
      final bank = await bankWithMayEntry();
      final apr = await commitStatement(
        bank.id,
        'chain-apr',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final mar = await commitStatement(
        bank.id,
        'chain-mar',
        start: '2026-03-01',
        end: '2026-03-31',
        opening: 35000,
        closing: 40000,
        rowDate: '2026-03-12',
      );
      final feb = await commitStatement(
        bank.id,
        'chain-feb',
        start: '2026-02-01',
        end: '2026-02-28',
        opening: 30000,
        closing: 35000,
        rowDate: '2026-02-12',
      );

      await h.imports.undo(mar);
      var account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-02-01'));
      expect(account.openingBalance, m(30000));

      await h.imports.undo(apr);
      account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-02-01'));
      expect(account.openingBalance, m(30000));

      await h.imports.undo(feb);
      account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-05-01'));
      expect(account.openingBalance, m(50000));
      expect(await ledgerBalanceAt(h, bank.id, d('2026-05-31')), m(49000));
    });

    test('a remaining entry before the walked-back opening date stops the '
        'walk-back at April', () async {
      final bank = await bankWithMayEntry();
      final apr = await commitStatement(
        bank.id,
        'early-apr',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final mar = await commitStatement(
        bank.id,
        'early-mar',
        start: '2026-03-01',
        end: '2026-03-31',
        opening: 35000,
        closing: 40000,
        rowDate: '2026-03-12',
      );
      // Not before March's own previous opening (1 Apr), but before the
      // walked-back one (1 May).
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-15'),
        amount: m(500),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'April manual entry',
      );

      await h.imports.undo(apr);
      await h.imports.undo(mar);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));
    });

    test('a hand-edited opening between commits and undo is kept', () async {
      final bank = await bankWithMayEntry();
      final apr = await commitStatement(
        bank.id,
        'edit-apr',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final mar = await commitStatement(
        bank.id,
        'edit-mar',
        start: '2026-03-01',
        end: '2026-03-31',
        opening: 35000,
        closing: 40000,
        rowDate: '2026-03-12',
      );
      await h.imports.undo(apr);
      final before = await accountOf(bank.id);
      await h.personal.editAccount(
        id: bank.id,
        name: before.name,
        openingDate: d('2026-03-01'),
        openingBalance: m(36000),
        archived: false,
      );

      await h.imports.undo(mar);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-03-01'));
      expect(account.openingBalance, m(36000));
    });

    test('an undecodable summary of an earlier undone batch fails the undo '
        'and changes nothing', () async {
      final bank = await bankWithMayEntry();
      final apr = await commitStatement(
        bank.id,
        'bad-apr',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final mar = await commitStatement(
        bank.id,
        'bad-mar',
        start: '2026-03-01',
        end: '2026-03-31',
        opening: 35000,
        closing: 40000,
        rowDate: '2026-03-12',
      );
      await h.imports.undo(apr);

      final row = await (h.db.select(
        h.db.importBatches,
      )..where((t) => t.id.equals(apr))).getSingle();
      final decoded = jsonDecode(row.evidenceJson) as Map<String, Object?>;
      final summary = Map<String, Object?>.from(
        decoded['summary']! as Map<String, Object?>,
      );
      summary['openingChangeKind'] = 'unknownKind';
      decoded['summary'] = summary;
      await h.db.customUpdate(
        'UPDATE import_batches SET evidence_json = ? WHERE id = ?',
        updates: {h.db.importBatches},
        variables: [Variable(jsonEncode(decoded)), Variable(apr)],
      );

      final before = await dumpAllTables(h.db);
      await expectLater(h.imports.undo(mar), throwsFormatException);
      expect(await dumpAllTables(h.db), before);
      expect((await h.imports.draft(mar)).status, 'committed');
    });
  });
  group('undo releases matched_entry_id', () {
    test('undoing batch B with skipDuplicate allows undoing batch A and preserves decision_json', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final batchA = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('rel-a'),
        sourceName: 'a.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(10000))],
        ),
      );
      await h.imports.commit(batchA);
      final entryA = (await h.personal.transactions(accountId: bank.id)).single;

      final batchB = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('rel-b'),
        sourceName: 'b.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-05'),
          periodEnd: d('2026-05-05'),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(10000))],
        ),
      );
      await h.imports.setDecision(
        batchB,
        0,
        RowDecision(action: RowAction.skipDuplicate, matchedEntryId: entryA.id),
      );
      await h.imports.commit(batchB, acceptIncomplete: true);

      final beforeUndoBRows = await (h.db.select(
        h.db.importRows,
      )..where((t) => t.batchId.equals(batchB))).get();
      final originalDecisionJson = beforeUndoBRows.single.decisionJson;

      await h.imports.undo(batchB);

      final afterUndoBRows = await (h.db.select(
        h.db.importRows,
      )..where((t) => t.batchId.equals(batchB))).get();
      expect(afterUndoBRows.single.matchedEntryId, isNull);
      expect(afterUndoBRows.single.decisionJson, originalDecisionJson);

      await h.imports.undo(batchA);
      expect(await h.personal.transactions(accountId: bank.id), isEmpty);
      expect((await h.imports.draft(batchA)).status, 'undone');
    });
  });

  group('undo confirmation with rule defaults (TASK-049)', () {
    Future<String> commitRuleBatch({required bool classifyOneByHand}) async {
      final rules = RuleRepository(h.db, clock: h.clock, ids: h.ids);
      await rules.create(
        name: 'Cafe rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('cafe')],
        actions: RuleActions(kind: TransactionKind.expense, categoryId: 'food'),
      );
      final bank = await h.createBankAccount(openingBalance: m(10000));
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('rule-undo'),
        sourceName: 'rules.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(10000),
          closingBalance: m(8500),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-02'),
              narration: 'CAFE MOCHA',
              debit: m(500),
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-03'),
              narration: 'CAFE LATTE',
              debit: m(600),
            ),
            bankRow(
              ordinal: 2,
              date: d('2026-04-04'),
              narration: 'BOOK STORE',
              debit: m(400),
            ),
          ],
        ),
      );
      await suggestForBatch(h.imports, h.db, batchId, rules: rules);
      if (classifyOneByHand) {
        await h.imports.setDecision(
          batchId,
          2,
          RowDecision(
            action: RowAction.create,
            kind: TransactionKind.expense,
            categoryId: 'shopping',
          ),
        );
      }
      await h.imports.commit(batchId);
      return batchId;
    }

    test('a batch whose only classified entries are rule defaults undoes '
        'without confirmation', () async {
      final batchId = await commitRuleBatch(classifyOneByHand: false);
      final ruled = await h.db
          .customSelect(
            'SELECT COUNT(*) AS n FROM ledger_entries '
            "WHERE import_batch_id = ? AND kind = 'expense' "
            'AND rule_id IS NOT NULL AND reviewed = 0',
            variables: [Variable(batchId)],
          )
          .getSingle();
      expect(ruled.read<int>('n'), 2);

      await h.imports.undo(batchId);
      expect((await h.imports.draft(batchId)).status, 'undone');
    });

    test('the same batch with one entry classified by hand needs '
        'confirmation for that one entry', () async {
      final batchId = await commitRuleBatch(classifyOneByHand: true);
      try {
        await h.imports.undo(batchId);
        fail('Expected UndoNeedsConfirmation');
      } on UndoNeedsConfirmation catch (e) {
        expect(e.classified, 1);
        expect(e.attachments, 0);
      }
      expect((await h.imports.draft(batchId)).status, 'committed');
      await h.imports.undo(batchId, confirmLoss: true);
      expect((await h.imports.draft(batchId)).status, 'undone');
    });
  });
  group('undo and schedule matches (TASK-052)', () {
    final apr = YearMonth(2026, 4);

    /// Commits one unclassified debit, matches it to a rent schedule, and
    /// returns the batch and schedule ids.
    Future<({String batchId, String scheduleId})> matchedBatch() async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('matched'),
        sourceName: 'matched.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-28'), debit: m(10000))],
        ),
      );
      await h.imports.commit(batchId);
      final entry = (await h.personal.transactions(accountId: bank.id)).single;
      expect(entry.kind, TransactionKind.unclassified);
      expect(entry.reviewed, isFalse);
      final recurring = RecurringRepository(h.db, clock: h.clock, ids: h.ids);
      final schedule = await recurring.create(
        name: 'Rent',
        type: ScheduleType.rent,
        dayOfMonth: 28,
        accountId: bank.id,
        startMonth: apr,
        amount: m(10000),
      );
      await recurring.recordMatch(schedule.id, apr, entry.id);
      return (batchId: batchId, scheduleId: schedule.id);
    }

    test('a batch with one matched entry needs confirmation; with it the '
        'outcome is removed and the month is pending again', () async {
      final (:batchId, :scheduleId) = await matchedBatch();
      final before = await dumpAllTables(h.db);
      try {
        await h.imports.undo(batchId);
        fail('Expected UndoNeedsConfirmation');
      } on UndoNeedsConfirmation catch (e) {
        expect(e.scheduleMatches, 1);
        expect(e.classified, 0);
        expect(e.attachments, 0);
      }
      expect(await dumpAllTables(h.db), before);

      await h.imports.undo(batchId, confirmLoss: true);
      expect((await h.imports.draft(batchId)).status, 'undone');
      expect(await h.db.select(h.db.expectedEntries).get(), isEmpty);
      final view = await RecurringService(
        h.db,
        clock: h.clock,
        ids: h.ids,
      ).expected(from: apr, to: apr);
      final item = view.items.single;
      expect(item.scheduleId, scheduleId);
      expect(item.status, ExpectedStatus.pending);
      expect(item.ledgerEntryId, isNull);
    });

    test('without the outcome cleanup the entry delete fails on the '
        'foreign key', () async {
      final (:batchId, scheduleId: _) = await matchedBatch();
      await expectLater(
        h.writer.deleteImportedByBatch(batchId),
        throwsA(
          isA<SqliteException>().having(
            (e) => e.message,
            'message',
            contains('FOREIGN KEY'),
          ),
        ),
      );
      expect(await h.db.select(h.db.expectedEntries).get(), hasLength(1));
      expect(await h.db.select(h.db.ledgerEntries).get(), hasLength(1));

      // With the matched row removed by hand, the same delete succeeds.
      await h.db.delete(h.db.expectedEntries).go();
      expect(await h.writer.deleteImportedByBatch(batchId), 1);
    });
  });

  group('undo of a batch whose draft matched a schedule (TASK-053)', () {
    test('needs confirmation; with it the month is pending again', () async {
      final apr = YearMonth(2026, 4);
      final bank = await h.createBankAccount(openingBalance: m(1000000));
      final schedule =
          await RecurringRepository(h.db, clock: h.clock, ids: h.ids).create(
            name: 'HDFC SIP',
            type: ScheduleType.sip,
            dayOfMonth: 28,
            accountId: bank.id,
            startMonth: apr,
            amount: m(500000),
          );
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('sip-undo'),
        sourceName: 'sip.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(1000000),
          closingBalance: m(500000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-27'),
              narration: 'SIP HDFC MF',
              debit: m(500000),
            ),
          ],
        ),
      );
      await suggestForBatch(
        h.imports,
        h.db,
        batchId,
        rules: RuleRepository(h.db, clock: h.clock, ids: h.ids),
      );
      await h.imports.commit(batchId);
      final service = RecurringService(h.db, clock: h.clock, ids: h.ids);
      expect(
        (await service.expected(from: apr, to: apr)).items.single.status,
        ExpectedStatus.matched,
      );

      final before = await dumpAllTables(h.db);
      try {
        await h.imports.undo(batchId);
        fail('Expected UndoNeedsConfirmation');
      } on UndoNeedsConfirmation catch (e) {
        expect(e.scheduleMatches, 1);
        expect(e.classified, 1);
      }
      expect(await dumpAllTables(h.db), before);

      await h.imports.undo(batchId, confirmLoss: true);
      expect(await h.db.select(h.db.expectedEntries).get(), isEmpty);
      final item = (await service.expected(from: apr, to: apr)).items.single;
      expect(item.scheduleId, schedule.id);
      expect(item.status, ExpectedStatus.pending);
      expect(item.ledgerEntryId, isNull);
    });
  });
}

/// Ledger balance of [accountId] at the end of [date]: opening plus manual
/// entries and entries of committed batches.
Future<Money> ledgerBalanceAt(
  ImportRepoHarness h,
  String accountId,
  LocalDate date,
) async {
  final account = (await h.personal.accounts()).firstWhere(
    (a) => a.id == accountId,
  );
  final row = await h.db
      .customSelect(
        'SELECT COALESCE(SUM(CASE WHEN e.direction = \'credit\' '
        'THEN e.amount_paise ELSE -e.amount_paise END), 0) AS net '
        'FROM ledger_entries e '
        'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
        'WHERE e.account_id = ? AND e.date <= ? '
        "AND (e.import_batch_id IS NULL OR b.status = 'committed')",
        variables: [Variable(accountId), Variable(date.toIso())],
      )
      .getSingle();
  return account.openingBalance + Money(row.read<int>('net'));
}
