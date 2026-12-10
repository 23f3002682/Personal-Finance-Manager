import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/investments/domain/ledger_links.dart'
    show linkWindowDays;
import '../app_services.dart';
import '../ledger_forms.dart';
import '../phase_d/phase_d_common.dart';
import '../reports/reports_providers.dart';
import 'holding_detail_providers.dart';
import 'investment_labels.dart';
import 'investments_providers.dart';
import 'links_providers.dart';

/// Links: suggested matches to confirm, unlinked bank entries, and unmatched groups.
class LinksTab extends ConsumerWidget {
  const LinksTab({super.key});

  static const String _intro =
      'Nothing is linked until you confirm. To unlink, open the holding.';

  Future<void> _confirmLink(
    BuildContext context,
    WidgetRef ref,
    LinkGroupView group,
    LinkEntryView candidate,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Link these?'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(group.holdingName),
                  for (final txn in group.txns) Text(txnLine(txn)),
                  const SizedBox(height: 8),
                  Text(
                    'Bank entry: ${entryLine(candidate.entry, candidate.accountName)}',
                  ),
                  if (candidate.willClassify) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'This bank entry will be marked as an investment.',
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Link'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !context.mounted) return;
    final services = await container.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    final ok = await investmentGuardedRun(
      context,
      () => services.links.confirm(candidate.entry.id, group.suggestion.txnIds),
    );
    if (ok) {
      if (context.mounted) showMessage(context, 'Linked.');
      container
        ..invalidate(investmentLinksProvider)
        ..invalidate(holdingDetailProvider)
        ..invalidate(investmentPortfolioProvider)
        ..invalidate(snapshotProvider)
        ..invalidate(reportServicesProvider);
    } else {
      container.invalidate(investmentLinksProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(investmentLinksProvider),
    (view) => LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 840) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(_intro),
                const SizedBox(height: 8),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 3,
                        child: ListView(
                          children: _suggestedSection(context, ref, view),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 2,
                        child: ListView(children: _unlinkedSections(view)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(_intro),
            ..._suggestedSection(context, ref, view),
            ..._unlinkedSections(view),
          ],
        );
      },
    ),
  );

  List<Widget> _suggestedSection(
    BuildContext context,
    WidgetRef ref,
    InvestmentLinksView view,
  ) => [
    const SectionTitle('Suggested links'),
    if (view.suggested.isEmpty) const Text('No suggested links.'),
    for (final group in view.suggested) _groupCard(context, ref, group),
  ];

  Widget _groupCard(BuildContext context, WidgetRef ref, LinkGroupView group) {
    final suggestion = group.suggestion;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              group.holdingName,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(suggestionLine(suggestion)),
            for (final txn in group.txns) Text(txnLine(txn)),
            const SizedBox(height: 4),
            for (final candidate in group.candidates)
              _candidateTile(context, ref, group, candidate),
          ],
        ),
      ),
    );
  }

  Widget _candidateTile(
    BuildContext context,
    WidgetRef ref,
    LinkGroupView group,
    LinkEntryView candidate,
  ) {
    final entry = candidate.entry;
    final detail = entryDetail(entry);
    final isOffered = entry.id == group.suggestion.offeredEntryId;
    final subtitle = detail == null && !isOffered
        ? null
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (detail != null)
                Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (isOffered) const Chip(label: Text('Suggested')),
            ],
          );
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(entryLine(entry, candidate.accountName)),
      subtitle: subtitle,
      trailing: TextButton(
        key: ValueKey('link-${group.suggestion.txnIds.first}-${entry.id}'),
        onPressed: () => _confirmLink(context, ref, group, candidate),
        child: const Text('Link'),
      ),
    );
  }

  List<Widget> _unlinkedSections(InvestmentLinksView view) => [
    const SectionTitle('Bank entries not linked'),
    if (view.unlinkedEntries.isEmpty) const Text('None.'),
    for (final item in view.unlinkedEntries) _unlinkedEntryTile(item),
    if (view.unmatched.isNotEmpty)
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(
          'No bank entry within $linkWindowDays days (${view.unmatched.length})',
        ),
        children: [
          for (final group in view.unmatched)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(group.holdingName),
              subtitle: Text(
                [for (final t in group.txns) txnLine(t)].join('\n'),
              ),
            ),
        ],
      ),
  ];

  Widget _unlinkedEntryTile(LinkEntryView item) {
    final detail = entryDetail(item.entry);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(entryLine(item.entry, item.accountName)),
      subtitle: detail == null
          ? null
          : Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
    );
  }
}
