import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money_format.dart';
import '../../features/recurring/domain/expected.dart';
import 'phase_d_actions.dart';
import 'phase_d_common.dart';
import 'phase_d_providers.dart';

/// Expected items of one month with skip/unskip/unmatch, and ledger match
/// suggestions to confirm.
class ExpectedTab extends ConsumerStatefulWidget {
  const ExpectedTab({super.key});

  @override
  ConsumerState<ExpectedTab> createState() => _ExpectedTabState();
}

class _ExpectedTabState extends ConsumerState<ExpectedTab> {
  /// Null until the user moves away from today's month.
  YearMonth? _picked;

  @override
  Widget build(BuildContext context) =>
      asyncView(ref.watch(phaseDTodayMonthProvider), (today) {
        final month = _picked ?? today;
        return Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Previous month',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => setState(() => _picked = month.previous),
                ),
                Text('$month', style: Theme.of(context).textTheme.titleMedium),
                IconButton(
                  tooltip: 'Next month',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: () => setState(() => _picked = month.next),
                ),
              ],
            ),
            Expanded(
              child: asyncView(
                ref.watch(phaseDExpectedProvider(month)),
                (content) => _MonthView(month: month, content: content),
              ),
            ),
          ],
        );
      });
}

class _MonthView extends ConsumerWidget {
  const _MonthView({required this.month, required this.content});
  final YearMonth month;
  final ExpectedMonth content;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.read(phaseDActionsProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        if (content.items.isEmpty) const Text('Nothing expected this month.'),
        for (final row in content.items)
          _ItemCard(
            row: row,
            onAction: switch (row.item.status) {
              ExpectedStatus.pending || ExpectedStatus.overdue => (
                'Skip',
                () => actions.skip(row.item.scheduleId, month),
              ),
              ExpectedStatus.skipped => (
                'Un-skip',
                () => actions.unskip(row.item.scheduleId, month),
              ),
              ExpectedStatus.matched => (
                'Unmatch',
                () => actions.unmatch(row.item.scheduleId, month),
              ),
            },
          ),
        const SectionTitle('Suggested matches'),
        if (content.suggestions.isEmpty) const Text('No suggestions.'),
        for (final row in content.suggestions)
          _SuggestionCard(
            key: ValueKey(
              '${row.suggestion.scheduleId}/${row.suggestion.month}',
            ),
            row: row,
          ),
      ],
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.row, required this.onAction});
  final ExpectedRow row;
  final (String, Future<void> Function()) onAction;

  @override
  Widget build(BuildContext context) {
    final item = row.item;
    final differs = item.status == ExpectedStatus.matched && item.amountDiffers;
    return Card(
      child: ListTile(
        title: Text(row.scheduleName),
        subtitle: Text(
          '${item.expectedDate} · ${MoneyFormat.format(item.amount)} · '
          '${item.status.name}${differs ? ' · amount differs' : ''}',
        ),
        trailing: TextButton(
          onPressed: () => guardedRun(context, onAction.$2),
          child: Text(onAction.$1),
        ),
      ),
    );
  }
}

class _SuggestionCard extends ConsumerStatefulWidget {
  const _SuggestionCard({super.key, required this.row});
  final MatchSuggestionRow row;

  @override
  ConsumerState<_SuggestionCard> createState() => _SuggestionCardState();
}

class _SuggestionCardState extends ConsumerState<_SuggestionCard> {
  late String? _selected = widget.row.suggestion.preselectedKey;

  @override
  void didUpdateWidget(covariant _SuggestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A refresh can drop the chosen entry (matched elsewhere): never submit it.
    final keys = widget.row.suggestion.candidateKeys;
    if (_selected == null || !keys.contains(_selected)) {
      _selected = widget.row.suggestion.preselectedKey;
    }
  }

  @override
  Widget build(BuildContext context) {
    final suggestion = widget.row.suggestion;
    final selected = _selected;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.row.scheduleName} · ${suggestion.month}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final entry in widget.row.candidates)
              ListTile(
                contentPadding: EdgeInsets.zero,
                selected: entry.id == selected,
                leading: Icon(
                  entry.id == selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(
                  '${entry.date} · ${MoneyFormat.format(entry.amount)}',
                ),
                subtitle: Text(
                  entry.id == suggestion.preselectedKey
                      ? '${entry.narration} · suggested'
                      : entry.narration,
                ),
                onTap: () => setState(() => _selected = entry.id),
              ),
            FilledButton(
              onPressed: selected == null
                  ? null
                  : () => guardedRun(
                      context,
                      () => ref
                          .read(phaseDActionsProvider)
                          .confirmMatch(
                            suggestion.scheduleId,
                            suggestion.month,
                            selected,
                          ),
                    ),
              child: const Text('Confirm'),
            ),
          ],
        ),
      ),
    );
  }
}
