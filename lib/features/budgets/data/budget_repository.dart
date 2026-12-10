import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../domain/budget.dart';

/// Budget template and month rows of the default profile (D-013, D-065 a, b).
final class BudgetRepository {
  BudgetRepository(this.database);

  final AppDatabase database;

  /// The template rows, ordered by category id.
  Future<List<BudgetTemplate>> templates() async {
    final query = database.select(database.budgetTemplates)
      ..where((t) => t.ownerId.equals(defaultProfileId))
      ..orderBy([(t) => OrderingTerm.asc(t.categoryId)]);
    return [
      for (final row in await query.get())
        BudgetTemplate(
          categoryId: row.categoryId,
          amount: Money(row.amountPaise),
        ),
    ];
  }

  /// Sets the template amount of a top-level expense category.
  Future<void> setTemplate(String categoryId, Money amount) =>
      database.transaction(() async {
        await _check(categoryId, amount);
        await database
            .into(database.budgetTemplates)
            .insert(
              BudgetTemplatesCompanion.insert(
                categoryId: categoryId,
                amountPaise: amount.paise,
              ),
              onConflict: DoUpdate(
                (_) =>
                    BudgetTemplatesCompanion(amountPaise: Value(amount.paise)),
              ),
            );
      });

  /// Removes a template row; month rows are never touched. Absent → no-op.
  Future<void> removeTemplate(String categoryId) async {
    await (database.delete(database.budgetTemplates)..where(
          (t) =>
              t.categoryId.equals(categoryId) &
              t.ownerId.equals(defaultProfileId),
        ))
        .go();
  }

  /// The planned rows of [month], ordered by category id.
  Future<List<Budget>> month(YearMonth month) async {
    final query = database.select(database.budgets)
      ..where(
        (t) =>
            t.ownerId.equals(defaultProfileId) & t.month.equals(month.toIso()),
      )
      ..orderBy([(t) => OrderingTerm.asc(t.categoryId)]);
    return [
      for (final row in await query.get())
        Budget(
          month: month,
          categoryId: row.categoryId,
          planned: Money(row.plannedPaise),
        ),
    ];
  }

  /// Sets one month's planned amount (the hand edit), copied or not.
  Future<void> setPlanned(YearMonth month, String categoryId, Money planned) =>
      database.transaction(() async {
        await _check(categoryId, planned);
        await database
            .into(database.budgets)
            .insert(
              BudgetsCompanion.insert(
                month: month.toIso(),
                categoryId: categoryId,
                plannedPaise: planned.paise,
              ),
              onConflict: DoUpdate(
                (_) => BudgetsCompanion(plannedPaise: Value(planned.paise)),
              ),
            );
      });

  /// Copies the template rows of non-archived categories into [month] without
  /// changing existing rows; returns how many rows were inserted.
  Future<int> copyTemplateInto(YearMonth month) => database.transaction(
    () => database.customUpdate(
      'INSERT OR IGNORE INTO budgets '
      '(owner_id, month, category_id, planned_paise) '
      'SELECT t.owner_id, ?1, t.category_id, t.amount_paise '
      'FROM budget_templates t JOIN categories c ON c.id = t.category_id '
      'WHERE t.owner_id = ?2 AND c.archived = 0',
      variables: [
        Variable.withString(month.toIso()),
        Variable.withString(defaultProfileId),
      ],
      updates: {database.budgets},
      updateKind: UpdateKind.insert,
    ),
  );

  /// The amount is not negative and the category is a non-archived top-level
  /// expense category of the default profile, checked in that order.
  Future<void> _check(String categoryId, Money amount) async {
    if (amount.isNegative) {
      throw const BudgetException(BudgetProblem.negativeAmount);
    }
    final category =
        await (database.select(database.categories)..where(
              (t) =>
                  t.id.equals(categoryId) & t.ownerId.equals(defaultProfileId),
            ))
            .getSingleOrNull();
    if (category == null) {
      throw const BudgetException(BudgetProblem.categoryNotFound);
    }
    if (category.type != 'expense' || category.parentId != null) {
      throw const BudgetException(BudgetProblem.notTopLevelExpense);
    }
    if (category.archived) {
      throw const BudgetException(BudgetProblem.archivedCategory);
    }
  }
}
