import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../reports/domain/facts.dart';
import '../../reports/domain/flags.dart';
import '../../reports/domain/period.dart';
import '../../reports/domain/spending.dart';
import 'budget.dart';
import 'budget_status.dart';

/// One budgeted top-level category in a month.
final class BudgetLine {
  /// Creates a line.
  BudgetLine({
    required this.categoryId,
    required this.planned,
    required this.actual,
    required this.status,
    required this.usedBp,
  });

  /// The top-level expense category.
  final String categoryId;

  /// The month's planned amount.
  final Money planned;

  /// Net spending on the category and its children (purchases view).
  final Money actual;

  /// [actual] against [planned].
  final BudgetStatus status;

  /// [actual] as basis points of [planned]; null when [planned] is zero.
  final int? usedBp;
}

/// Spending on a top-level category with no budget in the month.
final class UnbudgetedSpend {
  /// Creates an unbudgeted line.
  UnbudgetedSpend({required this.categoryId, required this.actual});

  /// The top-level category, or null for "Uncategorized".
  final String? categoryId;

  /// Net spending on it (purchases view).
  final Money actual;
}

/// A month's budgets beside its actual spending.
final class BudgetMonthView {
  /// Creates the view; [lines] and [unbudgeted] are copied unmodifiable.
  BudgetMonthView({
    required this.month,
    required this.exists,
    required List<BudgetLine> lines,
    required this.planned,
    required this.actual,
    required List<UnbudgetedSpend> unbudgeted,
    required this.unbudgetedActual,
    required this.flags,
  }) : lines = List.unmodifiable(lines),
       unbudgeted = List.unmodifiable(unbudgeted);

  /// The month shown.
  final YearMonth month;

  /// Whether the month has at least one budget row.
  final bool exists;

  /// One line per budget row, by category id.
  final List<BudgetLine> lines;

  /// Sum of the lines' planned amounts.
  final Money planned;

  /// Sum of the lines' actual amounts.
  final Money actual;

  /// Spending without a budget, in spending order, Uncategorized last.
  final List<UnbudgetedSpend> unbudgeted;

  /// Sum of [unbudgeted].
  final Money unbudgetedActual;

  /// The month's report flags.
  final ReportFlags flags;
}

/// Puts [budgets] beside [spending] for [month]; throws [ArgumentError] when
/// either is not exactly that month (or is tag-filtered) or a category repeats.
BudgetMonthView buildBudgetMonth({
  required YearMonth month,
  required List<Budget> budgets,
  required SpendingByCategory spending,
}) {
  if (spending.period != ReportPeriod.month(month)) {
    throw ArgumentError('Spending is not of the budget month');
  }
  if (spending.tagId != null) {
    throw ArgumentError('Spending must not be tag-filtered');
  }
  final byCategory = <String, Budget>{};
  for (final budget in budgets) {
    if (budget.month != month) {
      throw ArgumentError('Budget is not of the budget month');
    }
    if (byCategory.containsKey(budget.categoryId)) {
      throw ArgumentError('Duplicate budget category');
    }
    byCategory[budget.categoryId] = budget;
  }
  final totals = <String, Money>{
    for (final line in spending.lines) ?line.categoryId: line.total,
  };
  final lines = [
    for (final budget in byCategory.values)
      _line(budget, totals[budget.categoryId] ?? Money.zero),
  ]..sort((a, b) => a.categoryId.compareTo(b.categoryId));
  final unbudgeted = [
    for (final line in spending.lines)
      if (line.categoryId == null || !byCategory.containsKey(line.categoryId))
        UnbudgetedSpend(categoryId: line.categoryId, actual: line.total),
  ];
  return BudgetMonthView(
    month: month,
    exists: byCategory.isNotEmpty,
    lines: lines,
    planned: reportSum(lines.map((line) => line.planned)),
    actual: reportSum(lines.map((line) => line.actual)),
    unbudgeted: unbudgeted,
    unbudgetedActual: reportSum(unbudgeted.map((line) => line.actual)),
    flags: spending.flags,
  );
}

BudgetLine _line(Budget budget, Money actual) => BudgetLine(
  categoryId: budget.categoryId,
  planned: budget.planned,
  actual: actual,
  status: budgetStatus(planned: budget.planned, actual: actual),
  usedBp: usedBp(planned: budget.planned, actual: actual),
);
