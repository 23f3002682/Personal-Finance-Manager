import 'dart:convert';

import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  group('setDecision validations', () {
    test('rejects foreign, undone, missing, double-claimed, and invalid movement targets', () async {
      final bank = await h.createBankAccount();
      final otherBank = await h.createBankAccount(name: 'Other Bank');
      final archivedCounter = await h.createCashAccount(name: 'Old Cash');
      await h.personal.editAccount(
        id: archivedCounter.id,
        name: archivedCounter.name,
        openingDate: archivedCounter.openingDate,
        openingBalance: archivedCounter.openingBalance,
        archived: true,
      );
      final cash = await h.createCashAccount();

      final otherManual = await h.personal.addManual(
        accountId: otherBank.id,
        date: d('2026-04-05'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Other',
      );
      final bankManual = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-02'),
        amount: m(2000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Bank manual',
      );
      final bankPriorBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('b-prior'),
        sourceName: 'b-prior.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-01'),
          periodEnd: d('2026-05-01'),
          openingBalance: m(0),
          closingBalance: m(-1000),
          rows: [bankRow(ordinal: 0, date: d('2026-05-01'), debit: m(1000))],
        ),
      );
      await h.imports.commit(bankPriorBatch);
      final importedBankEntry = (await h.personal.transactions(
        accountId: bank.id,
      )).firstWhere((e) => e.source == 'import');
      final card = await h.createCardAccount();
      final cardBatch = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('c1'),
        sourceName: 'c1.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(0),
          closingBalance: m(2000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(2000))],
        ),
      );
      await h.imports.commit(cardBatch);
      final importedCardEntry = (await h.personal.transactions(
        accountId: card.id,
      )).single;

      final draftId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('b-val'),
        sourceName: 'b.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-01'),
          periodEnd: d('2026-05-31'),
          rows: [
            bankRow(ordinal: 0, date: d('2026-05-01'), debit: m(1000)),
            bankRow(ordinal: 1, date: d('2026-05-02'), debit: m(2000)),
          ],
        ),
      );

      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.skipDuplicate,
            matchedEntryId: 'no-entry',
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.skipDuplicate,
            matchedEntryId: otherManual.id,
          ),
        ),
        throwsArgumentError,
      );

      // Valid matchedEntryId persisted, and cannot be claimed by row 1 too.
      await h.imports.setDecision(
        draftId,
        0,
        RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: importedBankEntry.id,
        ),
      );
      await expectLater(
        h.imports.setDecision(
          draftId,
          1,
          RowDecision(
            action: RowAction.adoptExisting,
            matchedEntryId: importedBankEntry.id,
          ),
        ),
        throwsStateError,
      );

      // Switching back to create clears matched_entry_id so row 1 can claim it.
      await h.imports.setDecision(
        draftId,
        0,
        RowDecision(action: RowAction.create),
      );
      await h.imports.setDecision(
        draftId,
        1,
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: bankManual.id,
        ),
      );

      // Counter account validations.
      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              counterAccountId: bank.id,
              kind: TransactionKind.transfer,
            ),
          ),
        ),
        throwsArgumentError,
      );
      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              counterAccountId: archivedCounter.id,
              kind: TransactionKind.transfer,
            ),
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              counterAccountId: bank.id == cash.id ? bank.id : cash.id,
              kind: TransactionKind.transfer,
              pairEntryId: bankManual.id, // manual, not import
            ),
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              counterAccountId: cash.id,
              kind: TransactionKind.cardPayment,
              pairEntryId: importedCardEntry.id, // wrong account (card != cash)
            ),
          ),
        ),
        throwsArgumentError,
      );

      // Classify importedCardEntry -> must reject pairing classified entry.
      await h.writer.classifyImported(
        importedCardEntry.id,
        kind: TransactionKind.expense,
        categoryId: 'food',
        note: '',
        reviewed: true,
      );
      await expectLater(
        h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              counterAccountId: card.id,
              kind: TransactionKind.cardPayment,
              pairEntryId: importedCardEntry.id,
            ),
          ),
        ),
        throwsStateError,
      );
    });

    test(
      'setDecision enforces agreement between matched entry and effective row',
      () async {
        final bank = await h.createBankAccount(openingBalance: m(50000));
        final manualMay = await h.personal.addManual(
          accountId: bank.id,
          date: d('2026-05-05'),
          amount: m(1000),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: 'food',
          narration: 'Manual May',
        );
        final priorBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('prior-imp'),
          sourceName: 'prior.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(50000),
            closingBalance: m(48000),
            rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(2000))],
          ),
        );
        await h.imports.commit(priorBatch);
        final importedApr = (await h.personal.transactions(accountId: bank.id))
            .firstWhere((e) => e.source == 'import');

        final draftId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('agree-draft'),
          sourceName: 'may.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-05-01'),
            periodEnd: d('2026-05-31'),
            rows: [
              bankRow(ordinal: 0, date: d('2026-05-05')), // no amount/direction
              bankRow(
                ordinal: 1,
                date: d('2026-05-05'),
                debit: m(999),
              ), // wrong amount
              bankRow(
                ordinal: 2,
                date: d('2026-05-05'),
                credit: m(1000),
              ), // wrong direction
              bankRow(
                ordinal: 3,
                date: d('2026-04-10'),
                debit: m(2000),
              ), // matches importedApr
              bankRow(
                ordinal: 4,
                date: d('2026-04-11'),
                debit: m(2000),
              ), // wrong date vs importedApr
              bankRow(
                ordinal: 5,
                date: null,
                debit: m(2000),
              ), // null date vs importedApr
              bankRow(
                ordinal: 6,
                date: d('2026-05-05'),
                debit: m(1000),
              ), // matches manualMay
            ],
          ),
        );

        Future<void> expectStateMsg(Future<void> future, String message) async {
          try {
            await future;
            fail('Expected StateError($message)');
          } on StateError catch (e) {
            expect(e.message, message);
          }
        }

        // 1. Row has no amount or direction.
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            0,
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: manualMay.id,
            ),
          ),
          'Row has no amount to match.',
        );

        // 2. Entry differs in amount or direction.
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            1,
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: manualMay.id,
            ),
          ),
          'Matched entry differs in amount or direction.',
        );
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            2,
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: manualMay.id,
            ),
          ),
          'Matched entry differs in amount or direction.',
        );

        // 3. skipDuplicate requires source == 'import' and exact date (null counts as different).
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            6,
            RowDecision(
              action: RowAction.skipDuplicate,
              matchedEntryId: manualMay.id,
            ),
          ),
          'A duplicate must be an imported entry.',
        );
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            4,
            RowDecision(
              action: RowAction.skipDuplicate,
              matchedEntryId: importedApr.id,
            ),
          ),
          'Matched entry differs in date.',
        );
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            5,
            RowDecision(
              action: RowAction.skipDuplicate,
              matchedEntryId: importedApr.id,
            ),
          ),
          'Matched entry differs in date.',
        );

        // 4. adoptExisting requires source == 'manual' or 'derived'.
        await expectStateMsg(
          h.imports.setDecision(
            draftId,
            3,
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: importedApr.id,
            ),
          ),
          'Only a manual or derived entry can be adopted.',
        );

        // Correction on row 0 supplying matching date/amount/direction is accepted.
        await h.imports.setDecision(
          draftId,
          0,
          RowDecision(
            action: RowAction.adoptExisting,
            matchedEntryId: manualMay.id,
            correction: RowCorrection(
              date: d('2026-05-05'),
              amount: m(1000),
              direction: EntryDirection.debit,
            ),
          ),
        );
      },
    );

    test('adoptExisting enforces inclusive period bounds and skips date check when batch has no period', () async {
      final bank = await h.createBankAccount(
        openingDate: d('2026-04-01'),
        openingBalance: m(50000),
      );
      final onStart = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-01'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'On start',
      );
      final onEnd = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-31'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'On end',
      );
      final beforeStart = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-30'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Before start',
      );
      final afterEnd = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-06-01'),
        amount: m(1000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'After end',
      );

      final boundedId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bounded-adopt'),
        sourceName: 'may.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-01'),
          periodEnd: d('2026-05-31'),
          rows: [
            bankRow(ordinal: 0, date: d('2026-05-02'), debit: m(1000)),
            bankRow(ordinal: 1, date: d('2026-05-30'), debit: m(1000)),
          ],
        ),
      );

      // Bounds inclusive: period_start and period_end accepted.
      await h.imports.setDecision(
        boundedId,
        0,
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: onStart.id,
        ),
      );
      await h.imports.setDecision(
        boundedId,
        1,
        RowDecision(action: RowAction.adoptExisting, matchedEntryId: onEnd.id),
      );

      // One day outside each bound -> refused.
      for (final outside in [beforeStart, afterEnd]) {
        try {
          await h.imports.setDecision(
            boundedId,
            0,
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: outside.id,
            ),
          );
          fail('Expected StateError for outside period');
        } on StateError catch (e) {
          expect(
            e.message,
            'Matched entry is dated outside the statement period. Correct its date first.',
          );
        }
      }
      await h.imports.discard(boundedId);

      // Batch without a period -> no date check.
      final noPeriodId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('no-period-adopt'),
        sourceName: 'np.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          rows: [bankRow(ordinal: 0, date: d('2026-05-10'), debit: m(1000))],
        ),
      );
      await h.imports.setDecision(
        noPeriodId,
        0,
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: beforeStart.id,
        ),
      );
    });

    test('adoptExisting accepts derived entries and still enforces D-042 rules', () async {
      final bank = await h.createBankAccount(
        openingDate: d('2026-04-01'),
        openingBalance: m(50000),
      );
      final card = await h.createCardAccount(openingDate: d('2026-04-01'));
      final bankBatchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bank-derived-snap'),
        sourceName: 'bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(20000),
          rows: [
            bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(20000)),
            bankRow(ordinal: 1, date: d('2026-04-28'), debit: m(10000)),
          ],
        ),
      );
      await h.imports.setDecision(
        bankBatchId,
        0,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: card.id,
            kind: TransactionKind.cardPayment,
          ),
        ),
      );
      await h.imports.setDecision(
        bankBatchId,
        1,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: card.id,
            kind: TransactionKind.cardPayment,
          ),
        ),
      );
      await h.imports.commit(bankBatchId);
      final derivedEntries = await h.personal.transactions(accountId: card.id);
      final inPeriod = derivedEntries.firstWhere(
        (e) => e.date == d('2026-04-10'),
      );
      final beforePeriod = derivedEntries.firstWhere(
        (e) => e.date == d('2026-04-28'),
      );

      // Card May statement: Apr 28 derived entry is outside May; Apr 10 is wrong
      // date if May period, so test May 1..31 with Apr 28 outside and Apr 10 in
      // an Apr 1..25 statement.
      final cardAprId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('card-apr-adopt'),
        sourceName: 'card-apr.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-25'),
          rows: [
            bankRow(ordinal: 0, date: d('2026-04-12'), credit: m(20000)),
            bankRow(ordinal: 1, date: d('2026-04-12'), credit: m(10000)),
            bankRow(ordinal: 2, date: d('2026-04-12'), credit: m(9999)),
          ],
        ),
      );
      await h.imports.setDecision(
        cardAprId,
        0,
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: inPeriod.id,
        ),
      );
      await expectLater(
        h.imports.setDecision(
          cardAprId,
          1,
          RowDecision(
            action: RowAction.adoptExisting,
            matchedEntryId: beforePeriod.id,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Matched entry is dated outside the statement period. Correct its date first.',
          ),
        ),
      );
      await h.imports.setDecision(
        cardAprId,
        0,
        RowDecision(action: RowAction.create),
      );
      await expectLater(
        h.imports.setDecision(
          cardAprId,
          2,
          RowDecision(
            action: RowAction.adoptExisting,
            matchedEntryId: inPeriod.id,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Matched entry differs in amount or direction.',
          ),
        ),
      );
    });
  });

  group('snapshot, evaluate, and LedgerCalculator parity', () {
    test('snapshot returns null without period dates and ignores staged/undone batches', () async {
      final bank = await h.createBankAccount(openingBalance: m(10000));
      final noPeriodId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('np'),
        sourceName: 'np.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(1000))],
        ),
      );
      expect(await h.imports.snapshot(noPeriodId), isNull);
      await h.imports.discard(noPeriodId);

      // Add a committed batch for May 10..20 and an undone batch, plus manual on May 1.
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-05'),
        amount: m(2000),
        direction: EntryDirection.credit,
        kind: TransactionKind.income,
        categoryId: 'salary',
        narration: 'Bonus',
      );
      final undoneId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('u'),
        sourceName: 'u.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-01'),
          periodEnd: d('2026-05-05'),
          openingBalance: m(12000),
          closingBalance: m(17000),
          rows: [bankRow(ordinal: 0, date: d('2026-05-02'), credit: m(5000))],
        ),
      );
      await h.imports.commit(undoneId);
      await h.imports.undo(undoneId);

      final insideId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('in'),
        sourceName: 'in.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-10'),
          periodEnd: d('2026-05-20'),
          openingBalance: m(12000),
          closingBalance: m(10000),
          rows: [bankRow(ordinal: 0, date: d('2026-05-15'), debit: m(2000))],
        ),
      );
      final snap = (await h.imports.snapshot(insideId))!;
      // Manual (+2000) included, undone (+5000) ignored -> 10000 + 2000 = 12000.
      expect(snap.balanceBeforePeriod, m(12000));
      expect(snap.balanceAtPeriodEnd, m(12000));
      expect(snap.committedBatches, isEmpty);
    });

    test('snapshot committedBatches includes +/-3 day window only', () async {
      final bank = await h.createBankAccount(openingBalance: m(0));
      final aprId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('apr'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-10'),
          openingBalance: m(0),
          closingBalance: m(1000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-05'), credit: m(1000))],
        ),
      );
      await h.imports.commit(aprId);

      // Window ends at 2026-04-10 + 3d = 2026-04-13: batch starting 2026-04-13 matches.
      final adjId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('adj'),
        sourceName: 'adj.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-13'),
          periodEnd: d('2026-04-20'),
          openingBalance: m(1000),
          closingBalance: m(1000),
        ),
      );
      expect(
        (await h.imports.snapshot(adjId))!.committedBatches.single.batchId,
        aprId,
      );
      await h.imports.discard(adjId);

      // Starting 2026-04-14 is strictly > +3 days from 2026-04-10 -> empty.
      final farId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('far'),
        sourceName: 'far.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-14'),
          periodEnd: d('2026-04-20'),
          openingBalance: m(1000),
          closingBalance: m(1000),
        ),
      );
      expect((await h.imports.snapshot(farId))!.committedBatches, isEmpty);
    });

    test('snapshot matches LedgerCalculator across 6 months of enriched synthetic history + credit card signs', () async {
      await h.db.close();
      h = await ImportRepoHarness.create(seedCategories: false);
      await seedSyntheticHistory(h.db, months: 6);

      // Test a staged October 2021 batch on syn-bank and syn-card against LedgerCalculator.
      final accounts = await h.personal.accounts();
      final txns = <LedgerTransaction>[];
      var offset = 0;
      while (true) {
        final page = await h.personal.transactions(limit: 500, offset: offset);
        txns.addAll(page);
        if (page.length < 500) break;
        offset += page.length;
      }
      final calcBefore = LedgerCalculator().accountBalances(
        accounts: accounts,
        transactions: txns,
        to: d('2021-09-30'),
      );
      final calcEnd = LedgerCalculator().accountBalances(
        accounts: accounts,
        transactions: txns,
        to: d('2021-08-31'),
      );

      final bankDraftId = await h.imports.stage(
        accountId: 'syn-bank',
        fileHash: hashOf('syn-oct'),
        sourceName: 'oct_bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2021-09-01'),
          periodEnd: d('2021-09-30'),
        ),
      );
      final bankSnap = (await h.imports.snapshot(bankDraftId))!;
      final synBankEnd = calcBefore['syn-bank']!;
      final synBankStartBefore = calcEnd['syn-bank']!;
      expect(bankSnap.balanceBeforePeriod, synBankStartBefore.closingBalance);
      expect(bankSnap.balanceAtPeriodEnd, synBankEnd.closingBalance);

      final cardDraftId = await h.imports.stage(
        accountId: 'syn-card',
        fileHash: hashOf('syn-card-oct'),
        sourceName: 'oct_card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          periodStart: d('2021-09-01'),
          periodEnd: d('2021-09-30'),
        ),
      );
      final cardSnap = (await h.imports.snapshot(cardDraftId))!;
      final synCardEnd = calcBefore['syn-card']!;
      final synCardStartBefore = calcEnd['syn-card']!;
      expect(cardSnap.balanceBeforePeriod, synCardStartBefore.closingBalance);
      expect(cardSnap.balanceAtPeriodEnd, synCardEnd.closingBalance);

      // Verify statement opening/closing sign negation for creditCard on evaluate & commit.
      final freshCard = await h.createCardAccount(name: 'Fresh Card');
      final cardFirstId = await h.imports.stage(
        accountId: freshCard.id,
        fileHash: hashOf('card-first'),
        sourceName: 'card_first.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          // Statement shows previous due â‚¹1,000 and closing due â‚¹3,500 (â‚¹2,500 spend).
          openingBalance: m(100000),
          closingBalance: m(350000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-12'), debit: m(250000))],
        ),
      );
      final outcome = await h.imports.evaluate(
        cardFirstId,
        setOpeningFromStatement: true,
      );
      expect(outcome.canCommit, isTrue);
      await h.imports.commit(cardFirstId, setOpeningFromStatement: true);

      final updatedCard = (await h.personal.accounts()).firstWhere(
        (a) => a.id == freshCard.id,
      );
      expect(updatedCard.openingBalance, m(-100000));
    });
  });

  group('batch evidence ai object (TASK-035)', () {
    AiEvidence evidence() => AiEvidence(
      route: 'layout',
      promptVersion: AiPrompt.statementLayoutV1.version,
      model: 'gemini-test',
      payloadSha256: '0123456789abcdef' * 4,
    );

    Future<String> rawEvidence(String batchId) async =>
        (await h.db.select(h.db.importBatches).get())
            .firstWhere((b) => b.id == batchId)
            .evidenceJson;

    test('round-trips when given and is absent when null', () async {
      final bank = await h.createBankAccount();
      final withAi = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('ai-on'),
        sourceName: 'ai.pdf',
        statementType: StatementType.bank,
        statement: buildStatement(
          rows: [bankRow(ordinal: 0, date: d('2026-05-01'), debit: m(100))],
        ),
        ai: evidence(),
      );
      final draft = await h.imports.draft(withAi);
      expect(draft.ai!.toJson(), evidence().toJson());
      final raw = jsonDecode(await rawEvidence(withAi)) as Map<String, Object?>;
      expect(raw['ai'], evidence().toJson());
      await h.imports.discard(withAi);

      final withoutAi = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('ai-off'),
        sourceName: 'manual.pdf',
        statementType: StatementType.bank,
        statement: buildStatement(
          rows: [bankRow(ordinal: 0, date: d('2026-05-01'), debit: m(100))],
        ),
      );
      expect((await h.imports.draft(withoutAi)).ai, isNull);
      final rawOff =
          jsonDecode(await rawEvidence(withoutAi)) as Map<String, Object?>;
      expect(rawOff.containsKey('ai'), isFalse);
    });

    test('rejects an ai object with a missing or extra field or a non-hex '
        'hash', () async {
      final bank = await h.createBankAccount();
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('ai-bad'),
        sourceName: 'ai.pdf',
        statementType: StatementType.bank,
        statement: buildStatement(),
        ai: evidence(),
      );
      final base =
          jsonDecode(await rawEvidence(batchId)) as Map<String, Object?>;
      final good = evidence().toJson();
      for (final bad in <Object?>[
        {...good}..remove('model'),
        {...good, 'answer': 'secret'},
        {...good, 'payloadSha256': 'z' * 64},
        {...good, 'payloadSha256': ('0123456789ABCDEF' * 4)},
        'layout',
      ]) {
        await h.db.customStatement(
          'UPDATE import_batches SET evidence_json = ? WHERE id = ?',
          [
            jsonEncode({...base, 'ai': bad}),
            batchId,
          ],
        );
        await expectLater(h.imports.draft(batchId), throwsFormatException);
      }
    });
  });
}
