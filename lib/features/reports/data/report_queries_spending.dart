part of 'report_queries.dart';

/// Spending breakdown queries: by merchant and by tag, same profile filters
/// as the other report queries.
extension SpendingQueries on ReportQueries {
  /// Entries dated inside [period] grouped by merchant, account type, kind and
  /// direction; with [tagId], only the entries carrying that tag.
  Future<List<MerchantFact>> merchantFacts(
    ReportPeriod period, {
    String? tagId,
  }) async {
    const group = 'e.merchant, a.type, e.kind, e.direction';
    final rows = await _select(
      'SELECT e.merchant AS merchant, a.type AS account_type, e.kind AS kind, '
      'e.direction AS direction, SUM(e.amount_paise) AS amount, '
      'COUNT(*) AS n FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? '
      'AND e.date BETWEEN ? AND ? '
      '${tagId == null ? '' : _hasTag}'
      'GROUP BY $group ORDER BY $group',
      [
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(period.from.toIso()),
        Variable.withString(period.to.toIso()),
        if (tagId != null) ...[
          Variable.withString(tagId),
          Variable.withString(defaultProfileId),
        ],
      ],
      withTags: tagId != null,
    );
    return [
      for (final row in rows)
        MerchantFact(
          merchant: row.read<String?>('merchant'),
          accountType: _parse(
            AccountType.values,
            row.read<String>('account_type'),
          ),
          kind: _parse(TransactionKind.values, row.read<String>('kind')),
          direction: _parse(
            EntryDirection.values,
            row.read<String>('direction'),
          ),
          amount: Money(row.read<int>('amount')),
          count: row.read<int>('n'),
        ),
    ];
  }

  /// Entries dated inside [period] grouped by tag, account type, kind and
  /// direction; archived tags are included (history).
  Future<List<TagFact>> tagFacts(ReportPeriod period) async {
    const group = 'et.tag_id, a.type, e.kind, e.direction';
    final rows = await _selectWithTags(
      this,
      'SELECT et.tag_id AS tag_id, a.type AS account_type, e.kind AS kind, '
      'e.direction AS direction, SUM(e.amount_paise) AS amount, '
      'COUNT(*) AS n FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'JOIN entry_tags et ON et.entry_id = e.id '
      'JOIN tags t ON t.id = et.tag_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? AND t.owner_id = ? '
      'AND e.date BETWEEN ? AND ? '
      'GROUP BY $group ORDER BY $group',
      [
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(period.from.toIso()),
        Variable.withString(period.to.toIso()),
      ],
    );
    return [
      for (final row in rows)
        TagFact(
          tagId: row.read<String>('tag_id'),
          accountType: _parse(
            AccountType.values,
            row.read<String>('account_type'),
          ),
          kind: _parse(TransactionKind.values, row.read<String>('kind')),
          direction: _parse(
            EntryDirection.values,
            row.read<String>('direction'),
          ),
          amount: Money(row.read<int>('amount')),
          count: row.read<int>('n'),
        ),
    ];
  }
}

/// Like `_select`, but the result also depends on `entry_tags` and `tags`.
Future<List<QueryRow>> _selectWithTags(
  ReportQueries queries,
  String sql,
  List<Variable> variables,
) async {
  final database = queries.database;
  try {
    return await database
        .customSelect(
          sql,
          variables: variables,
          readsFrom: {
            database.accounts,
            database.ledgerEntries,
            database.entryTags,
            database.tags,
          },
        )
        .get();
  } on SqliteException catch (e) {
    if (e.message.contains('integer overflow')) {
      throw const ReportException(ReportErrorCode.overflow);
    }
    rethrow;
  }
}
