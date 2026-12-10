import 'package:drift/drift.dart' show Value, Variable;
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/data/import_suggestions.dart';
import 'package:expense_manager/features/imports/domain/duplicate_detection.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/pairing.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/recurring/domain/schedule_effect.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

void main() {
  group('pure suggestion helpers', () {
    test(
      'isUntouchedDefaultDecision only accepts bare create/unclassified',
      () {
        expect(
          isUntouchedDefaultDecision(RowDecision(action: RowAction.create)),
          isTrue,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(
              action: RowAction.create,
              kind: TransactionKind.expense,
            ),
          ),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(action: RowAction.create, categoryId: 'food'),
          ),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(action: RowAction.create, merchant: 'Cafe'),
          ),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(action: RowAction.create, note: 'edited'),
          ),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(
              action: RowAction.create,
              correction: RowCorrection(
                date: d('2026-04-10'),
                amount: m(100),
                direction: EntryDirection.debit,
              ),
            ),
          ),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(
              action: RowAction.create,
              movement: RowMovement(
                kind: TransactionKind.transfer,
                counterAccountId: 'cash',
              ),
            ),
          ),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(RowDecision(action: RowAction.skipUser)),
          isFalse,
        );
        expect(
          isUntouchedDefaultDecision(
            RowDecision(action: RowAction.skipDuplicate, matchedEntryId: 'e-1'),
          ),
          isFalse,
        );
      },
    );

    test(
      'suggestionDateRange prefers statement period, else min/max row dates',
      () {
        final withPeriod = StatementMetadata(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
        );
        expect(
          suggestionDateRange(withPeriod, [
            bankRow(ordinal: 0, date: d('2026-04-15'), debit: m(100)),
          ]),
          (start: d('2026-04-01'), end: d('2026-04-30')),
        );

        const noPeriod = StatementMetadata();
        expect(
          suggestionDateRange(noPeriod, [
            bankRow(ordinal: 0, date: d('2026-04-18'), debit: m(100)),
            bankRow(ordinal: 1, date: null),
            bankRow(ordinal: 2, date: d('2026-04-05'), debit: m(200)),
          ]),
          (start: d('2026-04-05'), end: d('2026-04-18')),
        );

        expect(suggestionDateRange(noPeriod, [bankRow(ordinal: 0)]), isNull);
      },
    );

    test('resolveSuggestionClaims enforces duplicate -> manual -> pair and respects pre-claimed entries', () {
      final result = resolveSuggestionClaims(
        rowMatches: [
          RowMatch(ordinal: 0, duplicateEntryId: 'dup-0', explanation: ''),
          RowMatch(
            ordinal: 1,
            duplicateEntryId: 'pre-claimed',
            manualEntryIds: const ['dup-0', 'man-1', 'pre-claimed'],
            explanation: '',
          ),
          RowMatch(
            ordinal: 2,
            manualEntryIds: const ['dup-0', 'man-1', 'pair-claimed'],
            explanation: '',
          ),
        ],
        pairSuggestions: [
          PairSuggestion(
            ordinal: 0,
            candidates: const [
              PairCandidate(
                entryId: 'pair-ok',
                accountId: 'card',
                kind: TransactionKind.cardPayment,
                score: 5,
              ),
            ],
          ),
          PairSuggestion(
            ordinal: 1,
            candidates: const [
              PairCandidate(
                entryId: 'dup-0',
                accountId: 'card',
                kind: TransactionKind.cardPayment,
                score: 8,
              ),
              PairCandidate(
                entryId: 'man-1',
                accountId: 'card',
                kind: TransactionKind.cardPayment,
                score: 7,
              ),
              PairCandidate(
                entryId: 'pre-claimed',
                accountId: 'card',
                kind: TransactionKind.cardPayment,
                score: 6,
              ),
              PairCandidate(
                entryId: 'pair-claimed',
                accountId: 'card',
                kind: TransactionKind.cardPayment,
                score: 5,
              ),
              PairCandidate(
                entryId: 'pair-ok',
                accountId: 'card',
                kind: TransactionKind.cardPayment,
                score: 4,
              ),
            ],
          ),
        ],
        decisions: {
          0: RowDecision(action: RowAction.create),
          1: RowDecision(action: RowAction.create),
          2: RowDecision(action: RowAction.create),
          3: RowDecision(
            action: RowAction.adoptExisting,
            matchedEntryId: 'pre-claimed',
          ),
          4: RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              kind: TransactionKind.cardPayment,
              counterAccountId: 'card',
              pairEntryId: 'pair-claimed',
            ),
          ),
        },
        warnings: const ['warn-1'],
      );

      expect(result.duplicates, {0: 'dup-0'});
      expect(result.manualMatches, {
        1: ['man-1'],
        2: ['man-1'],
      });
      expect(result.pairs.map((p) => p.ordinal), [1]);
      expect(result.pairs.single.candidates.map((c) => c.entryId), ['pair-ok']);
      expect(result.warnings, ['warn-1']);
    });
  });

  group('suggestForBatch integration', () {
    late ImportRepoHarness h;

    setUp(() async {
      h = await ImportRepoHarness.create();
    });

    tearDown(() async {
      await h.db.close();
    });

    test(
      'existing duplicates do not offer new linking or manual suggestions',
      () async {
        // Moved & rewritten from duplicate_detection_test.dart against suggestForBatch.
        final bank = await h.createBankAccount(openingBalance: m(10000));
        final card = await h.createCardAccount(openingBalance: m(0));

        // Committed bank batch with one debit on Apr 10.
        final bankB1 = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('b1'),
          sourceName: 'b1.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-15'),
            openingBalance: m(10000),
            closingBalance: m(5000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-04-10'),
                narration: 'CARD PAYMENT',
                debit: m(5000),
                reference: 'REF-1',
              ),
            ],
          ),
        );
        await h.imports.commit(bankB1);
        final existingId = (await h.personal.transactions(accountId: bank.id))
            .single
            .id;

        // Manual entry on bank matching date/amount.
        await h.personal.addManual(
          accountId: bank.id,
          date: d('2026-04-10'),
          amount: m(5000),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: 'food',
          narration: 'Manual duplicate',
        );

        // Card payment credit on card within 5 days.
        final cardB1 = await h.imports.stage(
          accountId: card.id,
          fileHash: hashOf('c1'),
          sourceName: 'c1.csv',
          statementType: StatementType.creditCard,
          statement: buildStatement(
            statementType: StatementType.creditCard,
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(5000),
            closingBalance: m(0),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-04-11'),
                narration: 'PAYMENT RECEIVED',
                credit: m(5000),
              ),
            ],
          ),
        );
        await h.imports.commit(cardB1, setOpeningFromStatement: true);

        // Re-stage overlapping bank batch containing the same row.
        final bankB2 = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('b2'),
          sourceName: 'b2.pdf',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(10000),
            closingBalance: m(5000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-04-10'),
                narration: 'CARD PAYMENT',
                debit: m(5000),
                reference: 'REF-1',
              ),
            ],
          ),
        );

        final withoutDefaults = await suggestForBatch(
          h.imports,
          h.db,
          rules: rulesOf(h),
          bankB2,
          applyDefaults: false,
        );
        expect(withoutDefaults.duplicates, {0: existingId});
        expect(withoutDefaults.manualMatches, isEmpty);
        expect(withoutDefaults.pairs, isEmpty);
        expect(
          (await h.imports.draft(bankB2)).decisions[0]!.action,
          RowAction.create,
        );

        final withDefaults = await suggestForBatch(
          h.imports,
          h.db,
          rules: rulesOf(h),
          bankB2,
        );
        expect(withDefaults.duplicates, {0: existingId});
        expect(withDefaults.manualMatches, isEmpty);
        expect(withDefaults.pairs, isEmpty);
        final decision = (await h.imports.draft(bankB2)).decisions[0]!;
        expect(decision.action, RowAction.skipDuplicate);
        expect(decision.matchedEntryId, existingId);
      },
    );

    test('re-staging the same month from a different file format preselects skipDuplicate and ties out with zero created rows', () async {
      final bank = await h.createBankAccount(openingBalance: m(100000));
      final rows = [
        bankRow(
          ordinal: 0,
          date: d('2026-04-05'),
          narration: 'GROCERY',
          debit: m(15000),
          reference: 'R1',
        ),
        bankRow(
          ordinal: 1,
          date: d('2026-04-12'),
          narration: 'SALARY',
          credit: m(50000),
        ),
      ];

      // First import (CSV) covering Apr 1..20.
      final csvBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('apr-csv'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-20'),
          openingBalance: m(100000),
          closingBalance: m(135000),
          rows: rows,
        ),
      );
      await h.imports.commit(csvBatch);

      // Same month re-staged as XLSX for full Apr 1..30 (no new transactions).
      final xlsxBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('apr-xlsx'),
        sourceName: 'apr.xlsx',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(135000),
          rows: rows,
        ),
      );

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        xlsxBatch,
      );
      expect(suggestions.duplicates.keys, [0, 1]);

      final draft = await h.imports.draft(xlsxBatch);
      expect(draft.decisions[0]!.action, RowAction.skipDuplicate);
      expect(draft.decisions[1]!.action, RowAction.skipDuplicate);

      final outcome = await h.imports.evaluate(xlsxBatch);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.ledgerOnlyEntryIds, isEmpty);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');

      await h.imports.commit(xlsxBatch);
      final summary = (await h.imports.batches(bank.id)).first;
      expect(
        summary.counts,
        const ImportRowCounts(create: 0, skipDuplicate: 2),
      );
    });

    test('user-edited row is not overwritten by defaults, while duplicate is still reported and excluded from manual matches', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final b1 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('orig'),
        sourceName: 'orig.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-15'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'COFFEE SHOP',
              debit: m(10000),
              reference: 'REF-COFFEE',
            ),
          ],
        ),
      );
      await h.imports.commit(b1);
      final existingId = (await h.personal.transactions(accountId: bank.id))
          .single
          .id;

      final b2 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('restaged'),
        sourceName: 'restaged.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(30000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'COFFEE SHOP',
              debit: m(10000),
              reference: 'REF-COFFEE',
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-10'),
              narration: 'COFFEE SHOP',
              debit: m(10000),
            ),
          ],
        ),
      );

      // User edits row 0 before suggestions run.
      final userDecision = RowDecision(
        action: RowAction.create,
        note: 'Keep this separate',
      );
      await h.imports.setDecision(b2, 0, userDecision);

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        b2,
      );
      expect(suggestions.duplicates, {0: existingId});
      expect(suggestions.manualMatches, isEmpty);

      final after = await h.imports.draft(b2);
      expect(after.decisions[0], userDecision);
      expect(after.decisions[1]!.action, RowAction.create);
    });

    test('duplicate claimed by row A is not offered as a manual match to row B, and manual entries within 2 days are suggested only', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final b1 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('dup-b1'),
        sourceName: 'b1.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-15'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'SHOP',
              debit: m(10000),
              reference: 'R1',
            ),
          ],
        ),
      );
      await h.imports.commit(b1);
      final importedId = (await h.personal.transactions(accountId: bank.id))
          .single
          .id;

      final manualNear = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-12'),
        amount: m(10000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Manual 2 days later',
      );
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-13'),
        amount: m(10000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Manual 3 days later (outside)',
      );

      final b2 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('dup-b2'),
        sourceName: 'b2.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(30000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'SHOP',
              debit: m(10000),
              reference: 'R1',
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-10'),
              narration: 'OTHER SHOP',
              debit: m(10000),
            ),
          ],
        ),
      );

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        b2,
      );
      expect(suggestions.duplicates, {0: importedId});
      expect(suggestions.manualMatches, {
        1: [manualNear.id],
      });
      expect(suggestions.manualMatches[1], isNot(contains(importedId)));

      final draft = await h.imports.draft(b2);
      expect(draft.decisions[0]!.action, RowAction.skipDuplicate);
      expect(draft.decisions[1]!.action, RowAction.create);
      expect(draft.decisions[1]!.matchedEntryId, isNull);
    });

    test('pre-claimed entry is not offered to another row and applyDefaults does not throw', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final b1 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('pre-b1'),
        sourceName: 'b1.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-15'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'CAFE',
              debit: m(10000),
              reference: 'REF-9',
            ),
          ],
        ),
      );
      await h.imports.commit(b1);
      final entryId = (await h.personal.transactions(accountId: bank.id))
          .single
          .id;

      final b2 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('pre-b2'),
        sourceName: 'b2.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(30000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'UNRELATED',
              debit: m(10000),
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-10'),
              narration: 'CAFE',
              debit: m(10000),
              reference: 'REF-9',
            ),
          ],
        ),
      );

      // User already claimed entryId on row 0 (an imported entry with the same
      // date, amount and direction, so skipDuplicate per D-042).
      await h.imports.setDecision(
        b2,
        0,
        RowDecision(action: RowAction.skipDuplicate, matchedEntryId: entryId),
      );

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        b2,
      );
      expect(suggestions.duplicates, isEmpty);
      expect(suggestions.manualMatches, isEmpty);
      expect(suggestions.pairs, isEmpty);

      final draft = await h.imports.draft(b2);
      expect(draft.decisions[0]!.matchedEntryId, entryId);
      expect(draft.decisions[1]!.action, RowAction.create);
      expect(draft.decisions[1]!.matchedEntryId, isNull);
    });

    test(
      'only overlapping committed batches within +/-3 days are loaded',
      () async {
        final bank = await h.createBankAccount(
          openingBalance: m(50000),
          openingDate: d('2026-01-01'),
        );

        // Far-away batch (Jan 1..31) with a row on Jan 15.
        final farBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('far-jan'),
          sourceName: 'jan.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-01-01'),
            periodEnd: d('2026-01-31'),
            openingBalance: m(50000),
            closingBalance: m(49000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-01-15'),
                narration: 'FAR ROW',
                debit: m(1000),
                reference: 'FAR-REF',
              ),
            ],
          ),
        );
        await h.imports.commit(farBatch);

        // Just-outside batch ending Mar 28 (4 days before Apr 1).
        final outsideBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('mar-outside'),
          sourceName: 'mar-out.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-03-01'),
            periodEnd: d('2026-03-28'),
            openingBalance: m(49000),
            closingBalance: m(47000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-03-25'),
                narration: 'OUTSIDE ROW',
                debit: m(2000),
                reference: 'OUT-REF',
              ),
            ],
          ),
        );
        await h.imports.commit(outsideBatch);

        // Boundary batch ending Mar 29 (exactly 3 days before Apr 1).
        final edgeBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('mar-edge'),
          sourceName: 'mar-edge.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-03-29'),
            periodEnd: d('2026-03-29'),
            openingBalance: m(47000),
            closingBalance: m(44000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-03-29'),
                narration: 'EDGE ROW',
                debit: m(3000),
                reference: 'EDGE-REF',
              ),
            ],
          ),
        );
        await h.imports.commit(edgeBatch);

        final edgeEntryId = (await h.personal.transactions(accountId: bank.id))
            .firstWhere((t) => t.amount == m(3000))
            .id;

        final aprilBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('apr-check'),
          sourceName: 'apr.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(44000),
            closingBalance: m(38000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-01-15'),
                narration: 'FAR ROW',
                debit: m(1000),
                reference: 'FAR-REF',
              ),
              bankRow(
                ordinal: 1,
                date: d('2026-03-25'),
                narration: 'OUTSIDE ROW',
                debit: m(2000),
                reference: 'OUT-REF',
              ),
              bankRow(
                ordinal: 2,
                date: d('2026-03-29'),
                narration: 'EDGE ROW',
                debit: m(3000),
                reference: 'EDGE-REF',
              ),
            ],
          ),
        );

        final suggestions = await suggestForBatch(
          h.imports,
          h.db,
          rules: rulesOf(h),
          aprilBatch,
        );
        expect(suggestions.duplicates, {2: edgeEntryId});
      },
    );

    test(
      'draft without period falls back to min/max row dates +/-3 days',
      () async {
        final bank = await h.createBankAccount(
          openingBalance: m(50000),
          openingDate: d('2026-01-01'),
        );
        final marBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('mar'),
          sourceName: 'mar.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-03-01'),
            periodEnd: d('2026-03-31'),
            openingBalance: m(50000),
            closingBalance: m(45000),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-03-30'),
                narration: 'MARCH END',
                debit: m(5000),
                reference: 'M30',
              ),
            ],
          ),
        );
        await h.imports.commit(marBatch);
        final marEntryId = (await h.personal.transactions(accountId: bank.id))
            .single
            .id;

        final noPeriodBatch = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('no-period'),
          sourceName: 'mini.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: null,
            periodEnd: null,
            openingBalance: null,
            closingBalance: null,
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-03-30'),
                narration: 'MARCH END',
                debit: m(5000),
                reference: 'M30',
              ),
            ],
          ),
        );

        final suggestions = await suggestForBatch(
          h.imports,
          h.db,
          rules: rulesOf(h),
          noPeriodBatch,
        );
        expect(suggestions.duplicates, {0: marEntryId});
      },
    );

    test('file on another account produces ordered warnings for live batches only', () async {
      final bank1 = await h.createBankAccount(name: 'Bank 1');
      final bank2 = await h.createBankAccount(name: 'Bank 2');
      final bank3 = await h.createBankAccount(name: 'Bank 3');
      final bank4 = await h.createBankAccount(name: 'Bank 4');

      final sharedHash = hashOf('shared-file');
      final stmt = buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(1000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-05'), credit: m(1000))],
      );

      // Undone batch on bank4 must NOT warn.
      final undoneBatch = await h.imports.stage(
        accountId: bank4.id,
        fileHash: sharedHash,
        sourceName: 'shared.csv',
        statementType: StatementType.bank,
        statement: stmt,
      );
      await h.imports.commit(undoneBatch);
      await h.imports.undo(undoneBatch);

      // First live batch on bank1 (older).
      final olderBatch = await h.imports.stage(
        accountId: bank1.id,
        fileHash: sharedHash,
        sourceName: 'shared.csv',
        statementType: StatementType.bank,
        statement: stmt,
      );
      await h.imports.commit(olderBatch);

      // Second live batch on bank2 (newer, staged).
      h.clock.advance(const Duration(minutes: 5));
      final newerBatch = await h.imports.stage(
        accountId: bank2.id,
        fileHash: sharedHash,
        sourceName: 'shared.csv',
        statementType: StatementType.bank,
        statement: stmt,
      );

      // Current draft on bank3.
      h.clock.advance(const Duration(minutes: 5));
      final currentBatch = await h.imports.stage(
        accountId: bank3.id,
        fileHash: sharedHash,
        sourceName: 'shared.csv',
        statementType: StatementType.bank,
        statement: stmt,
      );

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        currentBatch,
      );
      expect(suggestions.warnings, [
        'This file was also imported into another account (batch $newerBatch).',
        'This file was also imported into another account (batch $olderBatch).',
      ]);
    });

    test('cross-account pair suggestions read account number_last4 and rank candidates', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final card1 = await h.createCardAccount(name: 'Card 1');
      final card2 = await h.createCardAccount(name: 'Card 2');
      await (h.db.update(h.db.accounts)..where((t) => t.id.equals(card1.id)))
          .write(const AccountsCompanion(numberLast4: Value('4321')));

      final c1Batch = await h.imports.stage(
        accountId: card1.id,
        fileHash: hashOf('card1'),
        sourceName: 'c1.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(10000),
          closingBalance: m(0),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-12'),
              narration: 'THANK YOU',
              credit: m(10000),
            ),
          ],
        ),
      );
      await h.imports.commit(c1Batch, setOpeningFromStatement: true);
      final card1EntryId = (await h.personal.transactions(accountId: card1.id))
          .single
          .id;

      final c2Batch = await h.imports.stage(
        accountId: card2.id,
        fileHash: hashOf('card2'),
        sourceName: 'c2.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(10000),
          closingBalance: m(0),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'ONLINE',
              credit: m(10000),
            ),
          ],
        ),
      );
      await h.imports.commit(c2Batch, setOpeningFromStatement: true);
      final card2EntryId = (await h.personal.transactions(accountId: card2.id))
          .single
          .id;

      final bankBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('bank-pay'),
        sourceName: 'bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(40000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'AUTOPAY CARD 4321',
              debit: m(10000),
            ),
          ],
        ),
      );

      final suggestions = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        bankBatch,
      );
      expect(suggestions.pairs, hasLength(1));
      expect(suggestions.pairs.single.ordinal, 0);
      // card1Entry: +3 (last4 4321) + +2 (AUTOPAY/THANK YOU) + +(5-2)=3 -> 8
      // card2Entry: +0 (no last4) + +2 (AUTOPAY) + +(5-0)=5 -> 7
      expect(suggestions.pairs.single.candidates, [
        PairCandidate(
          entryId: card1EntryId,
          accountId: card1.id,
          kind: TransactionKind.cardPayment,
          score: 8,
        ),
        PairCandidate(
          entryId: card2EntryId,
          accountId: card2.id,
          kind: TransactionKind.cardPayment,
          score: 7,
        ),
      ]);

      // Decision stays untouched until user picks a pair.
      expect((await h.imports.draft(bankBatch)).decisions[0]!.movement, isNull);
    });

    test('corrected row uses effective values for matching without overwriting correction, and empty no-period draft yields no matches', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final card = await h.createCardAccount();

      final cardBatch = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('ov-card'),
        sourceName: 'ov-card.csv',
        statementType: StatementType.creditCard,
        statement: buildStatement(
          statementType: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(10000),
          closingBalance: m(0),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-12'),
              narration: 'PAYMENT',
              credit: m(10000),
            ),
          ],
        ),
      );
      await h.imports.commit(cardBatch, setOpeningFromStatement: true);
      final cardEntryId = (await h.personal.transactions(accountId: card.id))
          .single
          .id;

      final bankBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('ov-bank'),
        sourceName: 'ov-bank.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: null,
          periodEnd: null,
          rows: [
            bankRow(
              ordinal: 0,
              narration: 'CORRUPT CARD PAY',
              issues: [
                const ImportIssue('invalid_date', 'Bad date', rowOrdinal: 0),
              ],
            ),
          ],
        ),
      );

      // Before correction, no valid dates exist so no matches/pairs.
      final beforeOverride = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        bankBatch,
      );
      expect(beforeOverride.duplicates, isEmpty);
      expect(beforeOverride.manualMatches, isEmpty);
      expect(beforeOverride.pairs, isEmpty);

      // After correction, effective row matches the card payment pair.
      await h.imports.setDecision(
        bankBatch,
        0,
        RowDecision(
          action: RowAction.create,
          correction: RowCorrection(
            date: d('2026-04-10'),
            amount: m(10000),
            direction: EntryDirection.debit,
          ),
        ),
      );
      final afterOverride = await suggestForBatch(
        h.imports,
        h.db,
        rules: rulesOf(h),
        bankBatch,
      );
      expect(afterOverride.pairs.single.candidates.single.entryId, cardEntryId);
      expect(
        (await h.imports.draft(bankBatch)).decisions[0]!.correction,
        isNotNull,
      );
    });

    test('suggestForBatch rolls back all default skipDuplicate writes when a later default fails', () async {
      final bank = await h.createBankAccount(openingBalance: m(50000));
      final priorBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('atomic-prior'),
        sourceName: 'prior.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(47000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'COFFEE SHOP',
              debit: m(1000),
              reference: 'DUP-1',
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-12'),
              narration: 'GROCERY MART',
              debit: m(2000),
              reference: 'DUP-2',
            ),
          ],
        ),
      );
      await h.imports.commit(priorBatch);

      // Mutate the second prior entry to source='derived' (keeping its
      // import_batch_id and import_rows.ledger_entry_id link intact):
      // detectRowMatches still treats source != 'manual' as a duplicate
      // candidate, while setDecision (D-042) refuses source != 'import'.
      final txns = await h.personal.transactions(accountId: bank.id);
      final secondEntry = txns.firstWhere((t) => t.amount == m(2000));
      await h.db.customUpdate(
        "UPDATE ledger_entries SET source = 'derived' WHERE id = ?",
        updates: {h.db.ledgerEntries},
        variables: [Variable(secondEntry.id)],
      );

      final nextBatch = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('atomic-next'),
        sourceName: 'next.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-10'),
              narration: 'COFFEE SHOP',
              debit: m(1000),
              reference: 'DUP-1',
            ),
            bankRow(
              ordinal: 1,
              date: d('2026-04-12'),
              narration: 'GROCERY MART',
              debit: m(2000),
              reference: 'DUP-2',
            ),
          ],
        ),
      );

      await expectLater(
        suggestForBatch(h.imports, h.db, rules: rulesOf(h), nextBatch),
        throwsStateError,
      );

      final draft = await h.imports.draft(nextBatch);
      expect(isUntouchedDefaultDecision(draft.decisions[0]!), isTrue);
      expect(isUntouchedDefaultDecision(draft.decisions[1]!), isTrue);
    });
  });

  group('rule defaults (TASK-049)', () {
    test('isUntouchedDefaultDecision refuses rule ids and income sources', () {
      expect(
        isUntouchedDefaultDecision(
          RowDecision(action: RowAction.create, ruleId: 'r-1'),
        ),
        isFalse,
      );
      expect(
        isUntouchedDefaultDecision(
          RowDecision(
            action: RowAction.create,
            kind: TransactionKind.income,
            incomeSourceId: 'src-1',
          ),
        ),
        isFalse,
      );
    });

    test('isRuleDefaultDecision true and false cases', () {
      final ruleDefault = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'food',
        merchant: 'Cafe',
        ruleId: 'r-1',
      );
      expect(isRuleDefaultDecision(ruleDefault), isTrue);
      expect(
        isRuleDefaultDecision(
          RowDecision(action: RowAction.create, ruleId: 'r-1'),
        ),
        isTrue,
      );
      expect(
        isRuleDefaultDecision(
          RowDecision(
            action: RowAction.create,
            kind: TransactionKind.income,
            incomeSourceId: 'src-1',
            ruleId: 'r-1',
          ),
        ),
        isTrue,
      );

      // No rule id: a user decision or the bare default.
      expect(
        isRuleDefaultDecision(RowDecision(action: RowAction.create)),
        isFalse,
      );
      expect(
        isRuleDefaultDecision(
          RowDecision(
            action: RowAction.create,
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
        isFalse,
      );
      // A note or a correction means the user touched it.
      expect(
        isRuleDefaultDecision(
          RowDecision(action: RowAction.create, ruleId: 'r-1', note: 'mine'),
        ),
        isFalse,
      );
      expect(
        isRuleDefaultDecision(
          RowDecision(
            action: RowAction.create,
            ruleId: 'r-1',
            correction: RowCorrection(
              date: d('2026-04-10'),
              amount: m(100),
              direction: EntryDirection.debit,
            ),
          ),
        ),
        isFalse,
      );
      expect(
        isRuleDefaultDecision(RowDecision(action: RowAction.skipUser)),
        isFalse,
      );
      expect(
        isRuleDefaultDecision(
          RowDecision(action: RowAction.skipDuplicate, matchedEntryId: 'e-1'),
        ),
        isFalse,
      );
    });

    test('a duplicate found later replaces a rule default but not a user '
        'decision', () async {
      final h = await ImportRepoHarness.create();
      addTearDown(h.db.close);
      final rules = rulesOf(h);
      final bank = await h.createBankAccount(openingBalance: m(100000));
      final cafeRule = await rules.create(
        name: 'Cafe rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('cafe')],
        actions: RuleActions(kind: TransactionKind.expense, categoryId: 'food'),
      );
      List<ParsedRow> rows() => [
        bankRow(
          ordinal: 0,
          date: d('2026-04-02'),
          narration: 'CAFE MOCHA',
          debit: m(500),
          reference: 'REF-0',
        ),
        bankRow(
          ordinal: 1,
          date: d('2026-04-03'),
          narration: 'CAFE LATTE',
          debit: m(600),
          reference: 'REF-1',
        ),
      ];
      final userDecision = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'groceries',
      );

      // A file with the same rows is already committed.
      final other = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('later-dup-committed'),
        sourceName: 'other.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-05'),
          openingBalance: m(100000),
          closingBalance: m(98900),
          rows: rows(),
        ),
      );
      await h.imports.commit(other);
      final committed = await h.personal.transactions(accountId: bank.id);
      final byAmount = {for (final e in committed) e.amount.paise: e.id};

      final staged = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('later-dup-staged'),
        sourceName: 'staged.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          rows: rows(),
        ),
      );
      // Only one draft per account may be open, so the state of a draft
      // whose rule default was set before the duplicate existed is written
      // directly: row 0 holds the rule default, row 1 the user's choice.
      final ruleDefault = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'food',
        ruleId: cafeRule.id,
      );
      await h.imports.setDecision(staged, 0, ruleDefault);
      await h.imports.setDecision(staged, 1, userDecision);
      expect(isRuleDefaultDecision(ruleDefault), isTrue);

      final s = await suggestForBatch(h.imports, h.db, staged, rules: rules);
      expect(s.duplicates, {0: byAmount[500], 1: byAmount[600]});
      final decisions = (await h.imports.draft(staged)).decisions;
      expect(
        decisions[0],
        RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: byAmount[500],
        ),
      );
      expect(decisions[1], userDecision);
    });

    group('suggestForBatch', () {
      late ImportRepoHarness h;
      late RuleRepository rules;
      late Rule cafeRule, payrollRule, atmRule;
      late String bankId, cashId, batchId, duplicateEntryId;
      final userDecision = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'groceries',
      );

      setUp(() async {
        h = await ImportRepoHarness.create();
        rules = rulesOf(h);
        final bank = await h.createBankAccount(openingBalance: m(100000));
        final cash = await h.createCashAccount();
        bankId = bank.id;
        cashId = cash.id;
        await insertIncomeSource(h.db, 'src-acme');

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
        atmRule = await rules.create(
          name: 'ATM rule',
          source: RuleSource.manual,
          conditions: [NarrationContains('atm wdl')],
          actions: RuleActions(
            movementHint: MovementHint(
              kind: TransactionKind.transfer,
              counterAccountId: cash.id,
            ),
          ),
        );

        // A committed earlier batch holding the row that row 5 duplicates.
        final prior = await h.imports.stage(
          accountId: bankId,
          fileHash: hashOf('rules-prior'),
          sourceName: 'prior.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-10'),
            openingBalance: m(100000),
            closingBalance: m(99300),
            rows: [
              bankRow(
                ordinal: 0,
                date: d('2026-04-10'),
                narration: 'CAFE DUP',
                debit: m(700),
                reference: 'REF-DUP',
              ),
            ],
          ),
        );
        await h.imports.commit(prior);
        duplicateEntryId = (await h.personal.transactions(accountId: bankId))
            .single
            .id;

        batchId = await h.imports.stage(
          accountId: bankId,
          fileHash: hashOf('rules-next'),
          sourceName: 'next.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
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
              bankRow(
                ordinal: 3,
                date: d('2026-04-06'),
                narration: 'ATM WDL MG ROAD',
                debit: m(2000),
              ),
              bankRow(
                ordinal: 4,
                date: d('2026-04-07'),
                narration: 'CAFE ZERO',
                issues: const [
                  ImportIssue(
                    'zero_amount',
                    'Zero-amount information row.',
                    rowOrdinal: 4,
                    blocking: false,
                  ),
                ],
              ),
              bankRow(
                ordinal: 5,
                date: d('2026-04-10'),
                narration: 'CAFE DUP',
                debit: m(700),
                reference: 'REF-DUP',
              ),
            ],
          ),
        );
        await h.imports.setDecision(batchId, 1, userDecision);
      });

      tearDown(() async {
        await h.db.close();
      });

      RowDecision cafeDefault(String ruleId) => RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'food',
        merchant: 'Corner Cafe',
        ruleId: ruleId,
      );

      test('applyDefaults: false writes nothing but returns rule '
          'defaults, hints and names', () async {
        final before = await dumpAllTables(h.db);
        final s = await suggestForBatch(
          h.imports,
          h.db,
          batchId,
          rules: rules,
          applyDefaults: false,
        );
        expect(await dumpAllTables(h.db), before);

        expect(s.ruleDefaults.keys.toSet(), {0, 1, 2, 5});
        expect(s.ruleDefaults[0], cafeDefault(cafeRule.id));
        expect(
          s.ruleDefaults[2],
          RowDecision(
            action: RowAction.create,
            kind: TransactionKind.income,
            categoryId: 'salary',
            incomeSourceId: 'src-acme',
            ruleId: payrollRule.id,
          ),
        );
        expect(s.ruleHints.keys, [3]);
        final hint = s.ruleHints[3]!;
        expect(hint.ruleId, atmRule.id);
        expect(hint.kind, TransactionKind.transfer);
        expect(hint.counterAccountId, cashId);
        expect(s.ruleNames, {
          cafeRule.id: 'Cafe rule',
          payrollRule.id: 'Payroll rule',
          atmRule.id: 'ATM rule',
        });
        expect(() => s.ruleDefaults[9] = userDecision, throwsUnsupportedError);
        expect(() => s.ruleNames['x'] = 'y', throwsUnsupportedError);
      });

      test('applyDefaults gives untouched rows the rule default, keeps the '
          'user decision, the duplicate and the zero row', () async {
        final s = await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        expect(s.duplicates, {5: duplicateEntryId});

        final decisions = (await h.imports.draft(batchId)).decisions;
        expect(decisions[0], cafeDefault(cafeRule.id));
        expect(decisions[1], userDecision);
        expect(decisions[2]!.ruleId, payrollRule.id);
        expect(decisions[2]!.incomeSourceId, 'src-acme');
        // A movement hint is never preselected.
        expect(decisions[3], RowDecision(action: RowAction.create));
        // The zero-amount row has no amount, so no rule runs on it.
        expect(s.ruleDefaults.containsKey(4), isFalse);
        expect(decisions[4], RowDecision(action: RowAction.skipUser));
        expect(
          decisions[5],
          RowDecision(
            action: RowAction.skipDuplicate,
            matchedEntryId: duplicateEntryId,
          ),
        );

        // Running again changes nothing.
        await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        expect((await h.imports.draft(batchId)).decisions, decisions);
      });

      test('re-suggesting after the rule is disabled resets its stale '
          'default to create / unclassified', () async {
        await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        expect(
          (await h.imports.draft(batchId)).decisions[0],
          cafeDefault(cafeRule.id),
        );

        await rules.setEnabled(cafeRule.id, false);
        final s = await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        expect(s.ruleDefaults.containsKey(0), isFalse);
        final decisions = (await h.imports.draft(batchId)).decisions;
        expect(decisions[0], RowDecision(action: RowAction.create));
        expect(decisions[1], userDecision);
        expect(decisions[2]!.ruleId, payrollRule.id);
        expect(decisions[5]!.action, RowAction.skipDuplicate);
      });

      test('re-suggesting after a higher rule appears moves the default '
          'to it', () async {
        await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        final mochaRule = await rules.create(
          name: 'Mocha rule',
          source: RuleSource.manual,
          priority: 10,
          conditions: [NarrationContains('mocha')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'restaurants',
          ),
        );

        final s = await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        final moved = RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          categoryId: 'restaurants',
          ruleId: mochaRule.id,
        );
        expect(s.ruleDefaults[0], moved);
        expect(s.ruleNames[mochaRule.id], 'Mocha rule');
        expect((await h.imports.draft(batchId)).decisions[0], moved);
      });

      test('ruleNames covers a current decision whose rule is no longer '
          'winning, and omits a deleted rule', () async {
        await suggestForBatch(h.imports, h.db, batchId, rules: rules);
        await rules.setEnabled(cafeRule.id, false);
        final s = await suggestForBatch(
          h.imports,
          h.db,
          batchId,
          rules: rules,
          applyDefaults: false,
        );
        // Row 0 still carries the disabled rule's default.
        expect(s.ruleNames[cafeRule.id], 'Cafe rule');

        await rules.delete(cafeRule.id);
        final afterDelete = await suggestForBatch(
          h.imports,
          h.db,
          batchId,
          rules: rules,
          applyDefaults: false,
        );
        expect(afterDelete.ruleNames.containsKey(cafeRule.id), isFalse);
      });
    });
  });

  group('schedule matches in the draft (TASK-053)', () {
    late ImportRepoHarness h;
    late RuleRepository rules;
    late RecurringRepository recurring;
    late String bankId;
    final april = YearMonth(2026, 4);

    setUp(() async {
      h = await ImportRepoHarness.create();
      rules = rulesOf(h);
      recurring = RecurringRepository(h.db, clock: h.clock, ids: h.ids);
      bankId = (await h.createBankAccount(openingBalance: m(1000000))).id;
    });

    tearDown(() async {
      await h.db.close();
    });

    Future<String> stageRows(String seed, List<ParsedRow> rows) =>
        h.imports.stage(
          accountId: bankId,
          fileHash: hashOf(seed),
          sourceName: '$seed.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            rows: rows,
          ),
        );

    Future<RecurringSchedule> sip() => recurring.create(
      name: 'HDFC SIP',
      type: ScheduleType.sip,
      dayOfMonth: 5,
      accountId: bankId,
      startMonth: april,
      amount: m(500000),
    );

    Future<Rule> mutualFundRule() => rules.create(
      name: 'Mutual fund rule',
      source: RuleSource.manual,
      conditions: [NarrationContains('hdfc mf')],
      actions: RuleActions(
        kind: TransactionKind.expense,
        categoryId: 'shopping',
      ),
    );

    Future<ImportSuggestions> suggest(
      String batchId, {
      bool applyDefaults = true,
    }) => suggestForBatch(
      h.imports,
      h.db,
      batchId,
      rules: rules,
      applyDefaults: applyDefaults,
    );

    Future<Map<int, RowDecision>> decisionsOf(String batchId) async =>
        (await h.imports.draft(batchId)).decisions;

    RowDecision sipDefault(String scheduleId) => RowDecision(
      action: RowAction.create,
      kind: TransactionKind.investment,
      scheduleId: scheduleId,
      scheduleMonth: april,
    );

    final untouched = RowDecision(action: RowAction.create);

    test('a ₹5,000 SIP due on the 5th and one ₹5,000 debit on the 4th: the '
        'row gets the schedule default, which beats a matching rule', () async {
      final schedule = await sip();
      await mutualFundRule();
      final batchId = await stageRows('sip-one', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-04'),
          narration: 'SIP HDFC MF',
          debit: m(500000),
        ),
      ]);

      final before = await dumpAllTables(h.db);
      final dry = await suggest(batchId, applyDefaults: false);
      expect(await dumpAllTables(h.db), before);
      expect(dry.ruleDefaults.containsKey(0), isTrue);
      expect(dry.scheduleDefaults, {0: sipDefault(schedule.id)});

      final s = await suggest(batchId);
      expect(s.scheduleDefaults, {0: sipDefault(schedule.id)});
      final option = s.scheduleOptions[0]!.single;
      expect(option.scheduleId, schedule.id);
      expect(option.month, april);
      expect(option.scheduleName, 'HDFC SIP');
      expect(option.effect, isA<ClassifyAs>());
      expect(s.scheduleNames, {schedule.id: 'HDFC SIP'});
      expect((await decisionsOf(batchId))[0], sipDefault(schedule.id));
      expect(() => s.scheduleDefaults[1] = untouched, throwsUnsupportedError);
      expect(() => s.scheduleOptions[0]!.clear(), throwsUnsupportedError);
      expect(() => s.scheduleNames['x'] = 'y', throwsUnsupportedError);

      // Running again changes nothing.
      await suggest(batchId);
      expect((await decisionsOf(batchId))[0], sipDefault(schedule.id));
    });

    test(
      'two fitting rows are both listed and neither gets a default',
      () async {
        final schedule = await sip();
        final batchId = await stageRows('sip-two', [
          bankRow(
            ordinal: 0,
            date: d('2026-04-04'),
            narration: 'SIP HDFC MF A',
            debit: m(500000),
          ),
          bankRow(
            ordinal: 1,
            date: d('2026-04-06'),
            narration: 'SIP HDFC MF B',
            debit: m(500000),
          ),
        ]);

        final s = await suggest(batchId);
        expect(s.scheduleDefaults, isEmpty);
        expect(s.scheduleOptions.keys.toSet(), {0, 1});
        for (final ordinal in [0, 1]) {
          expect(s.scheduleOptions[ordinal]!.single.scheduleId, schedule.id);
        }
        expect(await decisionsOf(batchId), {0: untouched, 1: untouched});
      },
    );

    test('a row that just got a duplicate default is not offered', () async {
      await sip();
      final prior = await h.imports.stage(
        accountId: bankId,
        fileHash: hashOf('sip-prior'),
        sourceName: 'prior.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-04'),
          openingBalance: m(1000000),
          closingBalance: m(500000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-04'),
              narration: 'SIP HDFC MF',
              debit: m(500000),
              reference: 'REF-SIP',
            ),
          ],
        ),
      );
      await h.imports.commit(prior);
      final batchId = await stageRows('sip-dup', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-04'),
          narration: 'SIP HDFC MF',
          debit: m(500000),
          reference: 'REF-SIP',
        ),
      ]);

      final s = await suggest(batchId);
      expect(s.duplicates.keys, [0]);
      expect(s.scheduleOptions, isEmpty);
      expect(s.scheduleDefaults, isEmpty);
      expect((await decisionsOf(batchId))[0]!.action, RowAction.skipDuplicate);
    });

    test('a salary matches by payer: a different amount still gets the '
        'default with income, its category and source', () async {
      await insertIncomeSource(h.db, 'src-acme');
      final salary = await recurring.create(
        name: 'Acme salary',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: bankId,
        categoryId: 'salary',
        incomeSourceId: 'src-acme',
        matchKey: normalizePayee('ACME PAYROLL APR'),
        startMonth: april,
        amount: m(10000000),
      );
      final batchId = await stageRows('salary', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-02'),
          narration: 'ACME PAYROLL APR',
          credit: m(9500000),
        ),
        // The schedule's amount from another payer: not a fit.
        bankRow(
          ordinal: 1,
          date: d('2026-04-02'),
          narration: 'OTHER CO CREDIT',
          credit: m(10000000),
        ),
      ]);

      final s = await suggest(batchId);
      final expected = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.income,
        categoryId: 'salary',
        incomeSourceId: 'src-acme',
        scheduleId: salary.id,
        scheduleMonth: april,
      );
      expect(s.scheduleDefaults, {0: expected});
      expect(s.scheduleOptions.keys, [0]);
      final decisions = await decisionsOf(batchId);
      expect(decisions[0], expected);
      expect(decisions[1], untouched);
    });

    test('an EMI fit is listed but never preselected', () async {
      final loan = await h.personal.createAccount(
        name: 'Home loan',
        type: AccountType.loan,
        openingDate: d('2026-04-01'),
      );
      final emi = await recurring.create(
        name: 'Home loan EMI',
        type: ScheduleType.emi,
        dayOfMonth: 10,
        accountId: bankId,
        counterAccountId: loan.id,
        startMonth: april,
        amount: m(1500000),
      );
      final batchId = await stageRows('emi', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-10'),
          narration: 'EMI HOME LOAN',
          debit: m(1500000),
        ),
      ]);

      final s = await suggest(batchId);
      expect(s.scheduleDefaults, isEmpty);
      final option = s.scheduleOptions[0]!.single;
      expect(option.scheduleId, emi.id);
      expect(option.effect, isA<RecordOnly>());
      expect(s.scheduleNames, {emi.id: 'Home loan EMI'});
      expect((await decisionsOf(batchId))[0], untouched);
    });

    test("a user who changed a schedule default's category keeps it after "
        'a re-suggest', () async {
      final rent = await recurring.create(
        name: 'Flat rent',
        type: ScheduleType.rent,
        dayOfMonth: 3,
        accountId: bankId,
        categoryId: 'rent',
        startMonth: april,
        amount: m(2500000),
      );
      final batchId = await stageRows('rent', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-03'),
          narration: 'RENT TO LANDLORD',
          debit: m(2500000),
        ),
      ]);
      await suggest(batchId);
      expect((await decisionsOf(batchId))[0]!.categoryId, 'rent');

      final users = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'housing',
        scheduleId: rent.id,
        scheduleMonth: april,
      );
      await h.imports.setDecision(batchId, 0, users);
      final s = await suggest(batchId);
      expect(s.scheduleDefaults[0]!.categoryId, 'rent');
      expect((await decisionsOf(batchId))[0], users);
    });

    test('a schedule deleted after staging: its stale default resets on the '
        'next call, to the rule default if any', () async {
      final schedule = await sip();
      final netflix = await recurring.create(
        name: 'Netflix',
        type: ScheduleType.subscription,
        dayOfMonth: 8,
        accountId: bankId,
        categoryId: 'subscriptions',
        startMonth: april,
        amount: m(64900),
      );
      final mfRule = await mutualFundRule();
      final batchId = await stageRows('deleted', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-05'),
          narration: 'SIP HDFC MF',
          debit: m(500000),
        ),
        bankRow(
          ordinal: 1,
          date: d('2026-04-08'),
          narration: 'NETFLIX COM',
          debit: m(64900),
        ),
      ]);
      await suggest(batchId);
      final before = await decisionsOf(batchId);
      expect(before[0], sipDefault(schedule.id));
      expect(before[1]!.scheduleId, netflix.id);
      expect(before[1]!.categoryId, 'subscriptions');

      for (final id in [schedule.id, netflix.id]) {
        await (h.db.delete(
          h.db.scheduleChanges,
        )..where((t) => t.scheduleId.equals(id))).go();
        await (h.db.delete(
          h.db.recurringSchedules,
        )..where((t) => t.id.equals(id))).go();
      }

      final dry = await suggest(batchId, applyDefaults: false);
      expect(dry.scheduleNames, isEmpty);
      expect(await decisionsOf(batchId), before);

      final s = await suggest(batchId);
      expect(s.scheduleOptions, isEmpty);
      final after = await decisionsOf(batchId);
      expect(after[0], s.ruleDefaults[0]);
      expect(after[0]!.ruleId, mfRule.id);
      expect(after[1], untouched);
    });

    test('a month that got an outcome elsewhere loses its stale default on '
        'the next call', () async {
      final schedule = await sip();
      final batchId = await stageRows('skipped', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-04'),
          narration: 'SIP HDFC MF',
          debit: m(500000),
        ),
      ]);
      await suggest(batchId);
      expect((await decisionsOf(batchId))[0], sipDefault(schedule.id));

      await recurring.skip(schedule.id, april);
      final s = await suggest(batchId);
      expect(s.scheduleOptions, isEmpty);
      expect(s.scheduleNames, {schedule.id: 'HDFC SIP'});
      expect((await decisionsOf(batchId))[0], untouched);
    });

    test('skipped and linked rows are not offered; the months run from 7 '
        'days before the first row', () async {
      final cash = await h.createCashAccount();
      // Due on 29 March: the 1 April row lies in March's window.
      final march = await recurring.create(
        name: 'March SIP',
        type: ScheduleType.sip,
        dayOfMonth: 29,
        accountId: bankId,
        startMonth: YearMonth(2026, 3),
        amount: m(300000),
      );
      final batchId = await stageRows('window', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-01'),
          narration: 'SIP MARCH LATE',
          debit: m(300000),
        ),
        bankRow(
          ordinal: 1,
          date: d('2026-04-02'),
          narration: 'SIP SKIPPED',
          debit: m(300000),
        ),
        bankRow(
          ordinal: 2,
          date: d('2026-04-02'),
          narration: 'SIP LINKED',
          debit: m(300000),
        ),
      ]);
      await h.imports.setDecision(
        batchId,
        1,
        RowDecision(action: RowAction.skipUser),
      );
      await h.imports.setDecision(
        batchId,
        2,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            kind: TransactionKind.transfer,
            counterAccountId: cash.id,
          ),
        ),
      );

      final s = await suggest(batchId);
      expect(s.scheduleOptions.keys, [0]);
      final option = s.scheduleOptions[0]!.single;
      expect(option.scheduleId, march.id);
      expect(option.month, YearMonth(2026, 3));
      expect(s.scheduleDefaults[0]!.scheduleMonth, YearMonth(2026, 3));
    });

    test('rows spanning more than 120 months do not throw; the window is '
        'read in chunks and the SIP row still gets its default', () async {
      final schedule = await sip();
      final batchId = await stageRows('long-span', [
        bankRow(
          ordinal: 0,
          date: d('2014-01-15'),
          narration: 'OLD ROW',
          debit: m(100),
        ),
        bankRow(
          ordinal: 1,
          date: d('2026-04-04'),
          narration: 'SIP HDFC MF',
          debit: m(500000),
        ),
      ]);

      final s = await suggest(batchId);
      expect(s.scheduleDefaults, {1: sipDefault(schedule.id)});
      final decisions = await decisionsOf(batchId);
      expect(decisions[0], untouched);
      expect(decisions[1], sipDefault(schedule.id));
    });

    test('a duplicate overrides an untouched schedule default on re-suggest '
        '(CD-1)', () async {
      final schedule = await sip();
      final batchB = await stageRows('overlap-b', [
        bankRow(
          ordinal: 0,
          date: d('2026-04-04'),
          narration: 'SIP HDFC MF',
          debit: m(500000),
        ),
      ]);

      await suggest(batchB);
      expect((await decisionsOf(batchB))[0], sipDefault(schedule.id));

      // Simulate an overlapping committed batch's imported entry now in ledger.
      await h.db.customStatement(
        'INSERT INTO import_batches (id, account_id, file_hash, parser_id, '
        'status, period_start, period_end, reconcile_status, created_at, '
        'committed_at) '
        "VALUES ('batch-overlap-a', ?, ?, 'csv/v1', 'committed', "
        "'2026-04-01', '2026-04-30', 'reconciled', "
        "'2026-04-30T00:00:00.000Z', '2026-04-30T00:00:00.000Z')",
        [bankId, hashOf('overlap-a')],
      );
      await h.db.customStatement(
        'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
        'direction, kind, narration, source, import_batch_id, created_at, '
        'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          'entry-overlap-a',
          bankId,
          '2026-04-04',
          500000,
          'debit',
          'investment',
          'SIP HDFC MF',
          'import',
          'batch-overlap-a',
          '2026-04-30T00:00:00.000Z',
          '2026-04-30T00:00:00.000Z',
        ],
      );
      await h.db.customStatement(
        'INSERT INTO import_rows (id, batch_id, ordinal, evidence_json, '
        'ledger_entry_id) '
        "SELECT 'row-overlap-a', 'batch-overlap-a', 0, evidence_json, "
        "'entry-overlap-a' FROM import_rows WHERE batch_id = ? AND ordinal = 0",
        [batchB],
      );

      final after = await suggest(batchB);
      expect(after.duplicates, {0: 'entry-overlap-a'});
      expect(
        (await decisionsOf(batchB))[0],
        RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: 'entry-overlap-a',
        ),
      );
    });
  });
}

RuleRepository rulesOf(ImportRepoHarness h) =>
    RuleRepository(h.db, clock: h.clock, ids: h.ids);

Future<void> insertIncomeSource(AppDatabase db, String id) => db
    .into(db.incomeSources)
    .insert(IncomeSourcesCompanion.insert(id: id, name: id, type: 'salary'));
