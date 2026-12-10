/// Synthetic budget template and month rows (TASK-100). Invented amounts only.
///
/// Deterministic: months run from 2021-04. Covers a zero plan (`other`), a
/// hand edit (`food` in 2024-02) and an archived category's template and
/// history (`syn-cat-archived`, 2021-04 … 2021-12). Rows omit `owner_id`.
({List<Map<String, Object?>> templates, List<Map<String, Object?>> budgets})
syntheticBudgets({required int months}) {
  const amounts = {
    'food': 1500000,
    'groceries': 800000,
    'transport': 500000,
    'other': 0,
  };
  const archivedId = 'syn-cat-archived';
  const archivedPaise = 100000;

  final templates = <Map<String, Object?>>[
    for (final entry in amounts.entries)
      {'category_id': entry.key, 'amount_paise': entry.value},
    {'category_id': archivedId, 'amount_paise': archivedPaise},
  ];

  final budgets = <Map<String, Object?>>[];
  for (var m = 0; m < months; m++) {
    final index = 2021 * 12 + 3 + m; // April 2021, zero-based month.
    final year = index ~/ 12;
    final month = '$year-${(index % 12 + 1).toString().padLeft(2, '0')}';
    for (final entry in amounts.entries) {
      final handEdit = entry.key == 'food' && month == '2024-02';
      budgets.add({
        'month': month,
        'category_id': entry.key,
        'planned_paise': handEdit ? 2000000 : entry.value,
      });
    }
    if (month.compareTo('2021-12') <= 0) {
      budgets.add({
        'month': month,
        'category_id': archivedId,
        'planned_paise': archivedPaise,
      });
    }
  }
  return (templates: templates, budgets: budgets);
}
