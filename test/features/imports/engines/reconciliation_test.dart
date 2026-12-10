import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'engine_fixtures.dart';

const _maximum = 9223372036854775807;
const _minimum = -9223372036854775808;

void main() {
  group('bank reconciliation', () {
    test(
      'opening + credits - debits, declared totals, and every checkpoint',
      () {
        final result = reconcileStatement(
          statement(
            rows: [
              parsedRow(balance: 900),
              parsedRow(
                ordinal: 1,
                amount: 300,
                direction: EntryDirection.credit,
                date: '2026-09-11',
              ),
              parsedRow(
                ordinal: 2,
                amount: 200,
                balance: 1000,
                date: '2026-09-12',
              ),
            ],
            closing: 1000,
            debits: 300,
            credits: 300,
          ),
        );
        expect(result.status, ReconciliationStatus.reconciled);
        expect(result.isReconciled, isTrue);
        expect(result.expectedClosing, const Money(1000));
        expect(result.issues, isEmpty);
      },
    );

    test(
      'negative bank balances and an empty fully covered period are valid',
      () {
        final result = reconcileStatement(
          statement(
            opening: -1000,
            closing: -1100,
            rows: [parsedRow(balance: -1100)],
          ),
        );
        expect(result.isReconciled, isTrue);
        expect(
          reconcileStatement(statement(opening: 0, closing: 0)).isReconciled,
          isTrue,
        );
      },
    );

    test('closing mismatch is not hidden by agreeing running balances', () {
      final result = reconcileStatement(
        statement(rows: [parsedRow(balance: 900)], closing: 899),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(result.expectedClosing, const Money(900));
      expect(_codes(result), contains('closing_mismatch'));
    });

    for (final debit in [true, false]) {
      test('detects declared ${debit ? 'debit' : 'credit'} total mismatch', () {
        final result = reconcileStatement(
          statement(
            rows: [parsedRow()],
            debits: debit ? 99 : 100,
            credits: debit ? 0 : 1,
          ),
        );
        expect(result.status, ReconciliationStatus.mismatch);
        expect(
          _codes(result),
          contains('${debit ? 'debit' : 'credit'}_total_mismatch'),
        );
      });
      test(
        'negative declared ${debit ? 'debit' : 'credit'} total is invalid',
        () {
          final result = reconcileStatement(
            statement(
              rows: [parsedRow()],
              debits: debit ? -1 : null,
              credits: debit ? null : -1,
            ),
          );
          expect(result.status, ReconciliationStatus.mismatch);
          expect(
            _codes(result),
            contains('invalid_${debit ? 'debit' : 'credit'}_total'),
          );
        },
      );
    }

    test('locates an intermediate mismatch even when closing is correct', () {
      final result = reconcileStatement(
        statement(
          rows: [parsedRow(balance: 899), parsedRow(ordinal: 1, balance: 800)],
          closing: 800,
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(
        result.issues
            .where((i) => i.code == 'running_balance_mismatch')
            .map((i) => i.rowOrdinal),
        [0, 1],
      );
    });

    test(
      'checks the first supplied running balance across rows without one',
      () {
        final result = reconcileStatement(
          statement(
            rows: [parsedRow(), parsedRow(ordinal: 1, balance: 799)],
            closing: 800,
          ),
        );
        expect(
          result.issues
              .singleWhere((i) => i.code == 'running_balance_mismatch')
              .rowOrdinal,
          1,
        );
      },
    );

    test(
      'missing opening cannot be inferred from the first running balance',
      () {
        final result = reconcileStatement(
          statement(
            opening: null,
            rows: [
              parsedRow(balance: 900),
              parsedRow(ordinal: 1, balance: 800),
            ],
            closing: 800,
          ),
        );
        expect(result.status, ReconciliationStatus.incomplete);
        expect(result.expectedClosing, isNull);
        expect(
          _codes(result),
          containsAll(['missing_opening', 'missing_running_baseline']),
        );
        expect(_codes(result), isNot(contains('running_balance_mismatch')));
      },
    );

    test('later running balances still checked without an opening', () {
      final result = reconcileStatement(
        statement(
          opening: null,
          rows: [parsedRow(balance: 900), parsedRow(ordinal: 1, balance: 799)],
          closing: 799,
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(
        result.issues
            .singleWhere((i) => i.code == 'running_balance_mismatch')
            .rowOrdinal,
        1,
      );
    });

    test('every required metadata omission stays incomplete', () {
      for (final input in [
        statement(opening: null, rows: [parsedRow(balance: 900)]),
        statement(closing: null, rows: [parsedRow(balance: 900)]),
        statement(start: null, rows: [parsedRow(balance: 900)]),
        statement(end: null, rows: [parsedRow(balance: 900)]),
        statement(start: null, end: null, rows: [parsedRow(balance: 900)]),
      ]) {
        expect(
          reconcileStatement(input).status,
          ReconciliationStatus.incomplete,
        );
      }
    });

    test('checks reversed periods and rows on either side of the period', () {
      final reversed = reconcileStatement(
        statement(start: '2026-09-30', end: '2026-09-01', rows: [parsedRow()]),
      );
      expect(reversed.status, ReconciliationStatus.mismatch);
      expect(_codes(reversed), contains('invalid_period'));
      for (final date in ['2026-08-31', '2026-10-01']) {
        final result = reconcileStatement(
          statement(rows: [parsedRow(date: date)]),
        );
        expect(result.status, ReconciliationStatus.reconciled);
        final outside = result.issues.singleWhere(
          (i) => i.code == 'outside_period',
        );
        expect(outside.rowOrdinal, 0);
        expect(outside.blocking, isFalse);
      }
    });

    test('period boundaries inclusive; transaction gaps are not invented', () {
      expect(
        reconcileStatement(
          statement(
            rows: [
              parsedRow(date: '2026-09-01'),
              parsedRow(ordinal: 1, date: '2026-09-30'),
            ],
            closing: 800,
          ),
        ).isReconciled,
        isTrue,
      );
    });

    test('nonconsecutive ordinals and descending dates are flagged', () {
      final result = reconcileStatement(
        statement(
          rows: [
            parsedRow(ordinal: 1, date: '2026-09-11'),
            parsedRow(ordinal: 2, date: '2026-09-10'),
          ],
          closing: 800,
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(_codes(result), containsAll(['row_order', 'date_order']));
    });

    test('running checks use chronological dates and locate supplied row', () {
      final result = reconcileStatement(
        statement(
          rows: [
            parsedRow(date: '2026-09-11', balance: 800),
            parsedRow(ordinal: 1, date: '2026-09-10', balance: 900),
          ],
          closing: 800,
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(
        _codes(result),
        containsAll([
          'date_order',
          'running_balance_mismatch',
          'running_closing_mismatch',
        ]),
      );
      expect(
        result.issues
            .where((i) => i.code == 'running_balance_mismatch')
            .map((i) => i.rowOrdinal),
        [0, 1],
      );
    });

    test(
      'missing row fields stay incomplete, not zero or fabricated dates',
      () {
        for (final row in [
          parsedRow(date: null),
          parsedRow(amount: null),
          parsedRow(direction: null),
        ]) {
          expect(
            reconcileStatement(statement(rows: [row])).status,
            ReconciliationStatus.incomplete,
          );
        }
      },
    );

    test('zero and negative amounts mismatch safely', () {
      for (final amount in [0, -100, _minimum]) {
        final result = reconcileStatement(
          statement(rows: [parsedRow(amount: amount)]),
        );
        expect(result.status, ReconciliationStatus.mismatch);
        expect(result.expectedClosing, isNull);
        expect(_codes(result), contains('invalid_amount'));
      }
    });

    test('blocking parser issues propagate and row location is attached', () {
      final result = reconcileStatement(
        statement(
          rows: [
            parsedRow(issues: [const ImportIssue('bad_cell', 'Unreadable')]),
          ],
          issues: [const ImportIssue('partial', 'Partial extraction')],
        ),
      );
      expect(result.status, ReconciliationStatus.incomplete);
      expect(
        result.issues.singleWhere((i) => i.code == 'bad_cell').rowOrdinal,
        0,
      );
      expect(_codes(result), contains('partial'));
    });

    test('nonblocking extraction notes do not prevent reconciliation', () {
      final result = reconcileStatement(
        statement(
          rows: [
            parsedRow(
              issues: [const ImportIssue('note', 'Note', blocking: false)],
            ),
          ],
        ),
      );
      expect(result.isReconciled, isTrue);
      expect(result.issues.single.blocking, isFalse);
      expect(() => result.issues.clear(), throwsUnsupportedError);
    });

    test('blocking contradictory_metadata sets mismatch while invalid_metadata stays incomplete', () {
      final contradictory = reconcileStatement(
        statement(
          rows: [parsedRow()],
          issues: const [
            ImportIssue(
              'contradictory_metadata',
              'Explicit and printed closingBalance disagree.',
            ),
          ],
        ),
      );
      expect(contradictory.status, ReconciliationStatus.mismatch);

      final invalidMeta = reconcileStatement(
        statement(
          rows: [parsedRow()],
          issues: const [
            ImportIssue(
              'invalid_metadata',
              'Printed closingBalance value is invalid.',
            ),
          ],
        ),
      );
      expect(invalidMeta.status, ReconciliationStatus.incomplete);
    });
  });

  group('credit card outstanding is positive', () {
    test('previous + purchases/charges - payments/refunds = closing', () {
      final result = reconcileStatement(
        statement(
          type: StatementType.creditCard,
          opening: 1000,
          closing: 1100,
          debits: 500,
          credits: 400,
          rows: [
            parsedRow(amount: 500, balance: 1500),
            parsedRow(
              ordinal: 1,
              amount: 300,
              direction: EntryDirection.credit,
              balance: 1200,
            ),
            parsedRow(
              ordinal: 2,
              amount: 100,
              direction: EntryDirection.credit,
              balance: 1100,
            ),
          ],
        ),
      );
      expect(result.isReconciled, isTrue);
      expect(result.expectedClosing, const Money(1100));
    });

    test('overpayments can yield signed negative outstanding', () {
      final result = reconcileStatement(
        statement(
          type: StatementType.creditCard,
          opening: 0,
          closing: -100,
          rows: [parsedRow(direction: EntryDirection.credit, balance: -100)],
        ),
      );
      expect(result.isReconciled, isTrue);
    });

    test('rejects the bank sign convention for card rows and closing', () {
      final result = reconcileStatement(
        statement(
          type: StatementType.creditCard,
          closing: 900,
          rows: [parsedRow(balance: 900)],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(result.expectedClosing, const Money(1100));
      expect(
        _codes(result),
        containsAll(['closing_mismatch', 'running_balance_mismatch']),
      );
    });

    test('card declared totals mismatch and missing coverage handled too', () {
      final result = reconcileStatement(
        statement(
          type: StatementType.creditCard,
          opening: null,
          start: null,
          rows: [parsedRow()],
          debits: 101,
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(
        _codes(result),
        containsAll([
          'missing_opening',
          'missing_period',
          'debit_total_mismatch',
        ]),
      );
    });
  });

  group('exact bounded output, unbounded sums', () {
    test('BigInt sums avoid overflow even before credits cancel debits', () {
      final result = reconcileStatement(
        statement(
          opening: 0,
          closing: 0,
          rows: [
            parsedRow(amount: _maximum),
            parsedRow(ordinal: 1, amount: _maximum),
            parsedRow(
              ordinal: 2,
              amount: _maximum,
              direction: EntryDirection.credit,
            ),
            parsedRow(
              ordinal: 3,
              amount: _maximum,
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      expect(result.isReconciled, isTrue);
      expect(result.expectedClosing, Money.zero);
    });

    test('unrepresentable final balances fail safely in either direction', () {
      for (final input in [
        statement(
          opening: _maximum,
          closing: 0,
          rows: [parsedRow(direction: EntryDirection.credit)],
        ),
        statement(opening: _minimum, closing: 0, rows: [parsedRow()]),
        statement(
          type: StatementType.creditCard,
          opening: _maximum,
          closing: 0,
          rows: [parsedRow()],
        ),
      ]) {
        final result = reconcileStatement(input);
        expect(result.status, ReconciliationStatus.mismatch);
        expect(result.expectedClosing, isNull);
        expect(_codes(result), contains('closing_overflow'));
      }
    });

    test('unrepresentable checkpoint cannot wrap to supplied balance', () {
      final result = reconcileStatement(
        statement(
          opening: _maximum,
          closing: _maximum,
          rows: [
            parsedRow(direction: EntryDirection.credit, balance: _minimum),
            parsedRow(ordinal: 1),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(_codes(result), contains('running_overflow'));
    });
  });

  group('real-statement zero rows', () {
    test('zero rows are excluded from totals and do not trigger missing_amount_direction', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          debits: 100,
          credits: 0,
          rows: [
            _zeroRow(ordinal: 0, date: '2026-09-09'),
            parsedRow(ordinal: 1, date: '2026-09-10', amount: 100),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.expectedClosing, const Money(900));
      expect(_codes(result), ['zero_amount']);
      expect(result.issues.single.blocking, isFalse);
      expect(result.issues.single.rowOrdinal, 0);
    });

    test('zero rows keep the running balance baseline across preceding and following rows', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 700,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-09-05',
              amount: 100,
              balance: 900,
            ),
            _zeroRow(ordinal: 1, date: '2026-09-06'),
            parsedRow(
              ordinal: 2,
              date: '2026-09-07',
              amount: 200,
              balance: 700,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.expectedClosing, const Money(700));
      expect(_codes(result), ['zero_amount']);
    });

    test('zero row with a matching running balance reconciles', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          rows: [
            parsedRow(ordinal: 0, date: '2026-09-05', amount: 100),
            _zeroRow(ordinal: 1, date: '2026-09-06', balance: 900),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(_codes(result), ['zero_amount']);
    });

    test(
      'zero row with a wrong running balance reports running_balance_mismatch',
      () {
        final result = reconcileStatement(
          statement(
            opening: 1000,
            closing: 900,
            rows: [
              parsedRow(ordinal: 0, date: '2026-09-05', amount: 100),
              _zeroRow(ordinal: 1, date: '2026-09-06', balance: 905),
            ],
          ),
        );
        expect(result.status, ReconciliationStatus.mismatch);
        final mismatch = result.issues.singleWhere(
          (i) => i.code == 'running_balance_mismatch',
        );
        expect(mismatch.rowOrdinal, 1);
        expect(mismatch.blocking, isTrue);
      },
    );

    test('zero row with a missing date or blocking issue still resets running baseline', () {
      final missingDate = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          rows: [
            _zeroRow(ordinal: 0, date: null),
            parsedRow(
              ordinal: 1,
              date: '2026-09-10',
              amount: 100,
              balance: 900,
            ),
          ],
        ),
      );
      expect(missingDate.status, ReconciliationStatus.incomplete);
      expect(
        _codes(missingDate),
        containsAll(['missing_date', 'missing_running_baseline']),
      );

      final blockingIssue = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          rows: [
            _zeroRow(
              ordinal: 0,
              date: '2026-09-05',
              extraIssues: [
                const ImportIssue('invalid_balance', 'Bad balance'),
              ],
            ),
            parsedRow(
              ordinal: 1,
              date: '2026-09-10',
              amount: 100,
              balance: 900,
            ),
          ],
        ),
      );
      expect(blockingIssue.status, ReconciliationStatus.incomplete);
      expect(_codes(blockingIssue), contains('missing_running_baseline'));
    });

    test('balance_only row with matching balance reconciles cleanly', () {
      final result = reconcileStatement(
        statement(
          opening: 5000000,
          closing: 4874950,
          debits: 125050,
          credits: 0,
          rows: [
            _balanceOnlyRow(ordinal: 0, date: '2026-09-01', balance: 5000000),
            parsedRow(
              ordinal: 1,
              date: '2026-09-05',
              amount: 125050,
              balance: 4874950,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.expectedClosing, const Money(4874950));
      expect(_codes(result), ['balance_only']);
      expect(result.issues.single.blocking, isFalse);
      expect(result.issues.single.rowOrdinal, 0);
    });

    test('balance_only row whose balance breaks the chain reports running_balance_mismatch', () {
      final result = reconcileStatement(
        statement(
          opening: 5000000,
          closing: 4874950,
          rows: [
            _balanceOnlyRow(ordinal: 0, date: '2026-09-01', balance: 5000500),
            parsedRow(
              ordinal: 1,
              date: '2026-09-05',
              amount: 125050,
              balance: 4874950,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      final mismatches = result.issues
          .where((i) => i.code == 'running_balance_mismatch')
          .toList();
      expect(mismatches.map((i) => i.rowOrdinal), [0, 1]);
      expect(mismatches.every((i) => i.blocking), isTrue);
    });

    test(
      'balance_only row with missing date still resets running baseline',
      () {
        final result = reconcileStatement(
          statement(
            opening: 5000000,
            closing: 4900000,
            rows: [
              _balanceOnlyRow(ordinal: 0, date: null, balance: 5000000),
              parsedRow(
                ordinal: 1,
                date: '2026-09-05',
                amount: 100000,
                balance: 4900000,
              ),
            ],
          ),
        );
        expect(result.status, ReconciliationStatus.incomplete);
        expect(
          _codes(result),
          containsAll(['missing_date', 'missing_running_baseline']),
        );
      },
    );
  });

  group('real-statement ordering, periods and empty months', () {
    test('posting order 03->01->02 with posting-order balances reconciles with date_order warnings', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 750,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-09-03',
              amount: 100,
              balance: 900,
            ),
            parsedRow(
              ordinal: 1,
              date: '2026-09-01',
              amount: 200,
              balance: 700,
            ),
            parsedRow(
              ordinal: 2,
              date: '2026-09-02',
              amount: 50,
              direction: EntryDirection.credit,
              balance: 750,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.expectedClosing, const Money(750));
      expect(result.issues, hasLength(1));
      expect(result.issues.single.code, 'date_order');
      expect(result.issues.single.rowOrdinal, 1);
      expect(result.issues.single.blocking, isFalse);
    });

    test('posting order 03->01->02 with date-order-only balances fails with running_balance_mismatch', () {
      // Date order (01:-200 -> 800, 02:+50 -> 850, 03:-100 -> 750) disagrees
      // with statement posting order (03 -> 01 -> 02).
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 750,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-09-03',
              amount: 100,
              balance: 750,
            ),
            parsedRow(
              ordinal: 1,
              date: '2026-09-01',
              amount: 200,
              balance: 800,
            ),
            parsedRow(
              ordinal: 2,
              date: '2026-09-02',
              amount: 50,
              direction: EntryDirection.credit,
              balance: 850,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(
        result.issues
            .where((i) => i.code == 'running_balance_mismatch')
            .map((i) => i.rowOrdinal),
        [0, 1],
      );
      expect(
        result.issues.singleWhere((i) => i.code == 'date_order').blocking,
        isTrue,
      );
    });

    test('date_order becomes non-blocking warning when closing reconciles and balances agree', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 800,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-09-12',
              amount: 100,
              balance: 900,
            ),
            parsedRow(
              ordinal: 1,
              date: '2026-09-10',
              amount: 100,
              balance: 800,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.issues.single.code, 'date_order');
      expect(result.issues.single.rowOrdinal, 1);
      expect(result.issues.single.blocking, isFalse);
    });

    test('outside_period becomes non-blocking warning when closing reconciles and balances agree', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-08-30',
              amount: 100,
              balance: 900,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.issues.single.code, 'outside_period');
      expect(result.issues.single.rowOrdinal, 0);
      expect(result.issues.single.blocking, isFalse);
    });

    test('date_order stays mismatch when closing is missing', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: null,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-09-12',
              amount: 100,
              balance: 900,
            ),
            parsedRow(
              ordinal: 1,
              date: '2026-09-10',
              amount: 100,
              balance: 800,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      final dateOrder = result.issues.singleWhere(
        (i) => i.code == 'date_order',
      );
      expect(dateOrder.blocking, isTrue);
      expect(dateOrder.rowOrdinal, 1);
    });

    test('outside_period stays mismatch when closing is missing', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: null,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-08-30',
              amount: 100,
              balance: 900,
            ),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      final outside = result.issues.singleWhere(
        (i) => i.code == 'outside_period',
      );
      expect(outside.blocking, isTrue);
      expect(outside.rowOrdinal, 0);
    });

    test(
      'date_order and outside_period stay mismatch when closing mismatches',
      () {
        final result = reconcileStatement(
          statement(
            opening: 1000,
            closing: 801,
            rows: [
              parsedRow(
                ordinal: 0,
                date: '2026-09-12',
                amount: 100,
                balance: 900,
              ),
              parsedRow(
                ordinal: 1,
                date: '2026-08-30',
                amount: 100,
                balance: 800,
              ),
            ],
          ),
        );
        expect(result.status, ReconciliationStatus.mismatch);
        expect(_codes(result), contains('closing_mismatch'));
        expect(
          result.issues.singleWhere((i) => i.code == 'date_order').blocking,
          isTrue,
        );
        expect(
          result.issues.singleWhere((i) => i.code == 'outside_period').blocking,
          isTrue,
        );
      },
    );

    test('date_order and outside_period stay mismatch when a declared total mismatches', () {
      final debitMismatch = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          debits: 201,
          credits: 100,
          rows: [
            parsedRow(ordinal: 0, date: '2026-09-12', amount: 200),
            parsedRow(
              ordinal: 1,
              date: '2026-08-30',
              amount: 100,
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      expect(debitMismatch.status, ReconciliationStatus.mismatch);
      expect(_codes(debitMismatch), contains('debit_total_mismatch'));
      expect(
        debitMismatch.issues
            .singleWhere((i) => i.code == 'date_order')
            .blocking,
        isTrue,
      );
      expect(
        debitMismatch.issues
            .singleWhere((i) => i.code == 'outside_period')
            .blocking,
        isTrue,
      );

      final creditMismatch = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          debits: 200,
          credits: 99,
          rows: [
            parsedRow(ordinal: 0, date: '2026-09-12', amount: 200),
            parsedRow(
              ordinal: 1,
              date: '2026-08-30',
              amount: 100,
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      expect(creditMismatch.status, ReconciliationStatus.mismatch);
      expect(_codes(creditMismatch), contains('credit_total_mismatch'));
      expect(
        creditMismatch.issues
            .singleWhere((i) => i.code == 'date_order')
            .blocking,
        isTrue,
      );
      expect(
        creditMismatch.issues
            .singleWhere((i) => i.code == 'outside_period')
            .blocking,
        isTrue,
      );
    });

    test('date_order and outside_period stay mismatch when opening is missing or running balance mismatches', () {
      final noOpening = reconcileStatement(
        statement(
          opening: null,
          closing: 900,
          rows: [parsedRow(ordinal: 0, date: '2026-08-30', amount: 100)],
        ),
      );
      expect(noOpening.status, ReconciliationStatus.mismatch);
      expect(
        noOpening.issues
            .singleWhere((i) => i.code == 'outside_period')
            .blocking,
        isTrue,
      );

      final badRunning = reconcileStatement(
        statement(
          opening: 1000,
          closing: 800,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2026-09-12',
              amount: 100,
              balance: 950,
            ),
            parsedRow(
              ordinal: 1,
              date: '2026-09-10',
              amount: 100,
              balance: 800,
            ),
          ],
        ),
      );
      expect(badRunning.status, ReconciliationStatus.mismatch);
      expect(
        badRunning.issues.singleWhere((i) => i.code == 'date_order').blocking,
        isTrue,
      );
    });

    test('date_order becomes non-blocking warning without escalating missing_period to mismatch', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 800,
          start: null,
          end: null,
          rows: [
            parsedRow(ordinal: 0, date: '2026-09-12', amount: 100),
            parsedRow(ordinal: 1, date: '2026-09-10', amount: 100),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.incomplete);
      expect(
        result.issues.singleWhere((i) => i.code == 'date_order').blocking,
        isFalse,
      );
    });

    test('card statement with grouped out-of-order rows and no running balances reconciles with warnings', () {
      final result = reconcileStatement(
        statement(
          type: StatementType.creditCard,
          opening: 1000,
          closing: 1550,
          debits: 950,
          credits: 400,
          rows: [
            // Primary cardholder group
            parsedRow(ordinal: 0, date: '2026-09-18', amount: 500),
            parsedRow(
              ordinal: 1,
              date: '2026-09-05',
              amount: 400,
              direction: EntryDirection.credit,
            ),
            // Add-on cardholder group restarts chronological dates
            parsedRow(ordinal: 2, date: '2026-09-02', amount: 250),
            parsedRow(ordinal: 3, date: '2026-09-20', amount: 200),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.expectedClosing, const Money(1550));
      final dateOrder = result.issues
          .where((i) => i.code == 'date_order')
          .toList();
      expect(dateOrder.map((i) => i.rowOrdinal), [1, 2]);
      expect(dateOrder.every((i) => !i.blocking), isTrue);
    });

    test('empty statement with no_rows, valid period and opening == closing reconciles with empty_statement', () {
      for (final bal in [0, 1000, -500]) {
        final result = reconcileStatement(
          statement(
            opening: bal,
            closing: bal,
            rows: const [],
            issues: const [
              ImportIssue('no_rows', 'No transaction rows were found.'),
            ],
          ),
        );
        expect(result.status, ReconciliationStatus.reconciled);
        expect(result.expectedClosing, Money(bal));
        expect(result.issues, hasLength(1));
        expect(result.issues.single.code, 'empty_statement');
        expect(result.issues.single.message, 'No transactions in this period.');
        expect(result.issues.single.blocking, isFalse);
      }
    });

    test('empty statement with no_rows and opening != closing stays mismatch with no_rows', () {
      final result = reconcileStatement(
        statement(
          opening: 1000,
          closing: 900,
          rows: const [],
          issues: const [
            ImportIssue('no_rows', 'No transaction rows were found.'),
          ],
        ),
      );
      expect(result.status, ReconciliationStatus.mismatch);
      expect(
        _codes(result),
        containsAll([
          'no_rows',
          'closing_mismatch',
          'running_closing_mismatch',
        ]),
      );
      expect(_codes(result), isNot(contains('empty_statement')));
      expect(
        result.issues.singleWhere((i) => i.code == 'no_rows').blocking,
        isTrue,
      );
    });

    test('empty statement with no_rows and missing metadata or invalid period keeps no_rows', () {
      final missingPeriod = reconcileStatement(
        statement(
          opening: 1000,
          closing: 1000,
          start: null,
          end: null,
          rows: const [],
          issues: const [
            ImportIssue('no_rows', 'No transaction rows were found.'),
          ],
        ),
      );
      expect(missingPeriod.status, ReconciliationStatus.incomplete);
      expect(_codes(missingPeriod), containsAll(['no_rows', 'missing_period']));
      expect(_codes(missingPeriod), isNot(contains('empty_statement')));

      final missingClosing = reconcileStatement(
        statement(
          opening: 1000,
          closing: null,
          rows: const [],
          issues: const [
            ImportIssue('no_rows', 'No transaction rows were found.'),
          ],
        ),
      );
      expect(missingClosing.status, ReconciliationStatus.incomplete);
      expect(
        _codes(missingClosing),
        containsAll(['no_rows', 'missing_closing']),
      );

      final reversedPeriod = reconcileStatement(
        statement(
          opening: 1000,
          closing: 1000,
          start: '2026-09-30',
          end: '2026-09-01',
          rows: const [],
          issues: const [
            ImportIssue('no_rows', 'No transaction rows were found.'),
          ],
        ),
      );
      expect(reversedPeriod.status, ReconciliationStatus.mismatch);
      expect(
        _codes(reversedPeriod),
        containsAll(['no_rows', 'invalid_period']),
      );
    });

    test('FY boundary 2025-03-25 to 2025-04-24 with late-posted 2025-03-20 row reconciles with outside_period warning', () {
      final reconciled = reconcileStatement(
        statement(
          start: '2025-03-25',
          end: '2025-04-24',
          opening: 5000,
          closing: 4700,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2025-03-20',
              amount: 100,
              balance: 4900,
            ),
            parsedRow(
              ordinal: 1,
              date: '2025-03-31',
              amount: 100,
              balance: 4800,
            ),
            parsedRow(
              ordinal: 2,
              date: '2025-04-01',
              amount: 100,
              balance: 4700,
            ),
          ],
        ),
      );
      expect(reconciled.status, ReconciliationStatus.reconciled);
      expect(reconciled.issues, hasLength(1));
      expect(reconciled.issues.single.code, 'outside_period');
      expect(reconciled.issues.single.rowOrdinal, 0);
      expect(reconciled.issues.single.blocking, isFalse);

      final mismatched = reconcileStatement(
        statement(
          start: '2025-03-25',
          end: '2025-04-24',
          opening: 5000,
          closing: 4699,
          rows: [
            parsedRow(
              ordinal: 0,
              date: '2025-03-20',
              amount: 100,
              balance: 4900,
            ),
            parsedRow(
              ordinal: 1,
              date: '2025-03-31',
              amount: 100,
              balance: 4800,
            ),
            parsedRow(
              ordinal: 2,
              date: '2025-04-01',
              amount: 100,
              balance: 4700,
            ),
          ],
        ),
      );
      expect(mismatched.status, ReconciliationStatus.mismatch);
      expect(
        mismatched.issues
            .singleWhere((i) => i.code == 'outside_period')
            .blocking,
        isTrue,
      );
    });
  });
}

ParsedRow _zeroRow({
  required int ordinal,
  required String? date,
  int? balance,
  List<ImportIssue> extraIssues = const [],
}) => ParsedRow(
  ordinal: ordinal,
  date: date == null ? null : parsedRow(date: date).date,
  amount: null,
  direction: null,
  narration: 'Zero info row',
  runningBalance: balance == null ? null : Money(balance),
  issues: [
    ImportIssue(
      'zero_amount',
      'Zero-amount information row.',
      rowOrdinal: ordinal,
      blocking: false,
    ),
    ...extraIssues,
  ],
);

ParsedRow _balanceOnlyRow({
  required int ordinal,
  required String? date,
  required int balance,
}) => ParsedRow(
  ordinal: ordinal,
  date: date == null ? null : parsedRow(date: date).date,
  amount: null,
  direction: null,
  narration: 'OPENING BALANCE',
  runningBalance: Money(balance),
  issues: [
    ImportIssue(
      'balance_only',
      'Balance-only information row.',
      rowOrdinal: ordinal,
      blocking: false,
    ),
  ],
);

List<String> _codes(ReconciliationResult result) =>
    result.issues.map((issue) => issue.code).toList();
