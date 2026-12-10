import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';

/// The planned monthly amount of one top-level expense category (D-065 a).
final class BudgetTemplate {
  const BudgetTemplate({required this.categoryId, required this.amount});

  final String categoryId;
  final Money amount;

  @override
  bool operator ==(Object other) =>
      other is BudgetTemplate &&
      other.categoryId == categoryId &&
      other.amount == amount;

  @override
  int get hashCode => Object.hash(categoryId, amount);
}

/// One month's planned amount of one top-level expense category (D-065 a).
final class Budget {
  const Budget({
    required this.month,
    required this.categoryId,
    required this.planned,
  });

  final YearMonth month;
  final String categoryId;
  final Money planned;

  @override
  bool operator ==(Object other) =>
      other is Budget &&
      other.month == month &&
      other.categoryId == categoryId &&
      other.planned == planned;

  @override
  int get hashCode => Object.hash(month, categoryId, planned);
}

/// Why a budget write was refused.
enum BudgetProblem {
  categoryNotFound,
  notTopLevelExpense,
  archivedCategory,
  negativeAmount,
}

/// A refused budget write. Carries only its code, never ids or amounts.
final class BudgetException implements Exception {
  const BudgetException(this.problem);

  final BudgetProblem problem;

  @override
  String toString() => 'BudgetException(${problem.name})';
}
