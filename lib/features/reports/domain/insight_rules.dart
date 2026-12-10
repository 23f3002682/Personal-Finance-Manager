import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../budgets/domain/budget_month.dart';
import '../../budgets/domain/budget_status.dart';
import 'flags.dart';
import 'insight_thresholds.dart';
import 'insights.dart';
import 'networth_change.dart';
import 'period.dart';
import 'report_errors.dart';
import 'spending.dart';
import 'spending_breakdowns.dart';

/// Everything the insight rules read for one month (D-067 a).
final class InsightInputs {
  /// Creates the inputs; the lists and the set are copied unmodifiable. They
  /// are checked by [buildMonthlyInsights], not here.
  InsightInputs({
    required this.month,
    required this.firstEntryMonth,
    required this.spending,
    required List<SpendingByCategory> previousSpending,
    required this.merchants,
    required Set<String> merchantsSeenBefore,
    required List<InsightExpense> expenses,
    required this.budget,
    required this.savingsRateBp,
    required List<int?> previousSavingsRatesBp,
    required this.netWorthChange,
    required List<RecurringDifference> recurring,
    required this.flags,
  }) : previousSpending = List.unmodifiable(previousSpending),
       merchantsSeenBefore = Set.unmodifiable(merchantsSeenBefore),
       expenses = List.unmodifiable(expenses),
       previousSavingsRatesBp = List.unmodifiable(previousSavingsRatesBp),
       recurring = List.unmodifiable(recurring);

  /// The month the insights describe.
  final YearMonth month;

  /// Month of the profile's earliest ledger entry; null = no entries.
  final YearMonth? firstEntryMonth;

  /// Spending of [month] (purchases view, top level).
  final SpendingByCategory spending;

  /// Exactly 3: spending of M−1, M−2, M−3 in that order.
  final List<SpendingByCategory> previousSpending;

  /// Spending of [month] by merchant.
  final MerchantSpending merchants;

  /// Merchants on any entry dated before the month's first day.
  final Set<String> merchantsSeenBefore;

  /// `expense` entries dated M−6.firstDay … M.lastDay.
  final List<InsightExpense> expenses;

  /// The budget month of [month].
  final BudgetMonthView budget;

  /// Savings rate of [month]; null when not available.
  final int? savingsRateBp;

  /// Exactly 3: savings rates of M−1, M−2, M−3.
  final List<int?> previousSavingsRatesBp;

  /// Net-worth change of [month].
  final NetWorthChange netWorthChange;

  /// Matched schedule-months of [month] whose amount differs.
  final List<RecurringDifference> recurring;

  /// The month's flags.
  final ReportFlags flags;
}

/// Builds the ordered, capped insights of [inputs] (design §6.6, D-067 a).
///
/// Throws [ArgumentError] on inputs that do not fit the month, and
/// [ReportException] (overflow) when a figure leaves 64 bits.
MonthlyInsights buildMonthlyInsights(InsightInputs inputs) {
  _check(inputs);
  final month = inputs.month;
  bool hasHistory(int months) {
    final first = inputs.firstEntryMonth;
    return first != null && !first.isAfter(month.addMonths(-months));
  }

  final savings = hasHistory(insightAverageMonths)
      ? _savingsRate(inputs)
      : null;
  final ranked = <Insight>[
    ..._budgets(inputs.budget),
    if (hasHistory(insightAverageMonths)) ..._categories(inputs),
    ..._largeTransactions(inputs),
    if (hasHistory(1)) ..._newMerchants(inputs),
    ..._recurring(inputs.recurring),
  ]..sort(_compareRanked);
  final change = inputs.netWorthChange;
  final all = <Insight>[
    NetWorthSplitInsight(
      change: change.change,
      saved: change.saved,
      market: change.market,
      other: change.other,
    ),
    ?savings,
    ...ranked,
  ];
  final shown = all.take(maxInsightsShown).toList();
  return MonthlyInsights(
    month: month,
    shown: shown,
    hiddenCount: all.length - shown.length,
    flags: inputs.flags,
  );
}

void _check(InsightInputs inputs) {
  final month = inputs.month;
  if (inputs.previousSpending.length != insightAverageMonths ||
      inputs.previousSavingsRatesBp.length != insightAverageMonths) {
    throw ArgumentError('Wrong number of previous months');
  }
  final period = ReportPeriod.month(month);
  if (inputs.spending.period != period ||
      inputs.merchants.period != period ||
      inputs.netWorthChange.period != period) {
    throw ArgumentError('Input is not of the insight month');
  }
  if (inputs.spending.tagId != null || inputs.merchants.tagId != null) {
    throw ArgumentError('Insights cannot use tag-filtered spending');
  }
  for (var i = 0; i < insightAverageMonths; i++) {
    final previous = inputs.previousSpending[i];
    if (previous.period != ReportPeriod.month(month.addMonths(-1 - i)) ||
        previous.tagId != null) {
      throw ArgumentError('Previous spending is not M−1, M−2, M−3 untagged');
    }
  }
  if (inputs.budget.month != month) {
    throw ArgumentError('Budget is not of the insight month');
  }
  final from = month.addMonths(-largeTransactionMedianMonths).firstDay;
  final ids = <String>{};
  for (final expense in inputs.expenses) {
    if (expense.date.isBefore(from) || expense.date.isAfter(month.lastDay)) {
      throw ArgumentError('Expense outside the insight window');
    }
    if (!ids.add(expense.entryId)) {
      throw ArgumentError('Duplicate expense entry');
    }
  }
}

List<Insight> _budgets(BudgetMonthView budget) => [
  if (budget.exists)
    for (final line in budget.lines)
      if (line.status == BudgetStatus.over ||
          line.status == BudgetStatus.warning)
        BudgetInsight(
          code: line.status == BudgetStatus.over
              ? InsightCode.budgetOver
              : InsightCode.budgetNear,
          categoryId: line.categoryId,
          planned: line.planned,
          actual: line.actual,
          usedBp: line.usedBp,
        ),
];

List<Insight> _categories(InsightInputs inputs) {
  Map<String, Money> totals(SpendingByCategory spending) => {
    for (final line in spending.lines) ?line.categoryId: line.total,
  };
  final current = totals(inputs.spending);
  final previous = inputs.previousSpending.map(totals).toList();
  final ids = {...current.keys, for (final p in previous) ...p.keys};
  final result = <Insight>[];
  for (final id in ids) {
    final now = current[id] ?? Money.zero;
    final average = _averageHalfAway([
      for (final p in previous) BigInt.from((p[id] ?? Money.zero).paise),
    ]);
    if (average <= BigInt.zero) continue;
    final change = BigInt.from(now.paise) - average;
    final size = change.abs();
    if (size < BigInt.from(categoryChangeMinPaise) ||
        size * _bpPerWhole < BigInt.from(categoryChangeMinBp) * average) {
      continue;
    }
    // The rank amount is |change|, which must fit in 64 bits too.
    if (!size.isValidInt) _overflow();
    final averageMoney = _money(average);
    result.add(
      CategoryChangeInsight(
        code: change.isNegative
            ? InsightCode.categoryDown
            : InsightCode.categoryUp,
        categoryId: id,
        current: now,
        previousAverage: averageMoney,
        change: _money(change),
        // Never null: the average is positive here.
        changeBp: growthBp(now, averageMoney)!,
      ),
    );
  }
  return result;
}

List<Insight> _newMerchants(InsightInputs inputs) => [
  for (final line in inputs.merchants.lines)
    if (line.merchant case final merchant?)
      if (line.amount >= const Money(newMerchantMinPaise) &&
          !inputs.merchantsSeenBefore.contains(merchant))
        NewMerchantInsight(
          merchant: merchant,
          amount: line.amount,
          count: line.count,
        ),
];

List<Insight> _largeTransactions(InsightInputs inputs) {
  final firstDay = inputs.month.firstDay;
  final samples = <String, List<int>>{};
  for (final expense in inputs.expenses) {
    final categoryId = expense.categoryId;
    if (categoryId == null || !expense.date.isBefore(firstDay)) continue;
    samples.putIfAbsent(categoryId, () => []).add(expense.amount.paise);
  }
  final result = <Insight>[];
  for (final expense in inputs.expenses) {
    final categoryId = expense.categoryId;
    if (categoryId == null ||
        expense.date.isBefore(firstDay) ||
        expense.amount < const Money(largeTransactionMinPaise)) {
      continue;
    }
    final earlier = samples[categoryId] ?? const <int>[];
    if (earlier.length < largeTransactionMinSamples) continue;
    final median = _median(earlier);
    final amount = BigInt.from(expense.amount.paise);
    if (amount < BigInt.from(largeTransactionMedianMultiple) * median) {
      continue;
    }
    result.add(
      LargeTransactionInsight(
        entryId: expense.entryId,
        date: expense.date,
        categoryId: categoryId,
        merchant: expense.merchant,
        amount: expense.amount,
        median: _money(median),
        timesMedian: (amount ~/ median).toInt(),
      ),
    );
  }
  return result;
}

SavingsRateInsight? _savingsRate(InsightInputs inputs) {
  final current = inputs.savingsRateBp;
  final previous = inputs.previousSavingsRatesBp;
  if (current == null || previous.any((rate) => rate == null)) return null;
  final average = _averageHalfAway([
    for (final rate in previous) BigInt.from(rate!),
  ]);
  final change = BigInt.from(current) - average;
  // |change| must fit too: −2^63 fits but its size does not (F15-3).
  if (!average.isValidInt || !change.abs().isValidInt) _overflow();
  if (change.abs() < BigInt.from(savingsRateChangeMinBp)) return null;
  return SavingsRateInsight(
    currentBp: current,
    previousAverageBp: average.toInt(),
  );
}

List<Insight> _recurring(List<RecurringDifference> differences) => [
  for (final d in differences)
    if (d.actual != d.expected)
      RecurringChangedInsight(
        scheduleId: d.scheduleId,
        scheduleName: d.scheduleName,
        expected: d.expected,
        actual: d.actual,
      ),
];

/// Rank amount descending, then code order, then key.
int _compareRanked(Insight a, Insight b) {
  var c = b.rankAmount.compareTo(a.rankAmount);
  if (c != 0) return c;
  c = a.code.index.compareTo(b.code.index);
  return c != 0 ? c : a.sortKey.compareTo(b.sortKey);
}

final _bpPerWhole = BigInt.from(10000);

/// The mean of [values], rounded half away from zero.
BigInt _averageHalfAway(List<BigInt> values) {
  final sum = values.fold(BigInt.zero, (a, b) => a + b);
  final count = BigInt.from(values.length);
  var result = sum ~/ count;
  // `~/` truncates; the remainder carries the sum's sign.
  if (sum.remainder(count).abs() * BigInt.two >= count) {
    result += sum.isNegative ? -BigInt.one : BigInt.one;
  }
  return result;
}

/// Median of positive [amounts]; an even count takes the middle two's mean,
/// rounded half up.
BigInt _median(List<int> amounts) {
  final sorted = [...amounts]..sort();
  final middle = sorted.length ~/ 2;
  if (sorted.length.isOdd) return BigInt.from(sorted[middle]);
  final sum = BigInt.from(sorted[middle - 1]) + BigInt.from(sorted[middle]);
  return (sum + BigInt.one) ~/ BigInt.two;
}

Money _money(BigInt value) {
  if (!value.isValidInt) _overflow();
  return Money(value.toInt());
}

Never _overflow() => throw const ReportException(ReportErrorCode.overflow);
