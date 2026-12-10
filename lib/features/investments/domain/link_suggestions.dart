/// Link suggestions between unlinked investment cash flows and ledger entries
/// (design §10). Matching only ever suggests (AGENTS.md §4.8): nothing here
/// links, and the user confirms every suggestion. Pure Dart: no Flutter, Drift
/// or I/O.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'investment_codes.dart';
import 'ledger_links.dart';

/// An unlinked investment transaction with cash (input).
final class LinkCandidateTxn {
  const LinkCandidateTxn({
    required this.id,
    required this.holdingId,
    required this.date,
    required this.type,
    required this.amount,
  });

  final String id;
  final String holdingId;
  final LocalDate date;
  final InvestmentTxnType type;
  final Money amount;
}

/// An unlinked ledger entry that could take a link (input).
final class LinkCandidateEntry {
  const LinkCandidateEntry({
    required this.id,
    required this.date,
    required this.amount,
    required this.direction,
    required this.kind,
    required this.accountType,
    required this.isImport,
    this.preferredHoldingId,
  });

  final String id;
  final LocalDate date;
  final Money amount;
  final EntryDirection direction;
  final TransactionKind kind;
  final AccountType accountType;

  /// source == 'import' (only imported `unclassified` entries can be classified on confirm).
  final bool isImport;

  /// The holding of the SIP schedule this entry is matched to, if any.
  final String? preferredHoldingId;
}

/// One group of transactions and the entries that could pay for it. Never applied by itself.
final class LinkSuggestion {
  const LinkSuggestion({
    required this.holdingId,
    required this.date,
    required this.kind,
    required this.txnIds,
    required this.amount,
    required this.direction,
    required this.candidateEntryIds,
    this.offeredEntryId,
  });

  final String holdingId;
  final LocalDate date;

  /// `investment` or `income`: the kind the entry has (or gets on confirm).
  final TransactionKind kind;

  /// Sorted by id.
  final List<String> txnIds;

  /// |net cash| of the group.
  final Money amount;

  /// The entry direction the group needs.
  final EntryDirection direction;

  /// Ranked: preferred, neutral, then conflicting; then nearest date, earlier
  /// date, id. May be empty.
  final List<String> candidateEntryIds;

  /// The one entry shown preselected, or null when the choice is ambiguous. The user still confirms.
  final String? offeredEntryId;
}

/// How an entry's SIP preference relates to a group's holding.
enum _Tier { preferred, neutral, conflicting }

final class _Group {
  _Group(this.holdingId, this.date, this.kind);

  final String holdingId;
  final LocalDate date;
  final TransactionKind kind;
  final List<LinkCandidateTxn> txns = [];
  final List<LinkCandidateEntry> candidates = [];
  Money net = Money.zero;
}

/// Groups [txns] and ranks [entries] for each group (design §10). Pure; never links.
List<LinkSuggestion> suggestLinks({
  required List<LinkCandidateTxn> txns,
  required List<LinkCandidateEntry> entries,
}) {
  // 1–2. Family and grouping by (holding, date, family).
  final groupsByKey = <(String, LocalDate, TransactionKind), _Group>{};
  for (final txn in txns) {
    final family = _family(txn.type);
    if (family == null) continue;
    final group = groupsByKey.putIfAbsent((
      txn.holdingId,
      txn.date,
      family,
    ), () => _Group(txn.holdingId, txn.date, family));
    group.txns.add(txn);
    group.net = switch (txn.type.cash) {
      CashEffect.inflow => group.net + txn.amount,
      CashEffect.outflow => group.net - txn.amount,
      CashEffect.none || CashEffect.optionalOutflow => group.net,
    };
  }
  for (final group in groupsByKey.values) {
    group.txns.sort((a, b) => a.id.compareTo(b.id));
  }
  final groups = [
    for (final group in groupsByKey.values)
      if (!group.net.isZero) group,
  ]..sort(_compareGroups);

  // 3. Candidates: each entry judged with the kind it has after confirm.
  final groupsOfEntry = <String, List<_Group>>{};
  for (final group in groups) {
    final facts = [
      for (final txn in group.txns)
        LinkTxnFacts(date: txn.date, type: txn.type, amount: txn.amount),
    ];
    for (final entry in entries) {
      if (!_kindFits(entry, group.kind)) continue;
      final problem = ledgerLinkProblem(
        LinkEntryFacts(
          date: entry.date,
          amount: entry.amount,
          direction: entry.direction,
          kind: group.kind,
          accountType: entry.accountType,
        ),
        facts,
      );
      if (problem != null) continue;
      group.candidates.add(entry);
      (groupsOfEntry[entry.id] ??= []).add(group);
    }
    // 5. Ranking.
    group.candidates.sort((a, b) {
      final byTier = _tier(a, group).index.compareTo(_tier(b, group).index);
      if (byTier != 0) return byTier;
      final byDistance = a.date
          .differenceInDays(group.date)
          .abs()
          .compareTo(b.date.differenceInDays(group.date).abs());
      if (byDistance != 0) return byDistance;
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.id.compareTo(b.id);
    });
  }

  // 6–7. Mutual unique best match; groups are already in output order.
  return [
    for (final group in groups)
      LinkSuggestion(
        holdingId: group.holdingId,
        date: group.date,
        kind: group.kind,
        txnIds: List.unmodifiable([for (final txn in group.txns) txn.id]),
        amount: group.net.abs(),
        direction: group.net.isNegative
            ? EntryDirection.debit
            : EntryDirection.credit,
        candidateEntryIds: List.unmodifiable([
          for (final entry in group.candidates) entry.id,
        ]),
        offeredEntryId: _offer(group, groupsOfEntry),
      ),
  ];
}

TransactionKind? _family(InvestmentTxnType type) {
  if (linkableTypes(TransactionKind.investment).contains(type)) {
    return TransactionKind.investment;
  }
  if (linkableTypes(TransactionKind.income).contains(type)) {
    return TransactionKind.income;
  }
  return null;
}

// Income groups take only `income` entries: confirming never invents an
// income classification.
bool _kindFits(LinkCandidateEntry entry, TransactionKind groupKind) =>
    entry.kind == groupKind ||
    (groupKind == TransactionKind.investment &&
        entry.kind == TransactionKind.unclassified &&
        entry.isImport);

_Tier _tier(LinkCandidateEntry entry, _Group group) {
  final preferred = entry.preferredHoldingId;
  if (preferred == null) return _Tier.neutral;
  return preferred == group.holdingId ? _Tier.preferred : _Tier.conflicting;
}

String? _offer(_Group group, Map<String, List<_Group>> groupsOfEntry) {
  final best = _bestOf(group.candidates, (entry) => _tier(entry, group));
  if (best.length != 1) return null;
  final entry = best.single;
  final bestGroups = _bestOf(groupsOfEntry[entry.id]!, (g) => _tier(entry, g));
  return bestGroups.length == 1 && identical(bestGroups.single, group)
      ? entry.id
      : null;
}

/// The items in the best non-conflicting tier present: all `preferred` if any,
/// else all `neutral`; never `conflicting`.
List<T> _bestOf<T>(List<T> items, _Tier Function(T) tierOf) {
  final preferred = [
    for (final item in items)
      if (tierOf(item) == _Tier.preferred) item,
  ];
  if (preferred.isNotEmpty) return preferred;
  return [
    for (final item in items)
      if (tierOf(item) == _Tier.neutral) item,
  ];
}

int _compareGroups(_Group a, _Group b) {
  final byDate = a.date.compareTo(b.date);
  if (byDate != 0) return byDate;
  final byHolding = a.holdingId.compareTo(b.holdingId);
  if (byHolding != 0) return byHolding;
  final byKind = a.kind.name.compareTo(b.kind.name);
  if (byKind != 0) return byKind;
  // The txns are sorted by id: the first is the smallest.
  return a.txns.first.id.compareTo(b.txns.first.id);
}
