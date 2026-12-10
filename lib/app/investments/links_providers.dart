import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/investments/domain/investment_errors.dart';
import '../../features/investments/domain/link_suggestions.dart';
import '../../features/investments/domain/models.dart';
import '../../features/personal/domain/models.dart';
import '../app_services.dart';
import 'investment_labels.dart';
import 'investments_providers.dart';

/// A bank entry as the Links tab shows it.
typedef LinkEntryView = ({
  LedgerTransaction entry,
  String accountName,

  /// True when confirming will mark this imported `unclassified` entry as `investment`.
  bool willClassify,
});

/// One suggestion with everything the tab shows.
typedef LinkGroupView = ({
  LinkSuggestion suggestion,
  String holdingName,
  List<InvestmentTxn> txns,
  List<LinkEntryView> candidates,
});

/// Suggested groups, unmatched groups and unlinked `investment` bank entries.
typedef InvestmentLinksView = ({
  List<LinkGroupView> suggested,
  List<LinkGroupView> unmatched,
  List<LinkEntryView> unlinkedEntries,
});

/// Read-only view data for the Investments Links tab (never writes).
final investmentLinksProvider = FutureProvider.autoDispose<InvestmentLinksView>(
  (ref) async {
    final s = await ref.watch(investmentServicesProvider.future);
    final app = await ref.watch(servicesProvider.future);

    final suggestions = await s.links.suggestions();
    final unlinked = await s.links.unlinkedInvestmentEntries();
    final accountNames = {
      for (final account in await app.personal.accounts())
        account.id: account.name,
    };
    String accountName(String id) => accountNames[id] ?? 'Unknown account';

    final entriesById = <String, LedgerTransaction>{};
    final holdingLabels = <String, String>{};
    final txnsByHolding = <String, Map<String, InvestmentTxn>>{};

    for (final group in suggestions) {
      for (final entryId in group.candidateEntryIds) {
        if (!entriesById.containsKey(entryId)) {
          entriesById[entryId] = await app.personal.entry(entryId);
        }
      }
      final holdingId = group.holdingId;
      if (!holdingLabels.containsKey(holdingId)) {
        final holding = await s.investments.holding(holdingId);
        if (holding == null) {
          throw const InvestmentException(InvestmentProblem.notFound);
        }
        final instrument = await s.investments.instrument(holding.instrumentId);
        if (instrument == null) {
          throw const InvestmentException(InvestmentProblem.notFound);
        }
        holdingLabels[holdingId] = holdingLabel(instrument, holding);
        txnsByHolding[holdingId] = {
          for (final txn in await s.investments.transactions(holdingId))
            txn.id: txn,
        };
      }
    }

    final suggested = <LinkGroupView>[];
    final unmatched = <LinkGroupView>[];
    for (final group in suggestions) {
      final holdingTxns = txnsByHolding[group.holdingId]!;
      final txns = <InvestmentTxn>[
        for (final txnId in group.txnIds)
          holdingTxns[txnId] ??
              (throw const InvestmentException(InvestmentProblem.notFound)),
      ];
      final candidates = <LinkEntryView>[
        for (final entryId in group.candidateEntryIds)
          _candidateView(entriesById[entryId]!, accountName),
      ];
      final view = (
        suggestion: group,
        holdingName: holdingLabels[group.holdingId]!,
        txns: txns,
        candidates: candidates,
      );
      if (group.candidateEntryIds.isEmpty) {
        unmatched.add(view);
      } else {
        suggested.add(view);
      }
    }

    return (
      suggested: suggested,
      unmatched: unmatched,
      unlinkedEntries: [
        for (final entry in unlinked)
          (
            entry: entry,
            accountName: accountName(entry.accountId),
            willClassify: false,
          ),
      ],
    );
  },
);

LinkEntryView _candidateView(
  LedgerTransaction entry,
  String Function(String id) accountName,
) => (
  entry: entry,
  accountName: accountName(entry.accountId),
  willClassify:
      entry.kind == TransactionKind.unclassified && entry.source == 'import',
);
