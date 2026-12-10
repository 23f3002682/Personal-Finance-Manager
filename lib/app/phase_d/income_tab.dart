import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/income/domain/income_source.dart';
import 'phase_d_actions.dart';
import 'phase_d_common.dart';
import 'phase_d_labels.dart';
import 'phase_d_providers.dart';

/// Income sources (archived greyed): add, rename, archive and unarchive.
class IncomeTab extends ConsumerWidget {
  const IncomeTab({super.key});

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<(String, IncomeSourceType)>(
      context: context,
      builder: (_) => const _AddSourceDialog(),
    );
    if (result == null || !context.mounted) return;
    await guardedRun(
      context,
      () => ref
          .read(phaseDActionsProvider)
          .createIncomeSource(result.$1, result.$2),
    );
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    IncomeSource source,
  ) async {
    final name = await askText(
      context,
      title: 'Rename income source',
      label: 'Name',
      initial: source.name,
    );
    if (name == null || !context.mounted) return;
    await guardedRun(
      context,
      () => ref.read(phaseDActionsProvider).renameIncomeSource(source, name),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(phaseDIncomeSourcesProvider),
    (sources) => ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton.icon(
          onPressed: () => _add(context, ref),
          icon: const Icon(Icons.add),
          label: const Text('Add income source'),
        ),
        const SizedBox(height: 8),
        if (sources.isEmpty) const Text('No income sources yet.'),
        for (final source in sources)
          Card(
            child: ListTile(
              enabled: !source.archived,
              title: Text(source.name),
              subtitle: Text(
                source.archived
                    ? '${incomeSourceTypeLabel(source.type)} · archived'
                    : incomeSourceTypeLabel(source.type),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Rename',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _rename(context, ref, source),
                  ),
                  TextButton(
                    onPressed: () => guardedRun(
                      context,
                      () => ref
                          .read(phaseDActionsProvider)
                          .setIncomeSourceArchived(source.id, !source.archived),
                    ),
                    child: Text(source.archived ? 'Unarchive' : 'Archive'),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

class _AddSourceDialog extends StatefulWidget {
  const _AddSourceDialog();

  @override
  State<_AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<_AddSourceDialog> {
  final _name = TextEditingController();
  IncomeSourceType _type = IncomeSourceType.salary;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add income source'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        DropdownButtonFormField<IncomeSourceType>(
          initialValue: _type,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Type'),
          items: [
            for (final type in IncomeSourceType.values)
              DropdownMenuItem(
                value: type,
                child: Text(incomeSourceTypeLabel(type)),
              ),
          ],
          onChanged: (type) => setState(() => _type = type ?? _type),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, (_name.text, _type)),
        child: const Text('Save'),
      ),
    ],
  );
}
