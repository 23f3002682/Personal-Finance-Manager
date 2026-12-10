import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/domain/budget_month.dart';
import 'package:expense_manager/features/budgets/domain/budget_status.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insight_rules.dart';
import 'package:expense_manager/features/reports/domain/insight_thresholds.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:flutter_test/flutter_test.dart';

import 'insight_fixtures.dart';

BudgetLine _near(String id, int actual) => BudgetLine(
  categoryId: id,
  planned: Money(actual + 1),
  actual: Money(actual),
  status: BudgetStatus.warning,
  usedBp: 9999,
);

String _describe(Insight i) => '${i.code.name}:${i.sortKey}';

void main() {
  test('11 qualifying insights → 8 shown, 3 hidden, pinned two first', () {
    final result = buildMonthlyInsights(
      inputsOf(
        savingsRateBp: 100,
        previousRates: [5000, 5000, 5000],
        merchants: {
          'M1': (110000, 1),
          'M2': (120000, 1),
          'M3': (130000, 1),
          'M4': (140000, 1),
          'M5': (150000, 1),
          'M6': (160000, 1),
          'M7': (170000, 1),
          'M8': (180000, 1),
          'M9': (190000, 1),
        },
      ),
    );
    expect(result.shown, hasLength(maxInsightsShown));
    expect(result.hiddenCount, 3);
    expect(result.shown.map(_describe), [
      'netWorthSplit:',
      'savingsRateChange:',
      'newMerchant:M9',
      'newMerchant:M8',
      'newMerchant:M7',
      'newMerchant:M6',
      'newMerchant:M5',
      'newMerchant:M4',
    ]);
  });

  test('the savings insight is pinned above larger rank amounts', () {
    final result = buildMonthlyInsights(
      inputsOf(
        savingsRateBp: 100,
        previousRates: [5000, 5000, 5000],
        merchants: {'Big': (900000000, 1)},
      ),
    );
    expect(result.shown.map(_describe), [
      'netWorthSplit:',
      'savingsRateChange:',
      'newMerchant:Big',
    ]);
  });

  test('equal rank amounts are ordered by code, then sortKey', () {
    final ranked = rankedOf(
      inputsOf(
        // budgetNear (code 3) with key 'z' beats categoryUp (code 4) with 'a'.
        budget: budgetOf(insightMonth, [
          _near('z', 500000),
          _near('y', 500000),
        ]),
        spending: {'a': 1000000},
        previous: [
          {'a': 500000},
          {'a': 500000},
          {'a': 500000},
        ],
        merchants: {'B': (500000, 1), 'A': (500000, 1)},
        recurring: [
          RecurringDifference(
            scheduleId: 'r',
            scheduleName: 'Rent',
            expected: const Money(100000),
            actual: const Money(600000),
          ),
        ],
      ),
    );
    expect(ranked.map(_describe), [
      'budgetNear:y',
      'budgetNear:z',
      'categoryUp:a',
      'newMerchant:A',
      'newMerchant:B',
      'recurringChanged:r',
    ]);
  });

  test('a larger rank amount wins over code order', () {
    final ranked = rankedOf(
      inputsOf(
        budget: budgetOf(insightMonth, [_near('food', 100000)]),
        merchants: {'Shop': (100001, 1)},
      ),
    );
    expect(ranked.map(_describe), ['newMerchant:Shop', 'budgetNear:food']);
  });

  group('type validation → ArgumentError', () {
    test('blank ids, names and merchants', () {
      expect(
        () => BudgetInsight(
          code: InsightCode.budgetOver,
          categoryId: ' ',
          planned: Money.zero,
          actual: Money.zero,
          usedBp: null,
        ),
        throwsArgumentError,
      );
      expect(
        () => NewMerchantInsight(merchant: '', amount: Money.zero, count: 1),
        throwsArgumentError,
      );
      expect(
        () => RecurringChangedInsight(
          scheduleId: 's',
          scheduleName: ' ',
          expected: const Money(1),
          actual: const Money(2),
        ),
        throwsArgumentError,
      );
      expect(
        () => expenseOf(' ', LocalDate(2024, 4, 1), 1),
        throwsArgumentError,
      );
      expect(
        () => expenseOf('x', LocalDate(2024, 4, 1), 1, merchant: ''),
        throwsArgumentError,
      );
      expect(
        () => LargeTransactionInsight(
          entryId: 'e',
          date: LocalDate(2024, 4, 1),
          categoryId: 'food',
          merchant: ' ',
          amount: const Money(1),
          median: const Money(1),
          timesMedian: 1,
        ),
        throwsArgumentError,
      );
    });

    test('budget and category insights reject other codes', () {
      expect(
        () => BudgetInsight(
          code: InsightCode.categoryUp,
          categoryId: 'food',
          planned: Money.zero,
          actual: Money.zero,
          usedBp: null,
        ),
        throwsArgumentError,
      );
      expect(
        () => CategoryChangeInsight(
          code: InsightCode.budgetOver,
          categoryId: 'food',
          current: Money.zero,
          previousAverage: const Money(1),
          change: const Money(-1),
          changeBp: -10000,
        ),
        throwsArgumentError,
      );
    });

    test('non-positive amounts', () {
      expect(
        () => expenseOf('x', LocalDate(2024, 4, 1), 0),
        throwsArgumentError,
      );
      for (final (expected, actual) in [(0, 1), (1, 0), (-1, 1)]) {
        expect(
          () => RecurringDifference(
            scheduleId: 's',
            scheduleName: 'n',
            expected: Money(expected),
            actual: Money(actual),
          ),
          throwsArgumentError,
        );
      }
    });

    test('MonthlyInsights: negative hidden count, too many shown', () {
      final split = netWorthOf(insightMonth);
      final one = NetWorthSplitInsight(
        change: split.change,
        saved: split.saved,
        market: split.market,
        other: split.other,
      );
      expect(
        () => MonthlyInsights(
          month: insightMonth,
          shown: [one],
          hiddenCount: -1,
          flags: ReportFlags.none,
        ),
        throwsArgumentError,
      );
      expect(
        () => MonthlyInsights(
          month: insightMonth,
          shown: List.filled(maxInsightsShown + 1, one),
          hiddenCount: 0,
          flags: ReportFlags.none,
        ),
        throwsArgumentError,
      );
      final ok = MonthlyInsights(
        month: insightMonth,
        shown: [one],
        hiddenCount: 0,
        flags: ReportFlags.none,
      );
      expect(() => ok.shown.add(one), throwsUnsupportedError);
    });
  });
}
