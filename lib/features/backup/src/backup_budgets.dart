part of '../backup_service.dart';

// Restore rules of `budget_templates` and `budgets` (D-065 a, TASK-100). They
// mirror the SQL constraints and `BudgetRepository`.

/// Amounts are never negative, months are `YYYY-MM`, and each key appears once.
void _validateBudgetRow(String table, _Row row, Set<String> keys) {
  switch (table) {
    case 'budget_templates':
      _require((row['amount_paise']! as int) >= 0);
      _require(keys.add(_key(['t', row['category_id']])));
    case 'budgets':
      final month = row['month']! as String;
      _require(_isMonth(month));
      // Mirrors the SQL CHECK: `YearMonth` is years 1–9999, so no year 0000.
      _require(!month.startsWith('0000'));
      _require((row['planned_paise']! as int) >= 0);
      _require(
        keys.add(
          _key(['b', row['owner_id'], row['month'], row['category_id']]),
        ),
      );
  }
}

/// Every budget row names a top-level `expense` category of its own owner.
/// Archived categories are allowed: they keep their history. Dangling ids are
/// already rejected by `PRAGMA foreign_key_check`.
Future<void> _budgetBusinessRules(AppDatabase db) async {
  for (final table in const ['budget_templates', 'budgets']) {
    final broken = await db
        .customSelect(
          'SELECT 1 FROM "$table" b '
          'LEFT JOIN categories c ON c.id = b.category_id '
          'WHERE c.id IS NULL OR c.type != \'expense\' '
          'OR c.parent_id IS NOT NULL OR c.owner_id != b.owner_id LIMIT 1',
        )
        .get();
    _require(broken.isEmpty);
  }
}
