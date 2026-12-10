import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/import_gate.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

const _maximum = 9223372036854775807;
const _minimum = -9223372036854775808;

void main() {
  group('input preconditions (ArgumentError)', () {
    test('missing row decision throws ArgumentError', () {
      // Row 0 = -10,000 paise (₹100.00 debit), opening = 100,000 -> closing = 90,000.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      expect(
        () => evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: const {},
            ledger: _bankSnapshot(
              balanceBeforePeriod: 100000,
              balanceAtPeriodEnd: 100000,
            ),
          ),
        ),
        throwsArgumentError,
      );
    });

    test('duplicate matchedEntryId across two rows throws ArgumentError', () {
      // Two rows of -10,000 paise each claiming the same existing entry 'e-1'.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 80000,
        rows: [
          _row(ordinal: 0, amount: 10000),
          _row(ordinal: 1, amount: 10000),
        ],
      );
      expect(
        () => evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: {
              0: RowDecision(
                action: RowAction.skipDuplicate,
                matchedEntryId: 'e-1',
              ),
              1: RowDecision(
                action: RowAction.adoptExisting,
                matchedEntryId: 'e-1',
              ),
            },
            ledger: _bankSnapshot(
              balanceBeforePeriod: 100000,
              balanceAtPeriodEnd: 90000,
            ),
          ),
        ),
        throwsArgumentError,
      );
    });

    test(
      'setOpeningFromStatement when ledger hasEntries throws ArgumentError',
      () {
        // Even if Gate 1 is mismatch (closing 89,999 != 90,000), precondition fails.
        final evidence = _bankStatement(
          opening: 100000,
          closing: 89999,
          rows: [_row(ordinal: 0, amount: 10000)],
        );
        expect(
          () => evaluateImportGate(
            GateInput(
              evidence: evidence,
              decisions: {0: RowDecision(action: RowAction.create)},
              ledger: _bankSnapshot(
                hasEntries: true,
                balanceBeforePeriod: 100000,
                balanceAtPeriodEnd: 100000,
              ),
              setOpeningFromStatement: true,
            ),
          ),
          throwsArgumentError,
        );
      },
    );
  });

  group('bank statements and outcome matrix', () {
    test('clean month ties out to reconciled', () {
      // Opening = 100,000 paise (₹1,000.00)
      // Row 0 = -25,000 paise (₹250.00 debit), Row 1 = +50,000 paise (₹500.00 credit)
      // Closing = 100,000 - 25,000 + 50,000 = 125,000 paise (₹1,250.00)
      // Ledger before = 100,000; ledger at end before commit = 100,000
      // Projected = 100,000 + (-25,000 + 50,000) = 125,000 -> diff 0
      final evidence = _bankStatement(
        opening: 100000,
        closing: 125000,
        rows: [
          _row(ordinal: 0, amount: 25000, balance: 75000),
          _row(
            ordinal: 1,
            amount: 50000,
            direction: EntryDirection.credit,
            balance: 125000,
          ),
        ],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(action: RowAction.create),
            1: RowDecision(action: RowAction.create),
          },
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.reconciled);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.ledgerOnlyEntryIds, isEmpty);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
      expect(outcome.openingChange, isFalse);
      expect(outcome.openingChangeKind, isNull);
      expect(outcome.issues, isEmpty);
    });

    test('continuity gap of ₹100 blocks unless acceptIncomplete is true', () {
      // Statement opening = 110,000 paise (₹1,100.00); ledger before = 100,000 paise (₹1,000.00)
      // continuityDifference = 110,000 - 100,000 = +10,000 paise (+₹100.00)
      // Row 0 = -10,000 paise -> statement closing = 100,000 paise
      // Ledger at end = 100,000 -> projected = 100,000 - 10,000 = 90,000 -> closing diff = +10,000 paise
      final evidence = _bankStatement(
        opening: 110000,
        closing: 100000,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      final ledger = _bankSnapshot(
        balanceBeforePeriod: 100000,
        balanceAtPeriodEnd: 100000,
      );
      final decisions = {0: RowDecision(action: RowAction.create)};

      final blocked = evaluateImportGate(
        GateInput(evidence: evidence, decisions: decisions, ledger: ledger),
      );
      expect(blocked.gate1.status, ReconciliationStatus.reconciled);
      expect(blocked.continuityDifference, const Money(10000));
      expect(blocked.closingDifference, const Money(10000));
      expect(blocked.canCommit, isFalse);
      expect(blocked.label, isNull);
      final gapIssue = blocked.issues.singleWhere(
        (i) => i.code == 'continuity_gap',
      );
      expect(gapIssue.blocking, isTrue);
      expect(gapIssue.message, contains('₹100.00'));

      final accepted = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: decisions,
          ledger: ledger,
          acceptIncomplete: true,
        ),
      );
      expect(accepted.canCommit, isTrue);
      expect(accepted.label, 'acceptedIncomplete');
    });

    test('closing off by ₹0.01 (1 paisa) produces tieout_mismatch', () {
      // Opening = 100,000 paise; Row 0 = -10,000 paise; statement closing = 90,000 paise.
      // Ledger before = 100,000; ledger end = 100,001 (1 paisa extra already in period).
      // Projected = 100,001 - 10,000 = 90,001 -> closingDifference = 90,000 - 90,001 = -1 paisa (-₹0.01).
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100001,
          ),
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.reconciled);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, const Money(-1));
      expect(outcome.canCommit, isFalse);
      expect(outcome.label, isNull);
      final mismatch = outcome.issues.singleWhere(
        (i) => i.code == 'tieout_mismatch',
      );
      expect(mismatch.blocking, isTrue);
      expect(mismatch.message, contains('-₹0.01'));
    });

    test(
      'skipDuplicate keeps tie-out exact while create catches double counting',
      () {
        // Opening = 100,000 paise; Row 0 = -10,000 paise (already imported), Row 1 = -20,000 paise (new).
        // Closing = 100,000 - 10,000 - 20,000 = 70,000 paise.
        // Ledger before = 100,000; ledger at end includes Row 0 (-10,000) -> 90,000 paise.
        final evidence = _bankStatement(
          opening: 100000,
          closing: 70000,
          rows: [
            _row(ordinal: 0, amount: 10000),
            _row(ordinal: 1, amount: 20000),
          ],
        );
        final ledger = _bankSnapshot(
          balanceBeforePeriod: 100000,
          balanceAtPeriodEnd: 90000,
          entriesInPeriod: [(id: 'e-dup', date: LocalDate(2026, 9, 10))],
        );

        // Marking Row 0 skipDuplicate -> projected = 90,000 - 20,000 = 70,000 (diff 0).
        final good = evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: {
              0: RowDecision(
                action: RowAction.skipDuplicate,
                matchedEntryId: 'e-dup',
              ),
              1: RowDecision(action: RowAction.create),
            },
            ledger: ledger,
          ),
        );
        expect(good.closingDifference, Money.zero);
        expect(good.ledgerOnlyEntryIds, isEmpty);
        expect(good.canCommit, isTrue);
        expect(good.label, 'reconciled');

        // Marking Row 0 create -> projected = 90,000 - 10,000 - 20,000 = 60,000 -> diff +10,000 paise.
        final doubled = evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: {
              0: RowDecision(action: RowAction.create),
              1: RowDecision(action: RowAction.create),
            },
            ledger: ledger,
          ),
        );
        expect(doubled.closingDifference, const Money(10000));
        expect(doubled.canCommit, isFalse);
        expect(_codes(doubled), contains('tieout_mismatch'));
      },
    );

    test('skipUser on a real row breaks tie-out', () {
      // Opening = 100,000; Row 0 = -15,000; Closing = 85,000.
      // Skipping Row 0 -> projected = 100,000 + 0 = 100,000 -> diff = 85,000 - 100,000 = -15,000 paise.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 85000,
        rows: [_row(ordinal: 0, amount: 15000)],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {0: RowDecision(action: RowAction.skipUser)},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.reconciled);
      expect(outcome.closingDifference, const Money(-15000));
      expect(outcome.canCommit, isFalse);
      expect(_codes(outcome), contains('tieout_mismatch'));
    });

    test('zero_amount row with default skipUser ties out cleanly', () {
      // Opening = 100,000; Row 0 = zero info row (skipUser); Row 1 = -10,000 (create); Closing = 90,000.
      final zeroRow = ParsedRow(
        ordinal: 0,
        narration: 'Statement info',
        date: LocalDate(2026, 9, 5),
        issues: const [
          ImportIssue(
            'zero_amount',
            'Zero-amount information row.',
            rowOrdinal: 0,
            blocking: false,
          ),
        ],
      );
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [zeroRow, _row(ordinal: 1, amount: 10000)],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision.defaultFor(zeroRow),
            1: RowDecision.defaultFor(evidence.rows[1]),
          },
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
        ),
      );
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test('overriding an unreadable row makes both Gate 1 and Gate 2 pass', () {
      // Opening = 100,000; Row 0 missing amount/direction -> correction -10,000 debit; Closing = 90,000.
      final badRow = ParsedRow(
        ordinal: 0,
        narration: 'Corrupt line',
        date: null,
        amount: null,
        direction: null,
        issues: const [
          ImportIssue('invalid_date', 'Bad date', rowOrdinal: 0),
          ImportIssue('invalid_amount', 'Bad amount', rowOrdinal: 0),
        ],
      );
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [badRow],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(
              action: RowAction.create,
              correction: RowCorrection(
                date: LocalDate(2026, 9, 10),
                amount: const Money(10000),
                direction: EntryDirection.debit,
              ),
            ),
          },
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.reconciled);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test('gate1 mismatch blocks even with acceptIncomplete true', () {
      // Opening = 100,000; Row 0 = -10,000; statement closing = 89,999 (contradicts rows).
      final evidence = _bankStatement(
        opening: 100000,
        closing: 89999,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.mismatch);
      expect(outcome.canCommit, isFalse);
      expect(outcome.label, isNull);
    });

    test('gate1 incomplete requires acceptIncomplete true to commit', () {
      // Opening = 100,000; Row 0 = -10,000 with blocking invalid_narration -> Gate 1 incomplete.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [
          _row(
            ordinal: 0,
            amount: 10000,
            issues: const [
              ImportIssue('invalid_narration', 'Missing text', rowOrdinal: 0),
            ],
          ),
        ],
      );
      final ledger = _bankSnapshot(
        balanceBeforePeriod: 100000,
        balanceAtPeriodEnd: 100000,
      );
      final decisions = {0: RowDecision(action: RowAction.create)};

      final blocked = evaluateImportGate(
        GateInput(evidence: evidence, decisions: decisions, ledger: ledger),
      );
      expect(blocked.gate1.status, ReconciliationStatus.incomplete);
      expect(blocked.continuityDifference, Money.zero);
      expect(blocked.closingDifference, Money.zero);
      expect(blocked.canCommit, isFalse);
      expect(blocked.label, isNull);

      final accepted = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: decisions,
          ledger: ledger,
          acceptIncomplete: true,
        ),
      );
      expect(accepted.canCommit, isTrue);
      expect(accepted.label, 'acceptedIncomplete');
    });

    test(
      'missing period emits tieout_unavailable and requires acceptIncomplete',
      () {
        // Opening = 100,000; Row 0 = -10,000; Closing = 90,000; periodStart/End null, ledger null.
        final evidence = _bankStatement(
          opening: 100000,
          closing: 90000,
          start: null,
          end: null,
          rows: [_row(ordinal: 0, amount: 10000)],
        );
        final decisions = {0: RowDecision(action: RowAction.create)};

        final blocked = evaluateImportGate(
          GateInput(evidence: evidence, decisions: decisions),
        );
        expect(blocked.gate1.status, ReconciliationStatus.incomplete);
        expect(_codes(blocked), contains('tieout_unavailable'));
        expect(blocked.continuityDifference, isNull);
        expect(blocked.closingDifference, isNull);
        expect(blocked.canCommit, isFalse);
        expect(blocked.label, isNull);

        final accepted = evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: decisions,
            acceptIncomplete: true,
          ),
        );
        expect(accepted.canCommit, isTrue);
        expect(accepted.label, 'acceptedIncomplete');
      },
    );
  });

  group('credit card sign convention', () {
    test('outstanding 5,000 -> 7,500 with 4,000 purchases and 1,500 payment ties out', () {
      // Card statement: opening = +500,000 paise (₹5,000 owed), closing = +750,000 paise (₹7,500 owed).
      // Purchases = 400,000 paise debit (-400,000 on ledger); payment = 150,000 paise credit (+150,000 on ledger).
      // Statement check: 500,000 + 400,000 - 150,000 = 750,000.
      // Ledger before = -500,000 paise; s(opening) = -500,000 -> continuity diff = 0.
      // Projected = -500,000 + (-400,000 + 150,000) = -750,000 = s(750,000) -> closing diff = 0.
      final evidence = _cardStatement(
        opening: 500000,
        closing: 750000,
        rows: [
          _row(ordinal: 0, amount: 400000, balance: 900000),
          _row(
            ordinal: 1,
            amount: 150000,
            direction: EntryDirection.credit,
            balance: 750000,
          ),
        ],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(action: RowAction.create),
            1: RowDecision(action: RowAction.create),
          },
          ledger: _cardSnapshot(
            balanceBeforePeriod: -500000,
            balanceAtPeriodEnd: -500000,
          ),
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.reconciled);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test('card tie-out works when payment was already adopted in ledger', () {
      // Payment (+150,000) already in ledger at period end: B_end = -500,000 + 150,000 = -350,000.
      // Row 0 purchase (-400,000) is create; Row 1 payment is adoptExisting('e-pay').
      // Projected = -350,000 - 400,000 = -750,000 == s(750,000).
      final evidence = _cardStatement(
        opening: 500000,
        closing: 750000,
        rows: [
          _row(ordinal: 0, amount: 400000),
          _row(ordinal: 1, amount: 150000, direction: EntryDirection.credit),
        ],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(action: RowAction.create),
            1: RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: 'e-pay',
            ),
          },
          ledger: _cardSnapshot(
            balanceBeforePeriod: -500000,
            balanceAtPeriodEnd: -350000,
            entriesInPeriod: [(id: 'e-pay', date: LocalDate(2026, 9, 15))],
          ),
        ),
      );
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.ledgerOnlyEntryIds, isEmpty);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test(
      'wrong sign on ledger or statement or account type fails both ways',
      () {
        final cardEvidence = _cardStatement(
          opening: 500000,
          closing: 750000,
          rows: [
            _row(ordinal: 0, amount: 400000),
            _row(ordinal: 1, amount: 150000, direction: EntryDirection.credit),
          ],
        );
        final cardDecisions = {
          0: RowDecision(action: RowAction.create),
          1: RowDecision(action: RowAction.create),
        };

        // Direction 1a: positive B_before (+500,000) on creditCard ledger -> continuity gap -1,000,000.
        final wrongBefore = evaluateImportGate(
          GateInput(
            evidence: cardEvidence,
            decisions: cardDecisions,
            ledger: _cardSnapshot(
              balanceBeforePeriod: 500000,
              balanceAtPeriodEnd: -500000,
            ),
          ),
        );
        expect(wrongBefore.continuityDifference, const Money(-1000000));
        expect(wrongBefore.canCommit, isFalse);
        expect(_codes(wrongBefore), contains('continuity_gap'));

        // Direction 1b: positive B_end (+500,000) on creditCard ledger -> projected +250,000 vs -750,000.
        final wrongEnd = evaluateImportGate(
          GateInput(
            evidence: cardEvidence,
            decisions: cardDecisions,
            ledger: _cardSnapshot(
              balanceBeforePeriod: -500000,
              balanceAtPeriodEnd: 500000,
            ),
          ),
        );
        expect(wrongEnd.closingDifference, const Money(-1000000));
        expect(wrongEnd.canCommit, isFalse);
        expect(_codes(wrongEnd), contains('tieout_mismatch'));

        // Direction 2a: card statement imported into bank account -> s(v) = +v, projected = 500k - 250k = 250k != 750k.
        final cardIntoBank = evaluateImportGate(
          GateInput(
            evidence: cardEvidence,
            decisions: cardDecisions,
            ledger: _bankSnapshot(
              balanceBeforePeriod: 500000,
              balanceAtPeriodEnd: 500000,
            ),
          ),
        );
        expect(cardIntoBank.canCommit, isFalse);
        expect(_codes(cardIntoBank), contains('tieout_mismatch'));

        // Direction 2b: negative-signed empty bank statement imported into card account -> s(-500k) = +500k != -500k.
        final negBankIntoCard = evaluateImportGate(
          GateInput(
            evidence: _bankStatement(opening: -500000, closing: -500000),
            decisions: const {},
            ledger: _cardSnapshot(
              balanceBeforePeriod: -500000,
              balanceAtPeriodEnd: -500000,
            ),
          ),
        );
        expect(negBankIntoCard.canCommit, isFalse);
        expect(
          _codes(negBankIntoCard),
          containsAll(['continuity_gap', 'tieout_mismatch']),
        );

        // Direction 2c: negative balances on a creditCard statement fail Gate 1 mismatch.
        final negativeCardStatement = evaluateImportGate(
          GateInput(
            evidence: _cardStatement(
              opening: -500000,
              closing: -750000,
              rows: [
                _row(ordinal: 0, amount: 400000),
                _row(
                  ordinal: 1,
                  amount: 150000,
                  direction: EntryDirection.credit,
                ),
              ],
            ),
            decisions: cardDecisions,
            ledger: _cardSnapshot(
              balanceBeforePeriod: -500000,
              balanceAtPeriodEnd: -500000,
            ),
          ),
        );
        expect(
          negativeCardStatement.gate1.status,
          ReconciliationStatus.mismatch,
        );
        expect(negativeCardStatement.canCommit, isFalse);
      },
    );
  });

  group('first import and backfill opening rules', () {
    test(
      'first import without setOpeningFromStatement fails against zero opening',
      () {
        // Empty account starts at openingDate 2026-09-01, openingBalance 0.
        // Statement 2026-09-01..2026-09-30 has opening 100,000, row -10,000, closing 90,000.
        final evidence = _bankStatement(
          opening: 100000,
          closing: 90000,
          rows: [_row(ordinal: 0, amount: 10000)],
        );
        final outcome = evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: {0: RowDecision(action: RowAction.create)},
            ledger: _bankSnapshot(
              openingDate: LocalDate(2026, 9, 1),
              openingBalance: 0,
              hasEntries: false,
              balanceBeforePeriod: 0,
              balanceAtPeriodEnd: 0,
            ),
          ),
        );
        expect(outcome.openingChange, isFalse);
        expect(outcome.continuityDifference, const Money(100000));
        expect(outcome.closingDifference, const Money(100000));
        expect(outcome.canCommit, isFalse);
        expect(
          _codes(outcome),
          containsAll(['continuity_gap', 'tieout_mismatch']),
        );
      },
    );

    test('first import with setOpeningFromStatement sets opening and ties out even if account created later', () {
      // Account created 2026-10-15 (default openingDate = today, openingBalance = 0, hasEntries = false).
      // Importing first statement 2026-09-01..2026-09-30: opening 100,000, row -10,000, closing 90,000.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2026, 10, 15),
            openingBalance: 0,
            hasEntries: false,
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: 0,
          ),
          setOpeningFromStatement: true,
        ),
      );
      expect(outcome.openingChange, isTrue);
      expect(outcome.openingChangeKind, OpeningChangeKind.first);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test('backfill allowed when closing equals openingBalance and ends day before openingDate', () {
      // Existing bank account opened 2026-10-01 with openingBalance 100,000 paise (hasEntries = true).
      // Backfill statement 2026-09-01..2026-09-30: opening 80,000 + credit 20,000 = closing 100,000.
      // Before commit, ledger balances before openingDate are 0.
      final bankBackfill = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            start: '2026-09-01',
            end: '2026-09-30',
            opening: 80000,
            closing: 100000,
            rows: [
              _row(ordinal: 0, amount: 20000, direction: EntryDirection.credit),
            ],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2026, 10, 1),
            openingBalance: 100000,
            hasEntries: true,
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: 0,
          ),
        ),
      );
      expect(bankBackfill.openingChange, isTrue);
      expect(bankBackfill.openingChangeKind, OpeningChangeKind.backfill);
      expect(bankBackfill.continuityDifference, Money.zero);
      expect(bankBackfill.closingDifference, Money.zero);
      expect(bankBackfill.canCommit, isTrue);
      expect(bankBackfill.label, 'reconciled');

      // Card backfill: account opened 2026-10-01 with openingBalance -500,000 (₹5,000 owed).
      // Statement 2026-09-01..2026-09-30: opening 300,000 + purchase debit 200,000 = closing 500,000.
      // s(500,000) = -500,000 == openingBalance; projected = -300,000 - 200,000 = -500,000.
      final cardBackfill = evaluateImportGate(
        GateInput(
          evidence: _cardStatement(
            start: '2026-09-01',
            end: '2026-09-30',
            opening: 300000,
            closing: 500000,
            rows: [_row(ordinal: 0, amount: 200000)],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _cardSnapshot(
            openingDate: LocalDate(2026, 10, 1),
            openingBalance: -500000,
            hasEntries: true,
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: 0,
          ),
        ),
      );
      expect(cardBackfill.openingChange, isTrue);
      expect(cardBackfill.openingChangeKind, OpeningChangeKind.backfill);
      expect(cardBackfill.continuityDifference, Money.zero);
      expect(cardBackfill.closingDifference, Money.zero);
      expect(cardBackfill.canCommit, isTrue);
      expect(cardBackfill.label, 'reconciled');
    });

    test('backfill refused on 1-day gap or closing mismatch even with acceptIncomplete', () {
      // Gap of 1 day: period ends 2026-09-29 while openingDate is 2026-10-01.
      final gapDay = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            start: '2026-09-01',
            end: '2026-09-29',
            opening: 80000,
            closing: 100000,
            rows: [
              _row(ordinal: 0, amount: 20000, direction: EntryDirection.credit),
            ],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2026, 10, 1),
            openingBalance: 100000,
            hasEntries: true,
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: 0,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(gapDay.openingChange, isFalse);
      expect(gapDay.openingChangeKind, isNull);
      expect(gapDay.canCommit, isFalse);
      expect(gapDay.label, isNull);
      expect(_codes(gapDay), contains('before_account_opening'));

      // Different closing: statement closing 99,999 != openingBalance 100,000.
      final wrongBalance = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            start: '2026-09-01',
            end: '2026-09-30',
            opening: 80000,
            closing: 99999,
            rows: [
              _row(ordinal: 0, amount: 19999, direction: EntryDirection.credit),
            ],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2026, 10, 1),
            openingBalance: 100000,
            hasEntries: true,
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: 0,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(wrongBalance.openingChange, isFalse);
      expect(wrongBalance.openingChangeKind, isNull);
      expect(wrongBalance.canCommit, isFalse);
      expect(wrongBalance.label, isNull);
      expect(_codes(wrongBalance), contains('before_account_opening'));
    });
  });

  group('backfill seam (D-058 b)', () {
    // Opening pulled back to 14 Apr by an early row of the statement that
    // starts on 16 Apr (the seam); opening balance 50,000.
    LedgerSnapshot seamSnapshot(LocalDate? seam) => LedgerSnapshot(
      accountType: AccountType.bank,
      openingDate: LocalDate(2026, 4, 14),
      openingBalance: Money(50000),
      hasEntries: true,
      balanceBeforePeriod: Money.zero,
      balanceAtPeriodEnd: Money.zero,
      backfillSeam: seam,
    );

    // opening 40,000 + credit 10,000 = closing 50,000.
    GateOutcome backfill(String start, String end, LocalDate? seam) =>
        evaluateImportGate(
          GateInput(
            evidence: _bankStatement(
              start: start,
              end: end,
              opening: 40000,
              closing: 50000,
              rows: [
                _row(
                  ordinal: 0,
                  date: '2026-03-20',
                  amount: 10000,
                  direction: EntryDirection.credit,
                ),
              ],
            ),
            decisions: {0: RowDecision(action: RowAction.create)},
            ledger: seamSnapshot(seam),
          ),
        );

    test('a statement ending the day before the seam backfills', () {
      final outcome = backfill(
        '2026-03-16',
        '2026-04-15',
        LocalDate(2026, 4, 16),
      );
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
      expect(outcome.openingChangeKind, OpeningChangeKind.backfill);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(_codes(outcome), isNot(contains('before_account_opening')));
    });

    test('with a seam, ending the day before the opening date is refused', () {
      final outcome = backfill(
        '2026-03-14',
        '2026-04-13',
        LocalDate(2026, 4, 16),
      );
      expect(outcome.canCommit, isFalse);
      expect(outcome.openingChange, isFalse);
      expect(_codes(outcome), contains('before_account_opening'));
    });

    test('without a seam the opening date is the boundary, as before', () {
      final atOpening = backfill('2026-03-14', '2026-04-13', null);
      expect(atOpening.label, 'reconciled');
      expect(atOpening.openingChangeKind, OpeningChangeKind.backfill);

      final atSeamDay = backfill('2026-03-16', '2026-04-15', null);
      expect(atSeamDay.canCommit, isFalse);
      expect(_codes(atSeamDay), contains('before_account_opening'));
    });

    test('a seam on or before the opening date throws ArgumentError', () {
      for (final seam in [LocalDate(2026, 4, 14), LocalDate(2026, 4, 1)]) {
        expect(
          () => seamSnapshot(seam),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'backfillSeam must be after openingDate.',
            ),
          ),
        );
      }
    });
  });

  group('already imported, ledger-only, FY boundary, and overflow', () {
    test('already imported blocks even with acceptIncomplete; different closing does not trigger', () {
      // Statement 2026-09-01..2026-09-30, opening = 100,000, closing = 90,000.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 90000,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      final duplicateBatchOutcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(
              action: RowAction.skipDuplicate,
              matchedEntryId: 'e-1',
            ),
          },
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 90000,
            committedBatches: [
              (
                batchId: 'batch-sep-csv',
                start: LocalDate(2026, 9, 1),
                end: LocalDate(2026, 9, 30),
                opening: const Money(100000),
                closing: const Money(90000),
              ),
            ],
          ),
          acceptIncomplete: true,
        ),
      );
      expect(duplicateBatchOutcome.canCommit, isFalse);
      expect(duplicateBatchOutcome.label, isNull);
      final alreadyIssue = duplicateBatchOutcome.issues.singleWhere(
        (i) => i.code == 'already_imported',
      );
      expect(alreadyIssue.blocking, isTrue);
      expect(alreadyIssue.message, contains('batch-sep-csv'));

      // Same period and opening, but different closing (95,000 vs 90,000) -> does not trigger.
      final differentClosing = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(
              action: RowAction.skipDuplicate,
              matchedEntryId: 'e-1',
            ),
          },
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 90000,
            committedBatches: [
              (
                batchId: 'batch-partial',
                start: LocalDate(2026, 9, 1),
                end: LocalDate(2026, 9, 30),
                opening: const Money(100000),
                closing: const Money(95000),
              ),
            ],
          ),
        ),
      );
      expect(_codes(differentClosing), isNot(contains('already_imported')));
      expect(differentClosing.canCommit, isTrue);
      expect(differentClosing.label, 'reconciled');
    });

    test('ledger-only entries are listed, non-blocking, omit amounts, and exclude claimed entries', () {
      // Suppose period has two offsetting manual entries e-unclaimed-1 (+5,000) and e-unclaimed-2 (-5,000)
      // plus e-claimed (-10,000) adopted by row 0. Balance at period end = 100,000 - 10,000 = 90,000.
      // Statement opening 100,000 -> row 0 (-10,000 adoptExisting) + row 1 (-20,000 create) -> closing 70,000.
      final evidence = _bankStatement(
        opening: 100000,
        closing: 70000,
        rows: [
          _row(ordinal: 0, amount: 10000),
          _row(ordinal: 1, amount: 20000),
        ],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: {
            0: RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: 'e-claimed',
            ),
            1: RowDecision(action: RowAction.create),
          },
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 90000,
            entriesInPeriod: [
              (id: 'e-claimed', date: LocalDate(2026, 9, 5)),
              (id: 'e-unclaimed-1', date: LocalDate(2026, 9, 12)),
              (id: 'e-unclaimed-2', date: LocalDate(2026, 9, 14)),
            ],
          ),
        ),
      );
      expect(outcome.ledgerOnlyEntryIds, ['e-unclaimed-1', 'e-unclaimed-2']);
      final ledgerOnlyIssues = outcome.issues
          .where((i) => i.code == 'ledger_only')
          .toList();
      expect(ledgerOnlyIssues, hasLength(2));
      expect(ledgerOnlyIssues.every((i) => !i.blocking), isTrue);
      expect(ledgerOnlyIssues[0].message, contains('e-unclaimed-1'));
      expect(ledgerOnlyIssues[1].message, contains('e-unclaimed-2'));
      expect(ledgerOnlyIssues.every((i) => !i.message.contains('₹')), isTrue);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test('FY boundary 2025-03-01..2025-03-31 then 2025-04-01..2025-04-30 ties out continuously', () {
      // March 2025 (end of FY 2024-25): opening = 500,000 paise (₹5,000.00),
      // debit = 100,000 paise (₹1,000.00) on 2025-03-31 -> closing = 400,000 paise (₹4,000.00).
      final march = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            start: '2025-03-01',
            end: '2025-03-31',
            opening: 500000,
            closing: 400000,
            rows: [_row(ordinal: 0, date: '2025-03-31', amount: 100000)],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2025, 3, 1),
            openingBalance: 500000,
            hasEntries: false,
            balanceBeforePeriod: 500000,
            balanceAtPeriodEnd: 500000,
          ),
        ),
      );
      expect(march.canCommit, isTrue);
      expect(march.label, 'reconciled');

      // April 2025 (start of FY 2025-26): B(2025-03-31) = 400,000 paise,
      // credit = 200,000 paise (₹2,000.00) on 2025-04-01 -> closing = 600,000 paise (₹6,000.00).
      final april = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            start: '2025-04-01',
            end: '2025-04-30',
            opening: 400000,
            closing: 600000,
            rows: [
              _row(
                ordinal: 0,
                date: '2025-04-01',
                amount: 200000,
                direction: EntryDirection.credit,
              ),
            ],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2025, 3, 1),
            openingBalance: 500000,
            hasEntries: true,
            balanceBeforePeriod: 400000,
            balanceAtPeriodEnd: 400000,
          ),
        ),
      );
      expect(april.continuityDifference, Money.zero);
      expect(april.closingDifference, Money.zero);
      expect(april.canCommit, isTrue);
      expect(april.label, 'reconciled');
    });

    test('BigInt overflow emits blocking tieout_overflow while cancelling sums tie out', () {
      // Case 1: projected closing overflows _maximum + 100.
      // Opening = 0, Row 0 = +100 credit, Closing = 100 -> Gate 1 reconciled.
      // Ledger end = _maximum -> projected = _maximum + 100 -> tieout_overflow.
      final projectedOverflow = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            opening: 0,
            closing: 100,
            rows: [
              _row(ordinal: 0, amount: 100, direction: EntryDirection.credit),
            ],
          ),
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: _maximum,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(projectedOverflow.canCommit, isFalse);
      expect(projectedOverflow.label, isNull);
      expect(projectedOverflow.closingDifference, isNull);
      expect(_codes(projectedOverflow), contains('tieout_overflow'));

      // Case 2: continuityDifference overflows _maximum - (-1).
      final continuityOverflow = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(opening: _maximum, closing: _maximum),
          decisions: const {},
          ledger: _bankSnapshot(
            balanceBeforePeriod: -1,
            balanceAtPeriodEnd: _maximum,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(continuityOverflow.canCommit, isFalse);
      expect(continuityOverflow.continuityDifference, isNull);
      expect(_codes(continuityOverflow), contains('tieout_overflow'));

      // Case 3: negating _minimum on creditCard overflows int64.
      final cardNegationOverflow = evaluateImportGate(
        GateInput(
          evidence: _cardStatement(opening: _minimum, closing: _minimum),
          decisions: const {},
          ledger: _cardSnapshot(balanceBeforePeriod: 0, balanceAtPeriodEnd: 0),
          acceptIncomplete: true,
        ),
      );
      expect(cardNegationOverflow.canCommit, isFalse);
      expect(_codes(cardNegationOverflow), contains('tieout_overflow'));

      // Case 4: intermediate sum exceeds int64 (_maximum + _maximum) before cancelling back to 0.
      final cancelling = evaluateImportGate(
        GateInput(
          evidence: _bankStatement(
            opening: 0,
            closing: 0,
            rows: [
              _row(
                ordinal: 0,
                amount: _maximum,
                direction: EntryDirection.credit,
              ),
              _row(
                ordinal: 1,
                amount: _maximum,
                direction: EntryDirection.credit,
              ),
              _row(ordinal: 2, amount: _maximum),
              _row(ordinal: 3, amount: _maximum),
            ],
          ),
          decisions: {
            0: RowDecision(action: RowAction.create),
            1: RowDecision(action: RowAction.create),
            2: RowDecision(action: RowAction.create),
            3: RowDecision(action: RowAction.create),
          },
          ledger: _bankSnapshot(balanceBeforePeriod: 0, balanceAtPeriodEnd: 0),
        ),
      );
      expect(cancelling.closingDifference, Money.zero);
      expect(cancelling.canCommit, isTrue);
      expect(cancelling.label, 'reconciled');
    });

    test('empty statement with no_rows issue and equal opening/closing ties out as reconciled', () {
      // Opening = 500,000, closing = 500,000, rows = [] with parser no_rows ->
      // Gate 1 downgrades to non-blocking empty_statement; createMovement = 0 -> reconciled.
      final evidence = ParsedStatement(
        parserId: 'test/v1',
        metadata: StatementMetadata(
          type: StatementType.bank,
          openingBalance: const Money(500000),
          closingBalance: const Money(500000),
          periodStart: LocalDate(2026, 9, 1),
          periodEnd: LocalDate(2026, 9, 30),
        ),
        rows: const [],
        issues: const [ImportIssue('no_rows', 'Statement has no rows.')],
      );
      final outcome = evaluateImportGate(
        GateInput(
          evidence: evidence,
          decisions: const {},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 500000,
            balanceAtPeriodEnd: 500000,
          ),
        ),
      );
      expect(outcome.gate1.status, ReconciliationStatus.reconciled);
      expect(outcome.gate1.issues.map((i) => i.code), ['empty_statement']);
      expect(outcome.continuityDifference, Money.zero);
      expect(outcome.closingDifference, Money.zero);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');
    });

    test('missing closing with ledger present emits tieout_unavailable and still checks opening date and ledger_only', () {
      // Statement 2026-09-01..2026-09-30 has opening 100,000, missing closing, 1 row -10,000.
      final partialMetadata = _bankStatement(
        opening: 100000,
        closing: null,
        rows: [_row(ordinal: 0, amount: 10000)],
      );
      final ledgerOkDate = _bankSnapshot(
        openingDate: LocalDate(2026, 1, 1),
        balanceBeforePeriod: 100000,
        balanceAtPeriodEnd: 100000,
        entriesInPeriod: [(id: 'e-extra', date: LocalDate(2026, 9, 15))],
      );
      final blockedWithoutAccept = evaluateImportGate(
        GateInput(
          evidence: partialMetadata,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: ledgerOkDate,
        ),
      );
      expect(blockedWithoutAccept.canCommit, isFalse);
      expect(blockedWithoutAccept.continuityDifference, Money.zero);
      expect(blockedWithoutAccept.closingDifference, isNull);
      expect(blockedWithoutAccept.ledgerOnlyEntryIds, ['e-extra']);
      expect(
        _codes(blockedWithoutAccept),
        containsAll(['tieout_unavailable', 'ledger_only']),
      );

      final accepted = evaluateImportGate(
        GateInput(
          evidence: partialMetadata,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: ledgerOkDate,
          acceptIncomplete: true,
        ),
      );
      expect(accepted.canCommit, isTrue);
      expect(accepted.label, 'acceptedIncomplete');

      // Same missing-closing statement before openingDate 2026-10-01 must still block.
      final beforeOpening = evaluateImportGate(
        GateInput(
          evidence: partialMetadata,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            openingDate: LocalDate(2026, 10, 1),
            openingBalance: 100000,
            balanceBeforePeriod: 0,
            balanceAtPeriodEnd: 0,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(beforeOpening.canCommit, isFalse);
      expect(
        _codes(beforeOpening),
        containsAll(['tieout_unavailable', 'before_account_opening']),
      );
    });

    test('contradictory_metadata blocks commit even with acceptIncomplete while invalid_metadata allows it', () {
      final contradictory = ParsedStatement(
        parserId: 'test/v1',
        metadata: StatementMetadata(
          type: StatementType.bank,
          openingBalance: const Money(100000),
          closingBalance: const Money(90000),
          periodStart: LocalDate(2026, 9, 1),
          periodEnd: LocalDate(2026, 9, 30),
        ),
        rows: [_row(ordinal: 0, amount: 10000)],
        issues: const [
          ImportIssue(
            'contradictory_metadata',
            'Explicit and printed closingBalance disagree.',
          ),
        ],
      );
      final blocked = evaluateImportGate(
        GateInput(
          evidence: contradictory,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(blocked.gate1.status, ReconciliationStatus.mismatch);
      expect(blocked.canCommit, isFalse);
      expect(blocked.label, isNull);

      final invalidMeta = ParsedStatement(
        parserId: 'test/v1',
        metadata: StatementMetadata(
          type: StatementType.bank,
          openingBalance: const Money(100000),
          closingBalance: const Money(90000),
          periodStart: LocalDate(2026, 9, 1),
          periodEnd: LocalDate(2026, 9, 30),
        ),
        rows: [_row(ordinal: 0, amount: 10000)],
        issues: const [
          ImportIssue('invalid_metadata', 'Printed totalDue value is invalid.'),
        ],
      );
      final accepted = evaluateImportGate(
        GateInput(
          evidence: invalidMeta,
          decisions: {0: RowDecision(action: RowAction.create)},
          ledger: _bankSnapshot(
            balanceBeforePeriod: 100000,
            balanceAtPeriodEnd: 100000,
          ),
          acceptIncomplete: true,
        ),
      );
      expect(accepted.gate1.status, ReconciliationStatus.incomplete);
      expect(accepted.canCommit, isTrue);
      expect(accepted.label, 'acceptedIncomplete');
    });
  });

  group('one row per expected item (CD-2)', () {
    final april = YearMonth(2026, 4);
    final may = YearMonth(2026, 5);

    RowDecision claim(YearMonth month, {RowAction? action}) => RowDecision(
      action: action ?? RowAction.create,
      scheduleId: 'sch-1',
      scheduleMonth: month,
    );

    GateOutcome run(
      Map<int, RowDecision> decisions, {
      bool acceptIncomplete = false,
      int closing = 80000,
    }) => evaluateImportGate(
      GateInput(
        evidence: _bankStatement(
          opening: 100000,
          closing: closing,
          rows: [
            _row(ordinal: 0, amount: 10000),
            _row(ordinal: 1, amount: 10000),
          ],
        ),
        decisions: decisions,
        acceptIncomplete: acceptIncomplete,
        ledger: _bankSnapshot(
          balanceBeforePeriod: 100000,
          balanceAtPeriodEnd: 100000,
        ),
      ),
    );

    test('two create rows with the same claim block, even when incomplete '
        'imports are accepted', () {
      for (final accept in [false, true]) {
        final outcome = run({
          0: claim(april),
          1: claim(april),
        }, acceptIncomplete: accept);
        expect(outcome.canCommit, isFalse);
        expect(outcome.label, isNull);
        final issue = outcome.issues.singleWhere(
          (i) => i.code == 'duplicate_schedule_claim',
        );
        expect(issue.rowOrdinal, 1);
        expect(issue.blocking, isTrue);
        expect(
          issue.message,
          'Two rows are matched to the same expected item.',
        );
      }
    });

    test('different months raise no issue', () {
      final outcome = run({0: claim(april), 1: claim(may)});
      expect(_codes(outcome), isNot(contains('duplicate_schedule_claim')));
      expect(outcome.canCommit, isTrue);
    });

    test('a skipped row with the same claim raises no issue', () {
      final outcome = run({
        0: RowDecision(action: RowAction.skipUser),
        1: claim(april),
      }, closing: 90000);
      expect(_codes(outcome), isNot(contains('duplicate_schedule_claim')));
    });
  });
}

ParsedRow _row({
  required int ordinal,
  String date = '2026-09-10',
  required int amount,
  EntryDirection direction = EntryDirection.debit,
  int? balance,
  List<ImportIssue> issues = const [],
}) => ParsedRow(
  ordinal: ordinal,
  narration: 'Row $ordinal',
  date: LocalDate.parse(date),
  amount: Money(amount),
  direction: direction,
  runningBalance: balance == null ? null : Money(balance),
  issues: issues,
);

ParsedStatement _bankStatement({
  required int? opening,
  required int? closing,
  String? start = '2026-09-01',
  String? end = '2026-09-30',
  List<ParsedRow> rows = const [],
}) => ParsedStatement(
  parserId: 'test/v1',
  metadata: StatementMetadata(
    type: StatementType.bank,
    openingBalance: opening == null ? null : Money(opening),
    closingBalance: closing == null ? null : Money(closing),
    periodStart: start == null ? null : LocalDate.parse(start),
    periodEnd: end == null ? null : LocalDate.parse(end),
  ),
  rows: rows,
);

ParsedStatement _cardStatement({
  required int? opening,
  required int? closing,
  String? start = '2026-09-01',
  String? end = '2026-09-30',
  List<ParsedRow> rows = const [],
}) => ParsedStatement(
  parserId: 'test/v1',
  metadata: StatementMetadata(
    type: StatementType.creditCard,
    openingBalance: opening == null ? null : Money(opening),
    closingBalance: closing == null ? null : Money(closing),
    periodStart: start == null ? null : LocalDate.parse(start),
    periodEnd: end == null ? null : LocalDate.parse(end),
  ),
  rows: rows,
);

LedgerSnapshot _bankSnapshot({
  LocalDate? openingDate,
  int openingBalance = 100000,
  bool hasEntries = true,
  required int balanceBeforePeriod,
  required int balanceAtPeriodEnd,
  List<({String id, LocalDate date})> entriesInPeriod = const [],
  List<
        ({
          String batchId,
          LocalDate start,
          LocalDate end,
          Money? opening,
          Money? closing,
        })
      >
      committedBatches =
      const [],
}) => LedgerSnapshot(
  accountType: AccountType.bank,
  openingDate: openingDate ?? LocalDate(2026, 1, 1),
  openingBalance: Money(openingBalance),
  hasEntries: hasEntries,
  balanceBeforePeriod: Money(balanceBeforePeriod),
  balanceAtPeriodEnd: Money(balanceAtPeriodEnd),
  entriesInPeriod: entriesInPeriod,
  committedBatches: committedBatches,
);

LedgerSnapshot _cardSnapshot({
  LocalDate? openingDate,
  int openingBalance = -500000,
  bool hasEntries = true,
  required int balanceBeforePeriod,
  required int balanceAtPeriodEnd,
  List<({String id, LocalDate date})> entriesInPeriod = const [],
  List<
        ({
          String batchId,
          LocalDate start,
          LocalDate end,
          Money? opening,
          Money? closing,
        })
      >
      committedBatches =
      const [],
}) => LedgerSnapshot(
  accountType: AccountType.creditCard,
  openingDate: openingDate ?? LocalDate(2026, 1, 1),
  openingBalance: Money(openingBalance),
  hasEntries: hasEntries,
  balanceBeforePeriod: Money(balanceBeforePeriod),
  balanceAtPeriodEnd: Money(balanceAtPeriodEnd),
  entriesInPeriod: entriesInPeriod,
  committedBatches: committedBatches,
);

List<String> _codes(GateOutcome outcome) =>
    outcome.issues.map((i) => i.code).toList();
