/// Shared fixtures for the monthly review tests (TASK-116).
library;

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/domain/monthly_review.dart';

/// One insight of every kind; amounts end in distinctive digits.
List<Insight> reviewInsights({
  Money? market = const Money(700000),
  Money? other = const Money(-300000),
  int? usedBp = 12501,
  Money foodActual = const Money(1250050),
}) => [
  NetWorthSplitInsight(
    change: const Money(12345600),
    saved: const Money(-500000),
    market: market,
    other: other,
  ),
  SavingsRateInsight(currentBp: 2500, previousAverageBp: 2000),
  BudgetInsight(
    code: InsightCode.budgetOver,
    categoryId: 'cat-food',
    planned: const Money(1000000),
    actual: foodActual,
    usedBp: usedBp,
  ),
  CategoryChangeInsight(
    code: InsightCode.categoryUp,
    categoryId: 'cat-travel',
    current: const Money(400000),
    previousAverage: const Money(300000),
    change: const Money(100000),
    changeBp: 3333,
  ),
  LargeTransactionInsight(
    entryId: 'entry-1',
    date: LocalDate(2025, 3, 14),
    categoryId: 'cat-food',
    merchant: 'Shop',
    amount: const Money(5000000),
    median: const Money(500000),
    timesMedian: 10,
  ),
  NewMerchantInsight(merchant: 'Cafe', amount: const Money(45000), count: 3),
  RecurringChangedInsight(
    scheduleId: 'sch-1',
    scheduleName: 'Rent',
    expected: const Money(2000000),
    actual: const Money(2200000),
  ),
];

MonthlyInsights reviewMonth(
  List<Insight> shown, {
  int hiddenCount = 2,
  ReportFlags? flags,
  YearMonth? month,
}) => MonthlyInsights(
  month: month ?? YearMonth(2025, 3),
  shown: shown,
  hiddenCount: hiddenCount,
  flags: flags ?? ReportFlags.none,
);

const reviewCategoryNames = {'cat-food': 'Food', 'cat-travel': 'Travel'};

// f2 netWorthSplit, f3 savingsRateChange, f4 budgetOver, f5 categoryDown,
// f6 largeTransaction, f7 newMerchant, f8 recurringChanged.
MonthlyReviewRequest reviewRequest({
  Money saved = const Money(-500000),
  int currentBp = 2500,
  int previousAverageBp = 2000,
  Map<String, String> names = const {'cat-food': 'Food'},
}) => buildMonthlyReviewRequest(
  MonthlyInsights(
    month: YearMonth(2025, 3),
    shown: [
      NetWorthSplitInsight(
        change: const Money(12345600),
        saved: saved,
        market: const Money(700050),
        other: null,
      ),
      SavingsRateInsight(
        currentBp: currentBp,
        previousAverageBp: previousAverageBp,
      ),
      BudgetInsight(
        code: InsightCode.budgetOver,
        categoryId: 'cat-food',
        planned: const Money(1000000),
        actual: const Money(1250050),
        usedBp: 12501,
      ),
      CategoryChangeInsight(
        code: InsightCode.categoryDown,
        categoryId: 'cat-travel',
        current: const Money(100000),
        previousAverage: const Money(300000),
        change: const Money(-200000),
        changeBp: -6667,
      ),
      LargeTransactionInsight(
        entryId: 'entry-1',
        date: LocalDate(2025, 3, 14),
        categoryId: 'cat-food',
        merchant: 'Shop',
        amount: const Money(5000000),
        median: const Money(500000),
        timesMedian: 10,
      ),
      NewMerchantInsight(
        merchant: 'Cafe {category}',
        amount: const Money(45000),
        count: 3,
      ),
      RecurringChangedInsight(
        scheduleId: 'sch-1',
        scheduleName: 'Rent',
        expected: const Money(2000000),
        actual: const Money(1800000),
      ),
    ],
    hiddenCount: 0,
    flags: ReportFlags.none,
  ),
  categoryNames: names,
)!;

Map<String, Object?> reviewAnswer({
  Object? summary = 'A steady month.',
  Object? lines,
}) => {
  'summary': summary,
  'lines':
      lines ??
      [
        {'factId': 'f4', 'text': 'You spent {actual} on {category}.'},
      ],
};

Map<String, Object?> reviewLine(String factId, String text) => {
  'factId': factId,
  'text': text,
};
