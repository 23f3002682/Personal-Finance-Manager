import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money_format.dart';
import '../../features/rules/services/learning_service.dart';
import '../ledger_forms.dart';
import 'phase_d_actions.dart';
import 'phase_d_common.dart';
import 'phase_d_labels.dart';
import 'phase_d_providers.dart';
import 'suggestion_dialogs.dart';

/// The learning question's text (card: Suggestions tab).
String learningQuestionText(LearningQuestion question) {
  final changes = '${question.wouldChange} other entries would change.';
  return question.existingRuleId == null
      ? 'Always do this for "${question.proposal.payeeKey}"? $changes'
      : 'Update the existing rule? $changes';
}

/// Salary and recurring-payment suggestions, and the unknown-payees list.
class SuggestionsTab extends ConsumerWidget {
  const SuggestionsTab({super.key, required this.learning});

  /// The screen's learning service (its "declined" memory).
  final LearningService learning;

  Future<void> _classify(
    BuildContext context,
    WidgetRef ref,
    PhaseDLookups lookups,
    UnknownPayee group,
  ) async {
    final answer = await showDialog<ClassifyAnswer>(
      context: context,
      builder: (_) =>
          ClassifyDialog(lookups: lookups, direction: group.direction),
    );
    if (answer == null || !context.mounted) return;
    final actions = ref.read(phaseDActionsProvider);
    final result = await guarded(
      context,
      () => actions.classifyGroup(
        learning,
        group,
        kind: answer.kind,
        categoryId: answer.categoryId,
        merchant: answer.merchant,
        incomeSourceId: answer.incomeSourceId,
      ),
    );
    final question = result?.question;
    if (question == null || !context.mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(learningQuestionText(question)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('No'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Yes'),
          ),
        ],
      ),
    );
    if (!context.mounted) return;
    if (yes != true) {
      learning.decline(question);
      return;
    }
    final changed = await guarded(
      context,
      () => actions.acceptLearning(learning, question),
    );
    if (changed != null && context.mounted) {
      showMessage(context, '$changed entries changed');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(phaseDLookupsProvider),
    (lookups) => ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        const SectionTitle('Salary'),
        _salary(context, ref, lookups),
        const SectionTitle('Recurring payments'),
        _recurring(context, ref, lookups),
        const SectionTitle('Unknown payees'),
        _unknown(context, ref, lookups),
      ],
    ),
  );

  Widget _salary(BuildContext context, WidgetRef ref, PhaseDLookups lookups) {
    final actions = ref.read(phaseDActionsProvider);
    return asyncView(
      ref.watch(phaseDSalarySuggestionsProvider),
      (items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (items.isEmpty) const Text('No salary suggestions.'),
          for (final s in items)
            _SuggestionCard(
              title: s.payeeKey,
              lines: [
                '${lookups.accountName(s.accountId)} · day ${s.dayOfMonth}',
                'Latest ${MoneyFormat.format(s.latestAmount)} · '
                    '${s.months.join(', ')}',
              ],
              buttons: [
                (
                  'Yes',
                  () async {
                    final answer = await showDialog<SalaryAnswer>(
                      context: context,
                      builder: (_) => SalaryAcceptDialog(lookups: lookups),
                    );
                    if (answer == null || !context.mounted) return;
                    await guarded(
                      context,
                      () => actions.acceptSalary(
                        s,
                        sourceName: answer.sourceName,
                        scheduleType: answer.scheduleType,
                        categoryId: answer.categoryId,
                        createSchedule: answer.createSchedule,
                      ),
                    );
                  },
                ),
                (
                  'No',
                  () => guardedRun(context, () => actions.declineSalary(s)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _recurring(
    BuildContext context,
    WidgetRef ref,
    PhaseDLookups lookups,
  ) {
    final actions = ref.read(phaseDActionsProvider);
    return asyncView(
      ref.watch(phaseDRecurringSuggestionsProvider),
      (items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (items.isEmpty) const Text('No recurring payment suggestions.'),
          for (final s in items)
            _SuggestionCard(
              title: s.payeeKey,
              lines: [
                '${lookups.accountName(s.accountId)} · ${scheduleTypeLabel(s.type)} · '
                    'day ${s.dayOfMonth}',
                '${MoneyFormat.format(s.amount)} · '
                    '${s.firstMonth} to ${s.lastMonth}',
              ],
              buttons: [
                (
                  'Create schedule',
                  () async {
                    final answer = await showDialog<RecurringAnswer>(
                      context: context,
                      builder: (_) => RecurringAcceptDialog(
                        lookups: lookups,
                        suggestedType: s.type,
                      ),
                    );
                    if (answer == null || !context.mounted) return;
                    await guardedRun(
                      context,
                      () => actions.acceptRecurring(
                        s,
                        name: answer.name,
                        type: answer.type,
                        categoryId: answer.categoryId,
                      ),
                    );
                  },
                ),
                (
                  'Dismiss',
                  () => guardedRun(context, () => actions.dismissRecurring(s)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _unknown(
    BuildContext context,
    WidgetRef ref,
    PhaseDLookups lookups,
  ) => asyncView(
    ref.watch(phaseDUnknownPayeesProvider),
    (unknown) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (unknown.groups.isEmpty) const Text('No unknown payees.'),
        for (final group in unknown.groups)
          _SuggestionCard(
            title: group.payeeKey,
            lines: [
              '${entryDirectionLabel(group.direction)} · ${group.count} entries · '
                  '${MoneyFormat.format(group.total)}',
              group.sampleNarration,
            ],
            buttons: [
              ('Classify…', () => _classify(context, ref, lookups, group)),
            ],
          ),
        Text('${unknown.withoutPayee} entries without a payee'),
      ],
    ),
  );
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({
    required this.title,
    required this.lines,
    required this.buttons,
  });

  final String title;
  final List<String> lines;
  final List<(String, Future<void> Function())> buttons;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          for (final line in lines) Text(line),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, onPressed) in buttons)
                OutlinedButton(onPressed: onPressed, child: Text(label)),
            ],
          ),
        ],
      ),
    ),
  );
}
