import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/rules/data/rule_repository.dart';
import '../../features/rules/domain/rule.dart';
import '../ledger_forms.dart';
import 'phase_d_actions.dart';
import 'phase_d_common.dart';
import 'phase_d_providers.dart';

/// Text of the delete question (review D-4).
const ruleDeleteWarning =
    'Entries this rule classified keep their category but can no longer be '
    'updated by rules. Disable the rule instead to keep them open to rules.';

/// `<n> hits, last <date>`, or `No hits`.
String ruleHitsText(RuleHits? hits) =>
    hits == null ? 'No hits' : '${hits.count} hits, last ${hits.lastDate}';

enum _DeleteChoice { disable, delete }

/// Rules with hits; enable/disable, delete, and apply to unreviewed entries.
class RulesTab extends ConsumerWidget {
  const RulesTab({super.key});

  Future<void> _apply(BuildContext context, WidgetRef ref) async {
    final actions = ref.read(phaseDActionsProvider);
    final preview = await guarded(context, actions.previewApply);
    if (preview == null || !context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apply rules'),
        content: Text('${preview.changes.length} entries would change'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    final changed = await guarded(context, () => actions.apply(preview));
    if (changed != null && context.mounted) {
      showMessage(context, '$changed entries changed');
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Rule rule) async {
    final choice = await showDialog<_DeleteChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${rule.name}"?'),
        content: const Text(ruleDeleteWarning),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _DeleteChoice.disable),
            child: const Text('Disable instead'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _DeleteChoice.delete),
            child: const Text('Delete'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    final actions = ref.read(phaseDActionsProvider);
    await guardedRun(
      context,
      () => choice == _DeleteChoice.delete
          ? actions.deleteRule(rule.id)
          : actions.setRuleEnabled(rule.id, false),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(phaseDRulesProvider),
    (items) => ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton(
          onPressed: () => _apply(context, ref),
          child: const Text('Apply rules to unreviewed entries'),
        ),
        const SizedBox(height: 8),
        if (items.isEmpty) const Text('No rules yet.'),
        for (final item in items)
          Card(
            child: ListTile(
              title: Text(item.rule.name),
              subtitle: Text(
                '${item.rule.source.name} · ${ruleHitsText(item.hits)}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: item.rule.enabled,
                    onChanged: (value) => guardedRun(
                      context,
                      () => ref
                          .read(phaseDActionsProvider)
                          .setRuleEnabled(item.rule.id, value),
                    ),
                  ),
                  if (item.rule.source != RuleSource.builtin)
                    IconButton(
                      tooltip: 'Delete rule',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _delete(context, ref, item.rule),
                    ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}
