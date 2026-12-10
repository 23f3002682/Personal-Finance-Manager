part of 'report_queries.dart';

/// Queries of the monthly insight rules (D-067 a), same profile filters as
/// the other report queries.
extension InsightQueries on ReportQueries {
  /// Date of the profile's earliest ledger entry of any kind; null when there
  /// are no entries.
  Future<LocalDate?> firstEntryDate() async {
    final rows = await _select(
      'SELECT MIN(e.date) AS first_date FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ?',
      [
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
      ],
    );
    final first = rows.single.read<String?>('first_date');
    return first == null ? null : LocalDate.parse(first);
  }

  /// Distinct merchants of entries (any kind) dated strictly before [date].
  Future<Set<String>> merchantsBefore(LocalDate date) async {
    final rows = await _select(
      'SELECT DISTINCT e.merchant AS merchant FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? '
      'AND e.merchant IS NOT NULL AND e.date < ? '
      'ORDER BY e.merchant',
      [
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(date.toIso()),
      ],
    );
    return {for (final row in rows) row.read<String>('merchant')};
  }

  /// `expense` entries dated [from]..[to] inclusive, by date then id.
  Future<List<InsightExpense>> expenses(LocalDate from, LocalDate to) async {
    final rows = await _select(
      'SELECT e.id AS id, e.date AS date, e.category_id AS category_id, '
      'e.merchant AS merchant, e.amount_paise AS amount_paise '
      'FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? '
      'AND e.kind = ? AND e.date BETWEEN ? AND ? '
      'ORDER BY e.date, e.id',
      [
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(TransactionKind.expense.name),
        Variable.withString(from.toIso()),
        Variable.withString(to.toIso()),
      ],
    );
    return [
      for (final row in rows)
        InsightExpense(
          entryId: row.read<String>('id'),
          date: LocalDate.parse(row.read<String>('date')),
          categoryId: row.read<String?>('category_id'),
          merchant: row.read<String?>('merchant'),
          amount: Money(row.read<int>('amount_paise')),
        ),
    ];
  }
}
