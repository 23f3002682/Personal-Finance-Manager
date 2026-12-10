import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/data/imported_ledger_writer.dart';
import '../../personal/data/ledger_validator.dart' show ledgerEntryFromRow;
import '../../personal/domain/models.dart';
import '../data/investment_repository.dart';
import '../data/investment_row_mapping.dart';
import '../domain/investment_codes.dart';
import '../domain/ledger_links.dart';
import '../domain/link_suggestions.dart';
import '../domain/models.dart';

/// Suggests and confirms investment ↔ ledger links (design §10). Only
/// [confirm] writes, and only after the user chose the pair: matching never
/// links by itself (AGENTS.md §4.8).
final class InvestmentLinkService {
  /// Creates a service over [db]; links go through [investments] and the
  /// classification of imported entries through [writer].
  InvestmentLinkService({
    required AppDatabase db,
    required InvestmentRepository investments,
    required ImportedLedgerWriter writer,
  }) : _db = db,
       _investments = investments,
       _writer = writer;

  final AppDatabase _db;
  final InvestmentRepository _investments;
  final ImportedLedgerWriter _writer;

  /// Suggestions over every unlinked cash transaction of the default profile (nothing is written).
  Future<List<LinkSuggestion>> suggestions() => _db.transaction(() async {
    final txns = await _candidateTxns();
    if (txns.isEmpty) return const [];
    var first = txns.first.date;
    var last = txns.first.date;
    for (final txn in txns) {
      if (txn.date.isBefore(first)) first = txn.date;
      if (last.isBefore(txn.date)) last = txn.date;
    }
    final entryRows = await _candidateEntryRows(
      first.addDays(-linkWindowDays),
      last.addDays(linkWindowDays),
    );
    final preferences = await _sipPreferences();
    return suggestLinks(
      txns: txns,
      entries: [
        for (final row in entryRows)
          LinkCandidateEntry(
            id: row.read<String>('id'),
            date: LocalDate.parse(row.read<String>('date')),
            amount: Money(row.read<int>('amount_paise')),
            direction: EntryDirection.values.byName(
              row.read<String>('direction'),
            ),
            kind: TransactionKind.values.byName(row.read<String>('kind')),
            accountType: AccountType.values.byName(
              row.read<String>('account_type'),
            ),
            isImport: row.read<String>('source') == 'import',
            preferredHoldingId: preferences[row.read<String>('id')],
          ),
      ],
    );
  });

  /// Links [txnIds] to [entryId] after the user confirmed; classifies an unclassified imported entry as investment first. All or nothing.
  Future<void> confirm(String entryId, List<String> txnIds) =>
      _db.transaction(() async {
        final entry = await (_db.select(
          _db.ledgerEntries,
        )..where((t) => t.id.equals(entryId))).getSingleOrNull();
        if (entry == null) throw StateError('Transaction not found.');
        if (entry.kind == TransactionKind.unclassified.name &&
            entry.source == 'import') {
          await _writer.classifyImported(
            entryId,
            kind: TransactionKind.investment,
            categoryId: null,
            merchant: entry.merchant,
            incomeSourceId: null,
            note: entry.note,
            reviewed: true,
          );
        }
        // The repository checks the link rule; a refusal rolls back the
        // classification above too.
        await _investments.linkLedgerEntry(entryId, txnIds);
      });

  /// Default-profile `investment` entries with no linked transaction ("needs attention: investment not yet linked"), date desc then id desc.
  Future<List<LedgerTransaction>> unlinkedInvestmentEntries() async {
    final linked = _db.selectOnly(_db.investmentTxns)
      ..addColumns([_db.investmentTxns.id])
      ..where(_db.investmentTxns.ledgerEntryId.equalsExp(_db.ledgerEntries.id));
    final rows =
        await (_db.select(_db.ledgerEntries)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    t.kind.equals(TransactionKind.investment.name) &
                    notExistsQuery(linked),
              )
              ..orderBy([
                (t) => OrderingTerm.desc(t.date),
                (t) => OrderingTerm.desc(t.id),
              ]))
            .get();
    return [for (final row in rows) ledgerEntryFromRow(row)];
  }

  /// Default-profile transactions of a linkable type with an amount and no link, date desc then id desc.
  Future<List<InvestmentTxn>> unlinkedCashTxns() async {
    final txns = _db.investmentTxns;
    final query =
        _db.select(txns).join([
            innerJoin(_db.holdings, _db.holdings.id.equalsExp(txns.holdingId)),
          ])
          ..where(
            _db.holdings.ownerId.equals(defaultProfileId) &
                txns.ledgerEntryId.isNull() &
                txns.amountPaise.isNotNull() &
                txns.type.isIn(_linkableWires),
          )
          ..orderBy([OrderingTerm.desc(txns.date), OrderingTerm.desc(txns.id)]);
    return [
      for (final row in await query.get()) txnFromRow(row.readTable(txns)),
    ];
  }

  Future<List<LinkCandidateTxn>> _candidateTxns() async {
    final wires = _linkableWires;
    final rows = await _db
        .customSelect(
          'SELECT t.id, t.holding_id, t.date, t.type, t.amount_paise '
          'FROM investment_txns t JOIN holdings h ON h.id = t.holding_id '
          'WHERE h.owner_id = ? AND t.ledger_entry_id IS NULL '
          'AND t.amount_paise IS NOT NULL '
          'AND t.type IN (${List.filled(wires.length, '?').join(', ')}) '
          'ORDER BY t.id',
          variables: [
            Variable.withString(defaultProfileId),
            for (final wire in wires) Variable.withString(wire),
          ],
          readsFrom: {_db.investmentTxns, _db.holdings},
        )
        .get();
    return [
      for (final row in rows)
        LinkCandidateTxn(
          id: row.read<String>('id'),
          holdingId: row.read<String>('holding_id'),
          date: LocalDate.parse(row.read<String>('date')),
          type: InvestmentTxnType.fromWire(row.read<String>('type')),
          amount: Money(row.read<int>('amount_paise')),
        ),
    ];
  }

  /// Entry id → the holding of the SIP schedule it is matched to.
  Future<Map<String, String>> _sipPreferences() async {
    final rows = await _db
        .customSelect(
          'SELECT x.ledger_entry_id, s.holding_id FROM expected_entries x '
          'JOIN recurring_schedules s ON s.id = x.schedule_id '
          "WHERE x.status = 'matched' AND s.type = 'sip' "
          'AND s.holding_id IS NOT NULL AND x.ledger_entry_id IS NOT NULL '
          'AND s.owner_id = ?',
          variables: [Variable.withString(defaultProfileId)],
          readsFrom: {_db.expectedEntries, _db.recurringSchedules},
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('ledger_entry_id'): row.read<String>('holding_id'),
    };
  }

  /// Unlinked entries that could take a link, dated within [from]..[to].
  Future<List<QueryRow>> _candidateEntryRows(LocalDate from, LocalDate to) =>
      _db
          .customSelect(
            'SELECT e.id, e.date, e.amount_paise, e.direction, e.kind, '
            'e.source, a.type AS account_type '
            'FROM ledger_entries e JOIN accounts a ON a.id = e.account_id '
            'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
            'WHERE e.owner_id = ? AND a.archived = 0 '
            "AND a.type IN ('bank', 'cash', 'wallet') "
            "AND e.kind IN ('investment', 'income', 'unclassified') "
            'AND e.link_group_id IS NULL '
            'AND NOT EXISTS (SELECT 1 FROM investment_txns x '
            'WHERE x.ledger_entry_id = e.id) '
            'AND e.date BETWEEN ? AND ? '
            "AND (e.import_batch_id IS NULL OR b.status = 'committed') "
            'ORDER BY e.id',
            variables: [
              Variable.withString(defaultProfileId),
              Variable.withString(from.toIso()),
              Variable.withString(to.toIso()),
            ],
            readsFrom: {
              _db.ledgerEntries,
              _db.accounts,
              _db.importBatches,
              _db.investmentTxns,
            },
          )
          .get();
}

/// Wire codes of every type an `investment` or `income` entry may link to,
/// sorted so the SQL is stable.
final List<String> _linkableWires = [
  for (final type in {
    ...linkableTypes(TransactionKind.investment),
    ...linkableTypes(TransactionKind.income),
  })
    type.wire,
]..sort();
