import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/domain/budget_status.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = Money(0x7FFFFFFFFFFFFFFF);

BudgetStatus _status(int planned, int actual) =>
    budgetStatus(planned: Money(planned), actual: Money(actual));

int? _bp(int planned, int actual) =>
    usedBp(planned: Money(planned), actual: Money(actual));

void main() {
  test('the warning threshold is 80 percent', () {
    expect(budgetWarningPercent, 80);
  });

  group('planned 10000', () {
    for (final (actual, status, bp) in [
      (7999, BudgetStatus.ok, 7999),
      (8000, BudgetStatus.warning, 8000),
      (9999, BudgetStatus.warning, 9999),
      (10000, BudgetStatus.over, 10000),
      (10001, BudgetStatus.over, 10001),
      (0, BudgetStatus.ok, 0),
      (-1, BudgetStatus.none, -1),
    ]) {
      test('actual $actual is ${status.name}, usedBp $bp', () {
        expect(_status(10000, actual), status);
        expect(_bp(10000, actual), bp);
      });
    }
  });

  test('rupee scale: 7,999 of 10,000 rupees is ok, 8,000 is warning', () {
    expect(_status(1000000, 799900), BudgetStatus.ok);
    expect(_status(1000000, 800000), BudgetStatus.warning);
    expect(_bp(1000000, 799900), 7999);
    expect(_bp(1000000, 800000), 8000);
  });

  group('zero plan', () {
    test('any spending is over, usedBp null', () {
      expect(_status(0, 1), BudgetStatus.over);
      expect(_bp(0, 1), isNull);
    });

    test('no spending is none', () {
      expect(_status(0, 0), BudgetStatus.none);
      expect(_bp(0, 0), isNull);
    });

    test('net refunds are none', () {
      expect(_status(0, -500), BudgetStatus.none);
      expect(_bp(0, -500), isNull);
    });
  });

  test('net refunds are none whatever the plan', () {
    expect(_status(1, -1), BudgetStatus.none);
    expect(_status(10000, -20000), BudgetStatus.none);
  });

  group('usedBp rounds half away from zero', () {
    test('1 of 3 is 3333', () => expect(_bp(3, 1), 3333));
    test('2 of 3 is 6667', () => expect(_bp(3, 2), 6667));
    test('1 of 20000 is 0.5 → 1', () => expect(_bp(20000, 1), 1));
    test('-1 of 20000 is -0.5 → -1', () => expect(_bp(20000, -1), -1));
    test('-2 of 3 is -6667', () => expect(_bp(3, -2), -6667));
    test('1 of 30000 is 0.33 → 0', () => expect(_bp(30000, 1), 0));
  });

  group('large values', () {
    test('Money max of Money max is over, 10000, no overflow', () {
      expect(budgetStatus(planned: _max, actual: _max), BudgetStatus.over);
      expect(usedBp(planned: _max, actual: _max), 10000);
    });

    test('just under Money max is warning, not over', () {
      expect(
        budgetStatus(planned: _max, actual: _max - const Money(1)),
        BudgetStatus.warning,
      );
    });

    test('Money max of 1 overflows with a code only', () {
      expect(
        () => usedBp(planned: const Money(1), actual: _max),
        throwsA(
          isA<ReportException>()
              .having((e) => e.code, 'code', ReportErrorCode.overflow)
              .having((e) => e.toString(), 'text', 'ReportException(overflow)'),
        ),
      );
      expect(
        budgetStatus(planned: const Money(1), actual: _max),
        BudgetStatus.over,
      );
    });
  });

  test('a negative plan throws ArgumentError without the amount', () {
    final notAmount = isA<ArgumentError>().having(
      (e) => e.toString(),
      'text',
      isNot(contains('12345')),
    );
    expect(() => _status(-12345, 0), throwsA(notAmount));
    expect(() => _bp(-12345, 0), throwsA(notAmount));
    expect(() => _status(-1, -1), throwsArgumentError);
  });
}
