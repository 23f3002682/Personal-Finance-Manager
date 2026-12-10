import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import 'flags.dart';
import 'insight_thresholds.dart';

/// The kinds of monthly insight (design §6.6); the index is the tie-break
/// order after the rank amount.
enum InsightCode {
  netWorthSplit,
  savingsRateChange,
  budgetOver,
  budgetNear,
  categoryUp,
  categoryDown,
  largeTransaction,
  newMerchant,
  recurringChanged,
}

/// One typed, wording-free observation about a finished month (D-067 a).
sealed class Insight {
  const Insight();

  /// What the insight is about.
  InsightCode get code;

  /// Never negative; orders the insights after the two pinned ones.
  Money get rankAmount;

  /// Last tie-breaker: category id, merchant, entry id or schedule id; '' for
  /// the pinned codes.
  String get sortKey;
}

/// The month's change in net worth split into saved, market and other.
final class NetWorthSplitInsight extends Insight {
  /// Creates the split; a null [market] or [other] means unknown, never 0.
  const NetWorthSplitInsight({
    required this.change,
    required this.saved,
    required this.market,
    required this.other,
  });

  /// Closing − opening net worth.
  final Money change;

  /// Saved, from the Income & Expenditure statement.
  final Money saved;

  /// Market movement of holdings; null when unknown.
  final Money? market;

  /// Everything else; null when unknown.
  final Money? other;

  @override
  InsightCode get code => InsightCode.netWorthSplit;

  @override
  Money get rankAmount => Money.zero;

  @override
  String get sortKey => '';
}

/// The month's savings rate against the average of the previous months.
final class SavingsRateInsight extends Insight {
  /// Creates the insight; [changeBp] is `currentBp − previousAverageBp`.
  SavingsRateInsight({required this.currentBp, required this.previousAverageBp})
    : changeBp = currentBp - previousAverageBp;

  /// This month's rate in basis points.
  final int currentBp;

  /// Average rate of the previous months in basis points.
  final int previousAverageBp;

  /// [currentBp] − [previousAverageBp].
  final int changeBp;

  @override
  InsightCode get code => InsightCode.savingsRateChange;

  @override
  Money get rankAmount => Money.zero;

  @override
  String get sortKey => '';
}

/// A budgeted category over its plan or near it.
final class BudgetInsight extends Insight {
  /// Creates the insight; throws [ArgumentError] on a blank [categoryId] or a
  /// [code] other than `budgetOver` or `budgetNear`.
  BudgetInsight({
    required this.code,
    required this.categoryId,
    required this.planned,
    required this.actual,
    required this.usedBp,
  }) {
    if (code != InsightCode.budgetOver && code != InsightCode.budgetNear) {
      throw ArgumentError('Not a budget insight code');
    }
    _requireNonblank(categoryId, 'categoryId');
  }

  @override
  final InsightCode code;

  /// The top-level category.
  final String categoryId;

  /// The month's plan.
  final Money planned;

  /// The month's spending on it.
  final Money actual;

  /// [actual] as basis points of [planned]; null when the plan is zero.
  final int? usedBp;

  @override
  Money get rankAmount =>
      code == InsightCode.budgetOver ? actual - planned : actual;

  @override
  String get sortKey => categoryId;
}

/// A top-level category's spending well above or below its recent average.
final class CategoryChangeInsight extends Insight {
  /// Creates the insight; throws [ArgumentError] on a blank [categoryId] or a
  /// [code] other than `categoryUp` or `categoryDown`.
  CategoryChangeInsight({
    required this.code,
    required this.categoryId,
    required this.current,
    required this.previousAverage,
    required this.change,
    required this.changeBp,
  }) {
    if (code != InsightCode.categoryUp && code != InsightCode.categoryDown) {
      throw ArgumentError('Not a category insight code');
    }
    _requireNonblank(categoryId, 'categoryId');
  }

  @override
  final InsightCode code;

  /// The top-level category.
  final String categoryId;

  /// This month's spending on it.
  final Money current;

  /// Average spending of the previous months.
  final Money previousAverage;

  /// [current] − [previousAverage].
  final Money change;

  /// [change] in basis points of [previousAverage].
  final int changeBp;

  @override
  Money get rankAmount => change.abs();

  @override
  String get sortKey => categoryId;
}

/// One expense much larger than its category's recent median.
final class LargeTransactionInsight extends Insight {
  /// Creates the insight; throws [ArgumentError] on a blank id or merchant.
  LargeTransactionInsight({
    required this.entryId,
    required this.date,
    required this.categoryId,
    required this.merchant,
    required this.amount,
    required this.median,
    required this.timesMedian,
  }) {
    _requireNonblank(entryId, 'entryId');
    _requireNonblank(categoryId, 'categoryId');
    if (merchant != null) _requireNonblank(merchant!, 'merchant');
  }

  /// The ledger entry.
  final String entryId;

  /// Its date.
  final LocalDate date;

  /// Its (leaf) category.
  final String categoryId;

  /// Its merchant, if any.
  final String? merchant;

  /// Its amount.
  final Money amount;

  /// Median of the category's earlier expenses.
  final Money median;

  /// [amount] ÷ [median], truncated.
  final int timesMedian;

  @override
  InsightCode get code => InsightCode.largeTransaction;

  @override
  Money get rankAmount => amount;

  @override
  String get sortKey => entryId;
}

/// A merchant first seen this month.
final class NewMerchantInsight extends Insight {
  /// Creates the insight; throws [ArgumentError] on a blank [merchant].
  NewMerchantInsight({
    required this.merchant,
    required this.amount,
    required this.count,
  }) {
    _requireNonblank(merchant, 'merchant');
  }

  /// The merchant text.
  final String merchant;

  /// Net spending there this month.
  final Money amount;

  /// Entries that count for spending.
  final int count;

  @override
  InsightCode get code => InsightCode.newMerchant;

  @override
  Money get rankAmount => amount;

  @override
  String get sortKey => merchant;
}

/// A recurring payment matched with a different amount than scheduled.
final class RecurringChangedInsight extends Insight {
  /// Creates the insight; [difference] is `actual − expected`. Throws
  /// [ArgumentError] on a blank id or name.
  RecurringChangedInsight({
    required this.scheduleId,
    required this.scheduleName,
    required this.expected,
    required this.actual,
  }) : difference = actual - expected {
    _requireNonblank(scheduleId, 'scheduleId');
    _requireNonblank(scheduleName, 'scheduleName');
  }

  /// The schedule.
  final String scheduleId;

  /// Its name.
  final String scheduleName;

  /// The scheduled amount.
  final Money expected;

  /// The matched entry's amount.
  final Money actual;

  /// [actual] − [expected].
  final Money difference;

  @override
  InsightCode get code => InsightCode.recurringChanged;

  @override
  Money get rankAmount => difference.abs();

  @override
  String get sortKey => scheduleId;
}

/// One expense entry the large-transaction rule reads.
final class InsightExpense {
  /// Creates an expense; throws [ArgumentError] on a blank id, category or
  /// merchant, or a non-positive [amount].
  InsightExpense({
    required this.entryId,
    required this.date,
    required this.categoryId,
    required this.merchant,
    required this.amount,
  }) {
    _requireNonblank(entryId, 'entryId');
    if (categoryId != null) _requireNonblank(categoryId!, 'categoryId');
    if (merchant != null) _requireNonblank(merchant!, 'merchant');
    if (!amount.isPositive) throw ArgumentError('amount must be positive');
  }

  /// The ledger entry.
  final String entryId;

  /// Its date.
  final LocalDate date;

  /// Its category; null when uncategorised.
  final String? categoryId;

  /// Its merchant, if any.
  final String? merchant;

  /// Its amount (always positive).
  final Money amount;
}

/// A matched schedule-month whose amount differs from the schedule.
final class RecurringDifference {
  /// Creates a difference; throws [ArgumentError] on a blank id or name or a
  /// non-positive amount.
  RecurringDifference({
    required this.scheduleId,
    required this.scheduleName,
    required this.expected,
    required this.actual,
  }) {
    _requireNonblank(scheduleId, 'scheduleId');
    _requireNonblank(scheduleName, 'scheduleName');
    if (!expected.isPositive) throw ArgumentError('expected must be positive');
    if (!actual.isPositive) throw ArgumentError('actual must be positive');
  }

  /// The schedule.
  final String scheduleId;

  /// Its name.
  final String scheduleName;

  /// The scheduled amount.
  final Money expected;

  /// The matched entry's amount.
  final Money actual;
}

/// The insights of one finished month, in display order.
final class MonthlyInsights {
  /// Creates the result; [shown] is copied unmodifiable. Throws
  /// [ArgumentError] when [hiddenCount] is negative or [shown] is longer than
  /// [maxInsightsShown].
  MonthlyInsights({
    required this.month,
    required List<Insight> shown,
    required this.hiddenCount,
    required this.flags,
  }) : shown = List.unmodifiable(shown) {
    if (hiddenCount < 0) {
      throw ArgumentError('hiddenCount must not be negative');
    }
    if (this.shown.length > maxInsightsShown) {
      throw ArgumentError('Too many insights shown');
    }
  }

  /// The month the insights describe.
  final YearMonth month;

  /// At most [maxInsightsShown] insights, in display order.
  final List<Insight> shown;

  /// Insights found but not shown.
  final int hiddenCount;

  /// The month's own flags (D-067 a).
  final ReportFlags flags;
}

void _requireNonblank(String value, String name) {
  if (value.trim().isEmpty) throw ArgumentError('$name must not be blank');
}
