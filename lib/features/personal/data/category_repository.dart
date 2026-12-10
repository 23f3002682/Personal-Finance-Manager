import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../domain/models.dart';
import 'change_log_writer.dart';
import 'default_categories.dart';

/// Expense/income categories: two-level tree, immutable type, India defaults.
final class CategoryRepository {
  CategoryRepository({
    required this.database,
    required this.clock,
    required this.ids,
  });

  final AppDatabase database;
  final Clock clock;
  final IdGenerator ids;

  Future<List<Category>> categories({bool includeArchived = true}) async {
    final query = database.select(database.categories)
      ..orderBy([(t) => OrderingTerm.asc(t.name)]);
    if (!includeArchived) query.where((t) => t.archived.equals(false));
    return (await query.get())
        .map(
          (r) => Category(
            id: r.id,
            name: r.name,
            archived: r.archived,
            type: CategoryType.values.byName(r.type),
            parentId: r.parentId,
          ),
        )
        .toList();
  }

  /// Inserts the default categories in list order (parents first). Existing
  /// rows, including user renames, are left untouched.
  Future<void> seedCategories() => database.transaction(() async {
    for (final entry in defaultCategories) {
      await database
          .into(database.categories)
          .insert(
            CategoriesCompanion.insert(
              id: entry.id,
              name: entry.name,
              type: Value(entry.type.name),
              parentId: Value(entry.parentId),
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
  });

  Future<Category> createCategory(
    String name, {
    CategoryType type = CategoryType.expense,
    String? parentId,
  }) => database.transaction(() async {
    final category = Category(
      id: ids.newId(),
      name: name.trim(),
      type: type,
      parentId: parentId,
    );
    if (parentId != null) await _requireValidParent(parentId, type);
    await database
        .into(database.categories)
        .insert(
          CategoriesCompanion.insert(
            id: category.id,
            name: category.name,
            type: Value(type.name),
            parentId: Value(parentId),
          ),
        );
    return category;
  });

  /// Category type is immutable: changing it would silently re-file history.
  Future<void> editCategory({
    required String id,
    required String name,
    required bool archived,
    required String? parentId,
  }) => database.transaction(() async {
    if (name.trim().isEmpty) throw ArgumentError('Category name is required.');
    final old = await (database.select(
      database.categories,
    )..where((t) => t.id.equals(id))).getSingle();
    if (parentId != null) {
      if (parentId == id) throw ArgumentError(_invalidParent);
      final hasChildren =
          await (database.select(database.categories)
                ..where((t) => t.parentId.equals(id))
                ..limit(1))
              .get();
      if (hasChildren.isNotEmpty) throw ArgumentError(_invalidParent);
      // Budgets are for top-level categories only (D-065 a).
      final hasBudgets = await database
          .customSelect(
            'SELECT 1 FROM budget_templates WHERE category_id = ?1 '
            'UNION ALL SELECT 1 FROM budgets WHERE category_id = ?1 LIMIT 1',
            variables: [Variable.withString(id)],
            readsFrom: {database.budgetTemplates, database.budgets},
          )
          .get();
      if (hasBudgets.isNotEmpty) throw ArgumentError('Category has budgets.');
      // An unchanged parent may have been archived since; the child stays editable.
      await _requireValidParent(
        parentId,
        CategoryType.values.byName(old.type),
        allowArchived: parentId == old.parentId,
      );
    }
    await writeChangeLog(
      database,
      clock: clock,
      ids: ids,
      entityType: 'category',
      entityId: id,
      action: 'edit',
      previous: old.toJson(),
    );
    await (database.update(
      database.categories,
    )..where((t) => t.id.equals(id))).write(
      CategoriesCompanion(
        name: Value(name.trim()),
        archived: Value(archived),
        parentId: Value(parentId),
      ),
    );
  });

  static const _invalidParent = 'Invalid parent category.';

  /// A parent must exist, be top level and of the same type (two levels only).
  Future<void> _requireValidParent(
    String parentId,
    CategoryType type, {
    bool allowArchived = false,
  }) async {
    final parent = await (database.select(
      database.categories,
    )..where((t) => t.id.equals(parentId))).getSingleOrNull();
    if (parent == null ||
        (parent.archived && !allowArchived) ||
        parent.parentId != null ||
        parent.type != type.name) {
      throw ArgumentError(_invalidParent);
    }
  }
}
