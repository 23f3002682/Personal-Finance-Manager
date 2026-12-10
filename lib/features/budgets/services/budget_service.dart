import '../../../core/dates/local_date.dart';
import '../../personal/data/category_repository.dart';
import '../../reports/domain/period.dart';
import '../../reports/services/spending_service.dart';
import '../data/budget_repository.dart';
import '../domain/budget_month.dart';

/// A month's budgets against its actual spending (D-065 b, c); all three
/// dependencies use the same database.
final class BudgetService {
  /// Creates the service.
  BudgetService({
    required BudgetRepository budgets,
    required SpendingService spending,
    required CategoryRepository categories,
  }) : _budgets = budgets,
       _spending = spending,
       _categories = categories;

  final BudgetRepository _budgets;
  final SpendingService _spending;
  final CategoryRepository _categories;

  /// Copies the template into [month] without changing existing rows and
  /// returns how many rows were added. The only method here that writes:
  /// call it only from an explicit user action (opening the month's budget
  /// screen, or the monthly close), never from a read path or a provider build.
  Future<int> ensureMonth(YearMonth month) => _budgets.copyTemplateInto(month);

  /// The budgets and spending of [month], read in one snapshot; never writes.
  /// Throws [StateError] on a budget row whose category is missing or not
  /// top level.
  Future<BudgetMonthView> month(YearMonth month) =>
      _budgets.database.transaction(() async {
        final rows = await _budgets.month(month);
        final categories = await _categories.categories();
        final spending = await _spending.byCategory(ReportPeriod.month(month));
        final parentOf = {
          for (final category in categories) category.id: category.parentId,
        };
        for (final row in rows) {
          if (!parentOf.containsKey(row.categoryId) ||
              parentOf[row.categoryId] != null) {
            throw StateError('Invalid budget row');
          }
        }
        return buildBudgetMonth(
          month: month,
          budgets: rows,
          spending: spending,
        );
      });
}
