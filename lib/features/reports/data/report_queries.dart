import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import '../domain/balances.dart';
import '../domain/cash_flow.dart';
import '../domain/facts.dart';
import '../domain/insights.dart';
import '../domain/period.dart';
import '../domain/report_errors.dart';
import '../domain/spending_breakdowns.dart';

part 'report_queries_insights.dart';
part 'report_queries_spending.dart';

/// The only report SQL: grouped ledger facts, period balances and movement
/// legs in transit, all for the default profile (D-061 (1)).
final class ReportQueries {
  /// Creates the queries over [database].
  ReportQueries(this.database);

  /// The ledger database.
  final AppDatabase database;

  /// Runs [action] in one transaction so several reads see one state.
  Future<T> snapshot<T>(Future<T> Function() action) =>
      database.transaction(action);

  /// Ledger entries dated inside [period], grouped into facts; with [tagId],
  /// only the entries carrying that tag (an unknown tag matches nothing).
  Future<FactSet> facts(ReportPeriod period, {String? tagId}) async {
    final rows = await _select(
      'SELECT $_factColumns FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? '
      'AND e.date BETWEEN ? AND ? '
      '${tagId == null ? '' : _hasTag}'
      'GROUP BY $_factGroup ORDER BY $_factGroup',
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
    return FactSet(period: period, facts: rows.map(_fact));
  }

  /// Every account's balance before and at the end of [period], archived and
  /// not-yet-open accounts included, sorted by account id.
  Future<List<PeriodBalance>> balances(ReportPeriod period) async {
    const signed =
        "CASE e.direction WHEN 'credit' THEN e.amount_paise "
        'ELSE -e.amount_paise END';
    final rows = await _select(
      'SELECT a.id AS account_id, a.type AS account_type, '
      'a.opening_date AS opening_date, a.opening_paise AS opening_paise, '
      'COALESCE(SUM(CASE WHEN e.date < ? THEN $signed END), 0) AS before_from, '
      'COALESCE(SUM($signed), 0) AS up_to_to '
      'FROM accounts a LEFT JOIN ledger_entries e '
      'ON e.account_id = a.id AND e.owner_id = ? AND e.date <= ? '
      'WHERE a.owner_id = ? '
      'GROUP BY a.id ORDER BY a.id',
      [
        Variable.withString(period.from.toIso()),
        Variable.withString(defaultProfileId),
        Variable.withString(period.to.toIso()),
        Variable.withString(defaultProfileId),
      ],
    );
    return [for (final row in rows) _balance(row, period)];
  }

  /// Transfer and card-payment legs dated inside [period] whose other leg is
  /// dated outside it, grouped like [facts].
  Future<FactSet> movementsInTransit(ReportPeriod period) async {
    final from = Variable.withString(period.from.toIso());
    final to = Variable.withString(period.to.toIso());
    final rows = await _select(
      'SELECT $_factColumns FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? '
      'AND e.date BETWEEN ? AND ? '
      'AND e.kind IN (?, ?) '
      'AND EXISTS (SELECT 1 FROM ledger_entries o '
      'WHERE o.link_group_id = e.link_group_id AND o.id != e.id '
      'AND o.owner_id = ? AND (o.date < ? OR o.date > ?)) '
      'GROUP BY $_factGroup ORDER BY $_factGroup',
      [
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        from,
        to,
        Variable.withString(TransactionKind.transfer.name),
        Variable.withString(TransactionKind.cardPayment.name),
        Variable.withString(defaultProfileId),
        from,
        to,
      ],
    );
    return FactSet(period: period, facts: rows.map(_fact));
  }

  /// `transfer` legs dated inside [period] on cash accounts, each joined to
  /// its link's other leg; a leg without another leg is not returned.
  Future<List<CashTransferLeg>> cashTransferLegs(ReportPeriod period) async {
    final from = Variable.withString(period.from.toIso());
    final to = Variable.withString(period.to.toIso());
    final cashTypes = [
      for (final type in AccountType.values.where(isCashAccount))
        Variable.withString(type.name),
    ];
    const group =
        'e.account_id, a.type, e.direction, oa.type, outside, '
        'substr(e.date, 1, 7)';
    final rows = await _select(
      'SELECT e.account_id AS account_id, a.type AS account_type, '
      'e.direction AS direction, oa.type AS counterpart_type, '
      'CASE WHEN o.date < ? OR o.date > ? THEN 1 ELSE 0 END AS outside, '
      'substr(e.date, 1, 7) AS month, '
      'SUM(e.amount_paise) AS amount, COUNT(*) AS n '
      'FROM ledger_entries e '
      'JOIN accounts a ON a.id = e.account_id '
      'JOIN ledger_entries o ON o.link_group_id = e.link_group_id '
      'AND o.id != e.id AND o.owner_id = ? '
      'JOIN accounts oa ON oa.id = o.account_id '
      'WHERE e.owner_id = ? AND a.owner_id = ? AND oa.owner_id = ? '
      'AND e.date BETWEEN ? AND ? AND e.kind = ? '
      'AND a.type IN (${List.filled(cashTypes.length, '?').join(', ')}) '
      'GROUP BY $group ORDER BY $group',
      [
        from,
        to,
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        Variable.withString(defaultProfileId),
        from,
        to,
        Variable.withString(TransactionKind.transfer.name),
        ...cashTypes,
      ],
    );
    return [for (final row in rows) _cashLeg(row)];
  }

  Future<List<QueryRow>> _select(
    String sql,
    List<Variable> variables, {
    bool withTags = false,
  }) async {
    try {
      return await database
          .customSelect(
            sql,
            variables: variables,
            readsFrom: {
              database.accounts,
              database.ledgerEntries,
              if (withTags) ...[database.entryTags, database.tags],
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
}

const _hasTag =
    'AND EXISTS (SELECT 1 FROM entry_tags et '
    'JOIN tags t ON t.id = et.tag_id '
    'WHERE et.entry_id = e.id AND et.tag_id = ? AND t.owner_id = ?) ';

const _factGroup =
    'e.account_id, a.type, e.kind, e.direction, e.category_id, '
    'e.income_source_id, substr(e.date, 1, 7)';

const _factColumns =
    'e.account_id AS account_id, a.type AS account_type, e.kind AS kind, '
    'e.direction AS direction, e.category_id AS category_id, '
    'e.income_source_id AS income_source_id, '
    'substr(e.date, 1, 7) AS month, '
    'SUM(e.amount_paise) AS amount, COUNT(*) AS n';

LedgerFact _fact(QueryRow row) => LedgerFact(
  accountId: row.read<String>('account_id'),
  accountType: _parse(AccountType.values, row.read<String>('account_type')),
  kind: _parse(TransactionKind.values, row.read<String>('kind')),
  direction: _parse(EntryDirection.values, row.read<String>('direction')),
  categoryId: row.read<String?>('category_id'),
  incomeSourceId: row.read<String?>('income_source_id'),
  month: YearMonth.parse(row.read<String>('month')),
  amount: Money(row.read<int>('amount')),
  count: row.read<int>('n'),
);

CashTransferLeg _cashLeg(QueryRow row) => CashTransferLeg(
  accountId: row.read<String>('account_id'),
  accountType: _parse(AccountType.values, row.read<String>('account_type')),
  direction: _parse(EntryDirection.values, row.read<String>('direction')),
  counterpartType: _parse(
    AccountType.values,
    row.read<String>('counterpart_type'),
  ),
  counterpartOutside: row.read<int>('outside') == 1,
  month: YearMonth.parse(row.read<String>('month')),
  amount: Money(row.read<int>('amount')),
  count: row.read<int>('n'),
);

PeriodBalance _balance(QueryRow row, ReportPeriod period) {
  final openingDate = LocalDate.parse(row.read<String>('opening_date'));
  final configured = Money(row.read<int>('opening_paise'));
  Money withConfigured(LocalDate date, String column) => reportSum([
    if (!openingDate.isAfter(date)) configured,
    Money(row.read<int>(column)),
  ]);
  return PeriodBalance(
    accountId: row.read<String>('account_id'),
    accountType: _parse(AccountType.values, row.read<String>('account_type')),
    openingDate: openingDate,
    configuredOpening: configured,
    opening: withConfigured(period.from, 'before_from'),
    closing: withConfigured(period.to, 'up_to_to'),
  );
}

T _parse<T extends Enum>(List<T> values, String name) {
  try {
    return values.byName(name);
  } on ArgumentError {
    throw StateError('Invalid report row');
  }
}
