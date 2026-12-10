import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/ai_row_tagging.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/services/statement_ai_extractor.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_row_tagging.dart';

// TASK-037 direction rules (a)–(d) and ordinals. All content is invented.

ParsedStatement _accept(RowTaggingFixture f, [Map<String, Object?>? answer]) {
  final result = validateRowTagging(
    answer ?? f.correctAnswer(),
    doc: f.doc,
    sent: rowsRequestFor(f.doc)!.sent,
    statementType: f.statementType,
    dateOrder: DateOrder.dayFirst,
  );
  expect(result, isA<RowsAccepted>());
  return (result as RowsAccepted).statement;
}

const _debit = EntryDirection.debit;
const _credit = EntryDirection.credit;

List<EntryDirection?> _directions(ParsedStatement s) => [
  for (final r in s.rows) r.direction,
];

List<String> _codes(ParsedRow row) => [for (final i in row.issues) i.code];

void _expectValues(ParsedStatement s, List<(String, int, bool)> expected) {
  expect(s.rows, hasLength(expected.length));
  for (var i = 0; i < expected.length; i++) {
    final row = s.rows[i];
    final (date, paise, debit) = expected[i];
    expect(row.ordinal, i);
    expect(row.date, LocalDate.parse(date));
    expect(row.amount, Money(paise));
    expect(row.direction, debit ? _debit : _credit);
    expect(row.issues, isEmpty);
  }
}

void _expectAmbiguous(ParsedRow row) {
  expect(row.direction, isNull);
  expect(row.issues.map((i) => (i.code, i.message, i.rowOrdinal, i.blocking)), [
    (
      'ambiguous_direction',
      'The direction of this row could not be established. Set it in review.',
      row.ordinal,
      true,
    ),
  ]);
}

void main() {
  group('bank, balance chain (b)', () {
    test('oldest-first: chain directions, printed ordinals, reconciles', () {
      final statement = _accept(bankFixture());
      _expectValues(statement, bankExpected);
      expect([for (final r in statement.rows) r.sourceLine], [3, 4, 6, 2, 3]);
      expect(
        reconcileStatement(statement).status,
        ReconciliationStatus.reconciled,
      );
    });

    test(
      'newest-first: rows reversed, same values per ordinal, reconciles',
      () {
        final oldest = _accept(bankFixture());
        final newest = _accept(bankFixture(newestFirst: true));
        _expectValues(newest, bankExpected);
        for (var i = 0; i < oldest.rows.length; i++) {
          expect(newest.rows[i].date, oldest.rows[i].date);
          expect(newest.rows[i].amount, oldest.rows[i].amount);
          expect(newest.rows[i].direction, oldest.rows[i].direction);
          expect(newest.rows[i].runningBalance, oldest.rows[i].runningBalance);
          expect(newest.rows[i].narration, oldest.rows[i].narration);
        }
        // Chronological ordinal 0 is printed last on page 3.
        expect(newest.rows.first.sourcePage, 3);
        expect(newest.rows.last.sourcePage, 2);
        expect(
          reconcileStatement(newest).status,
          ReconciliationStatus.reconciled,
        );
      },
    );

    test('markers and the chain agree', () {
      final statement = _accept(bankFixture(markers: true));
      _expectValues(statement, bankExpected);
    });

    test('first row without an opening balance stays ambiguous', () {
      final statement = _accept(bankFixture(withOpening: false));
      expect(statement.metadata.openingBalance, isNull);
      _expectAmbiguous(statement.rows[0]);
      for (var i = 1; i < bankExpected.length; i++) {
        expect(
          statement.rows[i].direction,
          bankExpected[i].$3 ? _debit : _credit,
        );
        expect(statement.rows[i].issues, isEmpty);
      }
    });

    test('first row with an opening that does not match stays ambiguous', () {
      final statement = _accept(
        tableFixture(
          type: StatementType.bank,
          opening: '9,500.00',
          rows: [
            (
              date: '02/05/2026',
              narration: 'RENT',
              amount: '1,000.00',
              balance: '9,000.00',
            ),
            (
              date: '03/05/2026',
              narration: 'SALARY',
              amount: '4,000.00',
              balance: '13,000.00',
            ),
          ],
        ),
      );
      _expectAmbiguous(statement.rows[0]);
      expect(statement.rows[1].direction, _credit);
    });

    test('symmetric chain: both orders hold, nothing is decided', () {
      final statement = _accept(
        tableFixture(
          type: StatementType.bank,
          opening: '2,000.00',
          closing: '1,000.00',
          rows: [
            (
              date: '02/05/2026',
              narration: 'SHOP',
              amount: '500.00',
              balance: '1,500.00',
            ),
            (
              date: '03/05/2026',
              narration: 'CAFE',
              amount: '500.00',
              balance: '1,000.00',
            ),
          ],
        ),
      );
      // Order not proven: printed order, no direction from the chain, and
      // (c) does not run without a marked row.
      expect([for (final r in statement.rows) r.narration], ['SHOP', 'CAFE']);
      statement.rows.forEach(_expectAmbiguous);
    });

    test('card running balances: an increase is a debit', () {
      final statement = _accept(
        tableFixture(
          type: StatementType.creditCard,
          opening: '5,000.00 Dr',
          closing: '5,500.00 Dr',
          rows: [
            (
              date: '02/05/2026',
              narration: 'GROCER',
              amount: '2,000.00',
              balance: '7,000.00 Dr',
            ),
            (
              date: '05/05/2026',
              narration: 'PAYMENT',
              amount: '3,000.00',
              balance: '4,000.00 Dr',
            ),
            (
              date: '09/05/2026',
              narration: 'FUEL',
              amount: '1,500.00',
              balance: '5,500.00 Dr',
            ),
          ],
        ),
      );
      expect(_directions(statement), [_debit, _credit, _debit]);
      expect(statement.rows.first.runningBalance, Money(700000));
      expect(
        reconcileStatement(statement).status,
        ReconciliationStatus.reconciled,
      );
    });
  });

  group('(a) vs (b)', () {
    test('a Cr row whose bank balance went down is contradictory', () {
      final statement = _accept(
        tableFixture(
          type: StatementType.bank,
          opening: '10,000.00',
          closing: '10,500.00',
          rows: [
            (
              date: '02/05/2026',
              narration: 'RENT',
              amount: '1,000.00',
              balance: '9,000.00',
            ),
            (
              date: '04/05/2026',
              narration: 'REFUND',
              amount: '500.00 Cr',
              balance: '8,500.00',
            ),
            (
              date: '06/05/2026',
              narration: 'SALARY',
              amount: '2,000.00',
              balance: '10,500.00',
            ),
          ],
        ),
      );
      expect(_directions(statement), [_debit, null, _credit]);
      final conflict = statement.rows[1];
      expect(conflict.issues.map((i) => (i.code, i.message, i.rowOrdinal)), [
        (
          'contradictory_direction',
          'The amount marker contradicts the running balance.',
          1,
        ),
      ]);
      // (c) is skipped: "every undecided row is a debit" would reconcile
      // and fill the contradictory row, but it must stay null.
      expect(statement.rows[0].issues, isEmpty);
      expect(statement.rows[2].issues, isEmpty);
    });
  });

  group('card, (a) markers and (c) one-sided marking', () {
    test('Cr credits by (a), unsigned purchases by (c); reconciles', () {
      final statement = _accept(cardFixture());
      _expectValues(statement, cardExpected);
      expect(statement.metadata.type, StatementType.creditCard);
      expect(statement.metadata.openingBalance, Money(1200000));
      expect(statement.metadata.closingBalance, Money(1545000));
      expect(statement.rows.last.narration, 'RESTAURANT DINE MUMBAI IN');
      expect(
        reconcileStatement(statement).status,
        ReconciliationStatus.reconciled,
      );
    });

    test(
      'without the closing line: unsigned rows ambiguous, Cr rows credit',
      () {
        final statement = _accept(cardFixture(withClosing: false));
        expect(statement.metadata.closingBalance, isNull);
        for (var i = 0; i < cardExpected.length; i++) {
          final row = statement.rows[i];
          if (cardExpected[i].$3) {
            _expectAmbiguous(row);
          } else {
            expect(row.direction, _credit);
            expect(row.issues, isEmpty);
          }
        }
      },
    );

    test('card "-" credits (D-058d) are credits by (a)', () {
      final statement = _accept(cardFixture(minusCredits: true));
      _expectValues(statement, cardExpected);
      expect(
        reconcileStatement(statement).status,
        ReconciliationStatus.reconciled,
      );
    });

    test('(c) neither hypothesis reconciles: undecided rows ambiguous', () {
      final statement = _accept(cardFixture(closing: '99,999.00'));
      for (var i = 0; i < cardExpected.length; i++) {
        if (cardExpected[i].$3) {
          _expectAmbiguous(statement.rows[i]);
        } else {
          expect(statement.rows[i].direction, _credit);
        }
      }
    });

    test('(c) on a bank: unsigned rows become credits when only that '
        'reconciles', () {
      final statement = _accept(
        tableFixture(
          type: StatementType.bank,
          opening: '10,000.00',
          closing: '14,000.00',
          rows: [
            (
              date: '02/05/2026',
              narration: 'RENT',
              amount: '1,000.00 Dr',
              balance: null,
            ),
            (
              date: '04/05/2026',
              narration: 'SALARY',
              amount: '5,000.00',
              balance: null,
            ),
          ],
        ),
      );
      expect(_directions(statement), [_debit, _credit]);
      expect(statement.rows.every((r) => r.issues.isEmpty), isTrue);
    });

    test('all rows unsigned, no balances: (c) does not run', () {
      final statement = _accept(
        tableFixture(
          type: StatementType.bank,
          opening: '10,000.00',
          closing: '8,500.00',
          rows: [
            (
              date: '02/05/2026',
              narration: 'RENT',
              amount: '1,000.00',
              balance: null,
            ),
            (
              date: '04/05/2026',
              narration: 'GROCER',
              amount: '500.00',
              balance: null,
            ),
          ],
        ),
      );
      // "Every row is a debit" would reconcile, but no row is marked.
      statement.rows.forEach(_expectAmbiguous);
    });
  });

  test('ordinals on issues are the final chronological ordinals', () {
    final statement = _accept(
      bankFixture(newestFirst: true, withOpening: false),
    );
    final first = statement.rows.first;
    expect(first.ordinal, 0);
    expect(first.date, LocalDate(2026, 4, 2));
    expect(_codes(first), ['ambiguous_direction']);
    expect(first.issues.single.rowOrdinal, 0);
  });
}
