import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/core/database/app_database.dart'
    show IncomeSourcesCompanion;
import 'package:expense_manager/core/dates/local_date.dart';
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

import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  group('commit happy and edge paths', () {
    test('commits clean bank month, preserves evidence over overrides, and records audit log', () async {
      final bank = await h.createBankAccount(openingBalance: m(100000));
      final stmt = buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(100000),
        closingBalance: m(85000),
        rows: [
          bankRow(
            ordinal: 0,
            date: d('2026-04-10'),
            narration: 'RAW BANK NARRATION',
            debit: m(15000),
          ),
        ],
      );
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('clean-apr'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: stmt,
      );
      await h.imports.setDecision(
        batchId,
        0,
        RowDecision(
          action: RowAction.create,
          correction: RowCorrection(
            date: d('2026-04-11'),
            amount: m(15000),
            direction: EntryDirection.debit,
          ),
          kind: TransactionKind.expense,
          categoryId: 'food',
          merchant: 'Corner Cafe',
          note: 'Team lunch',
        ),
      );

      await h.imports.commit(batchId);

      final draftAfter = await h.imports.draft(batchId);
      expect(draftAfter.status, 'committed');
      expect(draftAfter.reconcileStatus, 'reconciled');
      // Verbatim parsed evidence stays unmodified despite correction.
      expect(draftAfter.rows.single.date, d('2026-04-10'));
      expect(draftAfter.rows.single.narration, 'RAW BANK NARRATION');

      final txns = await h.personal.transactions(accountId: bank.id);
      expect(txns.single.date, d('2026-04-11'));
      expect(txns.single.amount, m(15000));
      expect(txns.single.kind, TransactionKind.expense);
      expect(txns.single.categoryId, 'food');
      expect(txns.single.merchant, 'Corner Cafe');
      expect(txns.single.source, 'import');
      expect(txns.single.reviewed, isTrue);

      final rowLinks = await h.db
          .customSelect(
            'SELECT ledger_entry_id FROM import_rows WHERE batch_id = ?',
            variables: [Variable(batchId)],
          )
          .getSingle();
      expect(rowLinks.read<String>('ledger_entry_id'), txns.single.id);

      final logs = await h.db
          .customSelect(
            "SELECT action FROM change_logs WHERE entity_type = 'import_batch' AND entity_id = ?",
            variables: [Variable(batchId)],
          )
          .get();
      expect(logs.single.read<String>('action'), 'commit');
    });

    test('skips duplicate, derives ATM cash leg, and pairs cross-batch card payment 3 days apart', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(100000),
        openingDate: d('2026-04-01'),
      );
      final cash = await h.createCashAccount();
      final card = await h.createCardAccount();

      final priorBatchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('prior-bank-dup'),
        sourceName: 'prior.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-02'),
          openingBalance: m(100000),
          closingBalance: m(95000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-02'), debit: m(5000))],
        ),
      );
      await h.imports.commit(priorBatchId);
      final existingImported = (await h.personal.transactions(
        accountId: bank.id,
      )).single;

      // Card batch committed first with credit on 2026-04-21.
      final cardBatchId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('card-apr'),
        sourceName: 'card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(25000),
          closingBalance: m(0),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-21'),
              narration: 'PAYMENT THANK YOU',
              credit: m(25000),
            ),
          ],
        ),
      );
      await h.imports.commit(cardBatchId, setOpeningFromStatement: true);
      final cardCredit = (await h.personal.transactions(accountId: card.id))
          .single;

      // Bank batch on 2026-04: skipDuplicate + derived ATM cash + pair card payment 3 days apart (Apr 18 -> Apr 21).
      final bankBatchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bank-apr-move'),
        sourceName: 'bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(60000),
          rows: [
            bankRow(ordinal: 0, date: d('2026-04-02'), debit: m(5000)),
            bankRow(
              ordinal: 1,
              date: d('2026-04-12'),
              narration: 'ATM WDL',
              debit: m(10000),
            ),
            bankRow(
              ordinal: 2,
              date: d('2026-04-18'),
              narration: 'CARD BILL',
              debit: m(25000),
            ),
          ],
        ),
      );
      await h.imports.setDecision(
        bankBatchId,
        0,
        RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: existingImported.id,
        ),
      );
      await h.imports.setDecision(
        bankBatchId,
        1,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: cash.id,
            kind: TransactionKind.transfer,
          ),
        ),
      );
      await h.imports.setDecision(
        bankBatchId,
        2,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: card.id,
            kind: TransactionKind.cardPayment,
            pairEntryId: cardCredit.id,
          ),
        ),
      );

      await h.imports.commit(bankBatchId);

      // Skipped row left no ledger entry; derived leg landed in cash; paired card payment linked.
      final cashTxns = await h.personal.transactions(accountId: cash.id);
      expect(cashTxns.single.amount, m(10000));
      expect(cashTxns.single.direction, EntryDirection.credit);
      expect(cashTxns.single.source, 'derived');
      expect(cashTxns.single.importBatchId, bankBatchId);

      final updatedCardCredit = (await h.personal.transactions(
        accountId: card.id,
      )).single;
      expect(updatedCardCredit.kind, TransactionKind.cardPayment);
      expect(updatedCardCredit.linkGroupId, isNotNull);

      final summary = (await h.imports.batches(bank.id))
          .firstWhere((b) => b.id == bankBatchId);
      expect(
        summary.counts,
        const ImportRowCounts(create: 2, skipDuplicate: 1),
      );
    });

    test('first import & backfill update opening_date before entries and acceptIncomplete persists differences', () async {
      // Account initialized with opening_date AFTER periodStart (e.g. opened today).
      final bank = await h.createBankAccount(
        openingBalance: m(0),
        openingDate: d('2026-05-20'),
      );
      final marchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('backfill-march'),
        sourceName: 'march.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-03-01'),
          periodEnd: d('2026-03-31'),
          openingBalance: m(40000),
          closingBalance: m(45000),
          rows: [bankRow(ordinal: 0, date: d('2026-03-10'), credit: m(5000))],
        ),
      );
      await h.imports.commit(marchId, setOpeningFromStatement: true);

      final updatedBank = (await h.personal.accounts()).firstWhere(
        (a) => a.id == bank.id,
      );
      expect(updatedBank.openingDate, d('2026-03-01'));
      expect(updatedBank.openingBalance, m(40000));

      // Next month with a Gate 2 continuity/closing gap requires acceptIncomplete.
      final aprilId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('incomplete-april'),
        sourceName: 'april.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(
            50000,
          ), // Ledger B(Mar 31) is 45000 -> -5000 continuity gap
          closingBalance: m(52000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), credit: m(2000))],
        ),
      );

      await expectLater(h.imports.commit(aprilId), throwsStateError);
      await h.imports.commit(aprilId, acceptIncomplete: true);

      final batchRow = await (h.db.select(
        h.db.importBatches,
      )..where((t) => t.id.equals(aprilId))).getSingle();
      expect(batchRow.reconcileStatus, 'acceptedIncomplete');
      expect(batchRow.evidenceJson, contains('"continuityDifference":5000'));
      expect(batchRow.evidenceJson, contains('"closingDifference":5000'));
    });

    test('commit re-evaluates against live DB changes since staging and leaks no private data', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('stale'),
        sourceName: 'stale.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-12'),
              narration: 'SECRET_NARRATION 123456789012',
              debit: m(10000),
            ),
          ],
        ),
      );

      // Add a manual entry inside period AFTER staging so gate continuity fails.
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-15'),
        amount: m(2500),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Mid-month',
      );
      final beforeFail = await dumpAllTables(h.db);

      try {
        await h.imports.commit(batchId);
        fail('Expected stale gate StateError');
      } on StateError catch (e) {
        expect(e.message, startsWith('Import cannot be committed: '));
        expectNoSensitiveLeak(e);
      }

      expect(await dumpAllTables(h.db), beforeFail);
    });

    test('commit rejects adoptExisting when manual entry amount is edited after setDecision', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final manual = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-10'),
        amount: m(5000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Groceries',
      );
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('edited-manual'),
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

      // Edit the manual entry's amount after staging decision.
      await h.personal.editManual(
        id: manual.id,
        accountId: bank.id,
        date: manual.date,
        amount: m(4000),
        direction: manual.direction,
        kind: manual.kind,
        categoryId: manual.categoryId,
        narration: manual.narration,
        merchant: manual.merchant,
        note: manual.note,
      );
      final beforeFail = await dumpAllTables(h.db);

      try {
        await h.imports.commit(batchId, acceptIncomplete: true);
        fail('Expected StateError on commit');
      } on StateError catch (e) {
        expect(e.message, 'Matched entry differs in amount or direction.');
      }

      expect(await dumpAllTables(h.db), beforeFail);
    });

    test('commit refuses contradictory_metadata even when acceptIncomplete is true', () async {
      final bank = await h.createBankAccount(openingBalance: m(100000));
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('contra-meta'),
        sourceName: 'contra.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(90000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(10000))],
          issues: const [
            ImportIssue(
              'contradictory_metadata',
              'Printed closingBalance values disagree.',
            ),
          ],
        ),
      );
      final beforeFail = await dumpAllTables(h.db);

      await expectLater(
        h.imports.commit(batchId, acceptIncomplete: true),
        throwsStateError,
      );
      expect(await dumpAllTables(h.db), beforeFail);
    });
  });

  group('fault-injection atomicity and post-commit balance rollback', () {
    for (final step in const [
      'gate',
      'opening',
      'entries',
      'movements',
      'batch',
    ]) {
      test(
        'rolling back at "$step" leaves every table byte-identical',
        () async {
          final bank = await h.createBankAccount(
            openingBalance: m(0),
            openingDate: d('2026-05-15'),
          );
          final cash = await h.createCashAccount();
          final batchId = await h.imports.stage(
            accountId: bank.id,
            fileHash: hashOf('fault-$step'),
            sourceName: 'fault.csv',
            statementType: StatementType.bank,
            statement: buildStatement(
              periodStart: d('2026-04-01'),
              periodEnd: d('2026-04-30'),
              openingBalance: m(20000),
              closingBalance: m(12000),
              rows: [
                bankRow(
                  ordinal: 0,
                  date: d('2026-04-12'),
                  narration: 'ATM SECRET_NARRATION',
                  debit: m(8000),
                ),
              ],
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
          final before = await dumpAllTables(h.db);

          try {
            await h.imports.commit(
              batchId,
              setOpeningFromStatement: true,
              faultHook: (s) async {
                if (s == step) throw StateError('injected-$step');
              },
            );
            fail('Expected fault at $step');
          } on StateError catch (e) {
            expect(e.message, 'injected-$step');
          }

          expect(await dumpAllTables(h.db), before);
        },
      );
    }

    test(
      'post-commit balance check mismatch rolls back entire transaction',
      () async {
        final bank = await h.createBankAccount(openingBalance: m(10000));
        final batchId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('tamper'),
          sourceName: 'tamper.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(10000),
            closingBalance: m(5000),
            rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(5000))],
          ),
        );
        final before = await dumpAllTables(h.db);

        try {
          await h.imports.commit(
            batchId,
            faultHook: (step) async {
              if (step == 'batch') {
                await h.db.customUpdate(
                  'UPDATE ledger_entries SET amount_paise = amount_paise + 1 '
                  'WHERE import_batch_id = ?',
                  updates: {h.db.ledgerEntries},
                  variables: [Variable(batchId)],
                );
              }
            },
          );
          fail('Expected post-commit balance failure');
        } on StateError catch (e) {
          expect(e.message, 'Post-commit balance check failed.');
        }

        expect(await dumpAllTables(h.db), before);
      },
    );
  });

  group('account tracking switch and derived leg adoption', () {
    test('commit switches manual account to statement, logs audit, keeps on undo, and skips if already statement', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      expect(bank.tracking, AccountTracking.manual);

      final batch1 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('track-1'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(45000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(5000))],
        ),
      );
      await h.imports.commit(batch1);

      expect(
        (await h.personal.account(bank.id)).tracking,
        AccountTracking.statement,
      );
      final logsAfter1 = await h.db
          .customSelect(
            "SELECT action, previous_json FROM change_logs WHERE entity_type = 'account' AND entity_id = ? ORDER BY rowid ASC",
            variables: [Variable(bank.id)],
          )
          .get();
      expect(logsAfter1.map((r) => r.read<String>('action')), [
        'tracking_from_import',
      ]);
      final prev = jsonDecode(
        logsAfter1.single.read<String>('previous_json'),
      ) as Map<String, dynamic>;
      expect(prev['tracking'], 'manual');

      // Second commit on already-statement account emits no tracking_from_import row.
      final batch2 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('track-2'),
        sourceName: 'may.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-01'),
          periodEnd: d('2026-05-31'),
          openingBalance: m(45000),
          closingBalance: m(40000),
          rows: [bankRow(ordinal: 0, date: d('2026-05-05'), debit: m(5000))],
        ),
      );
      await h.imports.commit(batch2);

      final logsAfter2 = await h.db
          .customSelect(
            "SELECT action FROM change_logs WHERE entity_type = 'account' AND entity_id = ?",
            variables: [Variable(bank.id)],
          )
          .get();
      expect(logsAfter2.length, 1);

      // Undoing keeps tracking as statement.
      await h.imports.undo(batch2);
      await h.imports.undo(batch1);
      expect(
        (await h.personal.account(bank.id)).tracking,
        AccountTracking.statement,
      );
    });

    test('commit with opening change logs tracking_from_import before opening_from_import', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(0),
        openingDate: d('2026-05-15'),
      );
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('track-open'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(25000),
          closingBalance: m(20000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(5000))],
        ),
      );

      await h.imports.commit(batchId, setOpeningFromStatement: true);

      expect(
        (await h.personal.account(bank.id)).tracking,
        AccountTracking.statement,
      );
      final logs = await h.db
          .customSelect(
            "SELECT action, previous_json FROM change_logs WHERE entity_type = 'account' AND entity_id = ? ORDER BY rowid ASC",
            variables: [Variable(bank.id)],
          )
          .get();
      expect(logs.map((r) => r.read<String>('action')), [
        'tracking_from_import',
        'opening_from_import',
      ]);
      final firstPrev = jsonDecode(
        logs[0].read<String>('previous_json'),
      ) as Map<String, dynamic>;
      final secondPrev = jsonDecode(
        logs[1].read<String>('previous_json'),
      ) as Map<String, dynamic>;
      expect(firstPrev['tracking'], 'manual');
      expect(secondPrev['tracking'], 'statement');
    });

    test(
      'fault at opening rolls back tracking change on manual account',
      () async {
        final bank = await h.createBankAccount(openingBalance: m(10000));
        final batchId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('track-fault'),
          sourceName: 'apr.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(10000),
            closingBalance: m(5000),
            rows: [bankRow(ordinal: 0, date: d('2026-04-10'), debit: m(5000))],
          ),
        );
        final before = await dumpAllTables(h.db);

        await expectLater(
          h.imports.commit(
            batchId,
            faultHook: (s) async {
              if (s == 'opening') throw StateError('injected-opening');
            },
          ),
          throwsStateError,
        );

        expect(
          (await h.personal.account(bank.id)).tracking,
          AccountTracking.manual,
        );
        expect(await dumpAllTables(h.db), before);
      },
    );

    test('card statement suggests and adopts derived leg so payment is counted once and stays linked', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(100000),
        openingDate: d('2026-04-01'),
      );
      final card = await h.createCardAccount(
        openingBalance: m(-25000),
        openingDate: d('2026-04-01'),
      );

      final bankBatchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bank-pay-card'),
        sourceName: 'bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(75000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-18'),
              narration: 'CARD BILL',
              debit: m(25000),
            ),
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
      await h.imports.commit(bankBatchId);

      final bankDebit = (await h.personal.transactions(accountId: bank.id))
          .single;
      final derivedCredit = (await h.personal.transactions(accountId: card.id))
          .single;
      expect(derivedCredit.source, 'derived');
      expect(derivedCredit.linkGroupId, bankDebit.linkGroupId);

      // Now import the card statement containing that payment on Apr 20.
      final cardBatchId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('card-stmt-adopt'),
        sourceName: 'card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(25000),
          closingBalance: m(0),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-20'),
              narration: 'PAYMENT RECEIVED',
              credit: m(25000),
            ),
          ],
        ),
      );

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        cardBatchId,
      );
      expect(suggestions.duplicates, isEmpty);
      expect(suggestions.manualMatches[0], [derivedCredit.id]);

      // Without adopting, gate reports tieout_mismatch equal to payment amount.
      final unadopted = await h.imports.evaluate(cardBatchId);
      expect(unadopted.issues.any((i) => i.code == 'tieout_mismatch'), isTrue);
      expect(unadopted.closingDifference?.abs(), m(25000));

      // Adopting the derived entry ties out and commits cleanly.
      await h.imports.setDecision(
        cardBatchId,
        0,
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: derivedCredit.id,
        ),
      );
      final adopted = await h.imports.evaluate(cardBatchId);
      expect(adopted.canCommit, isTrue);
      await h.imports.commit(cardBatchId);

      final cardTxns = await h.personal.transactions(accountId: card.id);
      expect(cardTxns.length, 1);
      expect(cardTxns.single.id, derivedCredit.id);
      expect(cardTxns.single.linkGroupId, bankDebit.linkGroupId);
      expect(
        (await h.personal.account(card.id)).tracking,
        AccountTracking.statement,
      );
    });

    test('commit preserves cardDue in batch evidence', () async {
      final card = await h.createCardAccount(openingBalance: m(0));
      final batchId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('card-due-commit'),
        sourceName: 'card.pdf',
        statementType: StatementType.creditCard,
        statement: ParsedStatement(
          parserId: 'pdf-layout/v1',
          metadata: StatementMetadata(
            type: StatementType.creditCard,
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(0),
            closingBalance: m(15000),
          ),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-12'),
              narration: 'ONLINE SHOP',
              debit: m(15000),
            ),
          ],
          cardDue: CardDueInfo(
            totalDue: m(15000),
            minimumDue: m(1500),
            dueDate: d('2026-05-20'),
          ),
        ),
      );

      await h.imports.commit(batchId);
      final committedDraft = await h.imports.draft(batchId);
      expect(committedDraft.status, 'committed');
      expect(committedDraft.cardDue?.totalDue, m(15000));
      expect(committedDraft.cardDue?.minimumDue, m(1500));
      expect(committedDraft.cardDue?.dueDate, d('2026-05-20'));
    });
  });

  group('opening date with rows dated before the period (D-051b)', () {
    Future<Map<String, Object?>> summaryOf(String batchId) async {
      final row = await (h.db.select(
        h.db.importBatches,
      )..where((t) => t.id.equals(batchId))).getSingle();
      final decoded = jsonDecode(row.evidenceJson) as Map<String, Object?>;
      return decoded['summary']! as Map<String, Object?>;
    }

    test('first card statement with a late-posted row commits with the '
        'opening at that row; undo restores the old opening', () async {
      final card = await h.createCardAccount(
        openingBalance: m(0),
        openingDate: d('2026-04-01'),
      );
      final batchId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('late-card'),
        sourceName: 'card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-16'),
          periodEnd: d('2026-05-15'),
          openingBalance: m(10000),
          closingBalance: m(13000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-14'),
              narration: 'LATE POSTED',
              debit: m(1000),
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-20'),
              narration: 'SHOP',
              debit: m(2000),
            ),
          ],
        ),
      );
      await h.imports.commit(batchId, setOpeningFromStatement: true);

      final account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-04-14'));
      expect(account.openingBalance, m(-10000));
      expect((await h.imports.draft(batchId)).reconcileStatus, 'reconciled');
      expect((await summaryOf(batchId))['appliedOpening'], {
        'date': '2026-04-14',
        'paise': -10000,
      });
      expect(await h.personal.transactions(accountId: card.id), hasLength(2));

      await h.imports.undo(batchId);
      final restored = (await h.personal.accounts()).single;
      expect(restored.openingDate, d('2026-04-01'));
      expect(restored.openingBalance, m(0));
    });

    test('backfill with a row dated before its period commits with the '
        'opening at that row; undo restores the old opening', () async {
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
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('late-backfill'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(40000),
          closingBalance: m(50000),
          rows: [
            bankRow(ordinal: 0, date: d('2026-03-31'), credit: m(2000)),
            bankRow(ordinal: 1, date: d('2026-04-12'), credit: m(8000)),
          ],
        ),
      );

      await h.imports.commit(batchId);

      var account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-03-31'));
      expect(account.openingBalance, m(40000));
      expect((await summaryOf(batchId))['openingChangeKind'], 'backfill');

      await h.imports.undo(batchId);
      account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-05-01'));
      expect(account.openingBalance, m(50000));
    });

    test('no row before the period keeps the opening at periodStart', () async {
      final card = await h.createCardAccount(
        openingBalance: m(0),
        openingDate: d('2026-04-01'),
      );
      final batchId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('on-time-card'),
        sourceName: 'card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-16'),
          periodEnd: d('2026-05-15'),
          openingBalance: m(10000),
          closingBalance: m(12000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-16'), debit: m(2000))],
        ),
      );

      await h.imports.commit(batchId, setOpeningFromStatement: true);

      final account = (await h.personal.accounts()).single;
      expect(account.openingDate, d('2026-04-16'));
      expect(account.openingBalance, m(-10000));
    });
  });
  group('rule defaults at commit (TASK-049)', () {
    late RuleRepository rules;
    late Rule cafeRule, payrollRule;
    late String batchId;

    setUp(() async {
      rules = rulesOf(h);
      final bank = await h.createBankAccount(openingBalance: m(100000));
      await h.db
          .into(h.db.incomeSources)
          .insert(
            IncomeSourcesCompanion.insert(
              id: 'src-acme',
              name: 'Acme',
              type: 'salary',
            ),
          );
      cafeRule = await rules.create(
        name: 'Cafe rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('cafe')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'food',
          merchant: 'Corner Cafe',
        ),
      );
      payrollRule = await rules.create(
        name: 'Payroll rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('acme payroll')],
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: 'salary',
          incomeSourceId: 'src-acme',
        ),
      );
      // 100000 - 500 - 600 + 100000 = 198900 paise.
      batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('rules-commit'),
        sourceName: 'rules.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(198900),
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
              date: d('2026-04-05'),
              narration: 'ACME PAYROLL APR',
              credit: m(100000),
            ),
          ],
        ),
      );
      // Row 1 is classified by hand before the rules run.
      await h.imports.setDecision(
        batchId,
        1,
        RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          categoryId: 'groceries',
        ),
      );
      await suggestForBatch(h.imports, h.db, batchId, rules: rules);
    });

    Future<Map<int, Map<String, Object?>>> entriesByOrdinal() async {
      final rows = await h.db
          .customSelect(
            'SELECT r.ordinal, e.kind, e.category_id, e.merchant, e.rule_id, '
            'e.income_source_id, e.reviewed FROM import_rows r '
            'JOIN ledger_entries e ON e.id = r.ledger_entry_id '
            'WHERE r.batch_id = ?',
            variables: [Variable(batchId)],
          )
          .get();
      return {for (final r in rows) r.read<int>('ordinal'): r.data};
    }

    test('a rule default commits with rule_id and reviewed false; a user '
        'classification with rule_id null and reviewed true; an income rule '
        'sets income_source_id', () async {
      await h.imports.commit(batchId);
      final entries = await entriesByOrdinal();

      expect(entries[0]!['kind'], 'expense');
      expect(entries[0]!['category_id'], 'food');
      expect(entries[0]!['merchant'], 'Corner Cafe');
      expect(entries[0]!['rule_id'], cafeRule.id);
      expect(entries[0]!['reviewed'], 0);

      expect(entries[1]!['category_id'], 'groceries');
      expect(entries[1]!['rule_id'], isNull);
      expect(entries[1]!['reviewed'], 1);

      expect(entries[2]!['kind'], 'income');
      expect(entries[2]!['category_id'], 'salary');
      expect(entries[2]!['rule_id'], payrollRule.id);
      expect(entries[2]!['income_source_id'], 'src-acme');
      expect(entries[2]!['reviewed'], 0);
    });

    test('a rule deleted between stage and commit keeps the classification '
        'and drops only the provenance', () async {
      await rules.delete(cafeRule.id);
      await h.imports.commit(batchId);
      final entries = await entriesByOrdinal();

      expect(entries[0]!['kind'], 'expense');
      expect(entries[0]!['category_id'], 'food');
      expect(entries[0]!['rule_id'], isNull);
      expect(entries[0]!['reviewed'], 0);
      expect(entries[2]!['rule_id'], payrollRule.id);
    });

    test('a fault after entries leaves every table unchanged', () async {
      final before = await dumpAllTables(h.db);
      await expectLater(
        h.imports.commit(
          batchId,
          faultHook: (s) async {
            if (s == 'entries') throw StateError('injected-entries');
          },
        ),
        throwsStateError,
      );
      expect(await dumpAllTables(h.db), before);
    });
  });

  group('schedule matches at commit (TASK-053)', () {
    final april = YearMonth(2026, 4);
    late RecurringRepository recurring;
    late String bankId;
    late String batchId;
    late RecurringSchedule sip;

    setUp(() async {
      recurring = RecurringRepository(h.db, clock: h.clock, ids: h.ids);
      bankId = (await h.createBankAccount(openingBalance: m(1000000))).id;
      sip = await recurring.create(
        name: 'HDFC SIP',
        type: ScheduleType.sip,
        dayOfMonth: 28,
        accountId: bankId,
        startMonth: april,
        amount: m(500000),
      );
      batchId = await h.imports.stage(
        accountId: bankId,
        fileHash: hashOf('sip-commit'),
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
      await suggestForBatch(h.imports, h.db, batchId, rules: rulesOf(h));
      expect((await h.imports.draft(batchId)).decisions[0]!.scheduleId, sip.id);
    });

    Future<LedgerTransaction> committedEntry() async =>
        (await h.personal.transactions(accountId: bankId)).single;

    Future<ExpectedItem> aprilItem() async => (await RecurringService(
      h.db,
      clock: h.clock,
      ids: h.ids,
    ).expected(from: april, to: april)).items.single;

    test('the SIP row commits with a matched outcome; expected shows the '
        'month matched', () async {
      await h.imports.commit(batchId);
      final entry = await committedEntry();
      expect(entry.kind, TransactionKind.investment);
      expect(entry.reviewed, isTrue);

      final outcome = (await h.db.select(h.db.expectedEntries).get()).single;
      expect(outcome.scheduleId, sip.id);
      expect(outcome.month, '2026-04');
      expect(outcome.status, 'matched');
      expect(outcome.ledgerEntryId, entry.id);

      final item = await aprilItem();
      expect(item.status, ExpectedStatus.matched);
      expect(item.ledgerEntryId, entry.id);
    });

    test("the entry keeps the decision's classification, not the "
        "schedule's", () async {
      await h.imports.setDecision(
        batchId,
        0,
        RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          categoryId: 'shopping',
          scheduleId: sip.id,
          scheduleMonth: april,
        ),
      );
      await h.imports.commit(batchId);
      final entry = await committedEntry();
      expect(entry.kind, TransactionKind.expense);
      expect(entry.categoryId, 'shopping');
      expect((await aprilItem()).ledgerEntryId, entry.id);
    });

    test('a month that got an outcome meanwhile fails the commit with a '
        'StateError and writes nothing', () async {
      await recurring.skip(sip.id, april);
      final before = await dumpAllTables(h.db);
      await expectLater(
        h.imports.commit(batchId),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('already has an outcome'),
          ),
        ),
      );
      expect(await dumpAllTables(h.db), before);
      expect((await h.imports.draft(batchId)).status, 'staged');
    });

    test(
      'a fault after the outcome insert leaves no entry and no outcome',
      () async {
        final before = await dumpAllTables(h.db);
        await expectLater(
          h.imports.commit(
            batchId,
            faultHook: (s) async {
              if (s == 'entries') {
                // The outcome row exists inside the transaction at this point.
                expect(
                  await h.db.select(h.db.expectedEntries).get(),
                  hasLength(1),
                );
                throw StateError('injected-entries');
              }
            },
          ),
          throwsStateError,
        );
        expect(await dumpAllTables(h.db), before);
        expect(await h.db.select(h.db.expectedEntries).get(), isEmpty);
        expect(await h.db.select(h.db.ledgerEntries).get(), isEmpty);
      },
    );

    group('setDecision refuses a schedule the row does not fit', () {
      Future<void> expectRefused(String scheduleId, YearMonth month) async {
        final before = await dumpAllTables(h.db);
        await expectLater(
          h.imports.setDecision(
            batchId,
            0,
            RowDecision(
              action: RowAction.create,
              kind: TransactionKind.investment,
              scheduleId: scheduleId,
              scheduleMonth: month,
            ),
          ),
          throwsA(
            isA<ArgumentError>()
                .having(
                  (e) => e.message,
                  'message',
                  'This row does not fit that schedule.',
                )
                .having(
                  (e) => e.toString(),
                  'text',
                  isNot(contains('SIP HDFC')),
                ),
          ),
        );
        expect(await dumpAllTables(h.db), before);
      }

      test('a schedule on another account', () async {
        final other = await h.createBankAccount(name: 'Other Bank');
        final elsewhere = await recurring.create(
          name: 'Other SIP',
          type: ScheduleType.sip,
          dayOfMonth: 28,
          accountId: other.id,
          startMonth: april,
          amount: m(500000),
        );
        await expectRefused(elsewhere.id, april);
      });

      test('a schedule of the other direction', () async {
        await h.db
            .into(h.db.incomeSources)
            .insert(
              IncomeSourcesCompanion.insert(
                id: 'src-acme',
                name: 'Acme',
                type: 'salary',
              ),
            );
        final salary = await recurring.create(
          name: 'Acme salary',
          type: ScheduleType.salary,
          dayOfMonth: 28,
          accountId: bankId,
          matchKey: 'acme payroll',
          startMonth: april,
          amount: m(500000),
        );
        await expectRefused(salary.id, april);
      });

      test(
        'a month the schedule does not cover, or no such schedule',
        () async {
          await expectRefused(sip.id, YearMonth(2026, 3));
          final ended = await recurring.create(
            name: 'Ended SIP',
            type: ScheduleType.sip,
            dayOfMonth: 28,
            accountId: bankId,
            startMonth: YearMonth(2026, 1),
            endMonth: YearMonth(2026, 3),
            amount: m(500000),
          );
          await expectRefused(ended.id, april);
          await expectRefused('no-such-schedule', april);
        },
      );

      test('a fitting schedule-month is accepted', () async {
        final decision = RowDecision(
          action: RowAction.create,
          kind: TransactionKind.investment,
          scheduleId: sip.id,
          scheduleMonth: april,
        );
        await h.imports.setDecision(batchId, 0, decision);
        expect((await h.imports.draft(batchId)).decisions[0], decision);
      });
    });
  });
}

RuleRepository rulesOf(ImportRepoHarness h) =>
    RuleRepository(h.db, clock: h.clock, ids: h.ids);
