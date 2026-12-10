import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money_format.dart';
import '../../features/recurring/domain/schedule.dart';
import '../ledger_forms.dart';
import 'phase_d_actions.dart';
import 'phase_d_common.dart';
import 'phase_d_labels.dart';
import 'phase_d_providers.dart';
import 'schedule_form_dialog.dart';

/// Schedules: list, add, pause/resume and end month.
class SchedulesTab extends ConsumerWidget {
  const SchedulesTab({super.key});

  Future<void> _setEnd(
    BuildContext context,
    WidgetRef ref,
    RecurringSchedule schedule,
  ) async {
    final text = await askText(
      context,
      title: 'End month',
      label: 'End month (YYYY-MM)',
      initial: schedule.endMonth?.toString() ?? '',
      helper: 'Leave empty for no end month.',
    );
    if (text == null || !context.mounted) return;
    final month = tryParseMonth(text);
    if (month == null && text.trim().isNotEmpty) {
      showMessage(context, 'Use YYYY-MM.');
      return;
    }
    await guardedRun(
      context,
      () =>
          ref.read(phaseDActionsProvider).setScheduleEndMonth(schedule, month),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lookups = ref.watch(phaseDLookupsProvider).value;
    final today = ref.watch(phaseDTodayMonthProvider).value;
    return asyncView(
      ref.watch(phaseDSchedulesProvider),
      (items) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FilledButton.icon(
            onPressed: lookups == null || today == null
                ? null
                : () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        ScheduleFormDialog(lookups: lookups, startMonth: today),
                  ),
            icon: const Icon(Icons.add),
            label: const Text('Add schedule'),
          ),
          const SizedBox(height: 8),
          if (items.isEmpty) const Text('No schedules yet.'),
          for (final item in items)
            _ScheduleCard(
              schedule: item.schedule,
              amountText: MoneyFormat.format(item.currentAmount),
              accountName:
                  lookups?.accountName(item.schedule.accountId) ??
                  item.schedule.accountId,
              onToggle: () => guardedRun(
                context,
                () => ref
                    .read(phaseDActionsProvider)
                    .setScheduleActive(item.schedule, !item.schedule.active),
              ),
              onSetEnd: () => _setEnd(context, ref, item.schedule),
            ),
        ],
      ),
    );
  }
}

class _ScheduleCard extends StatelessWidget {
  const _ScheduleCard({
    required this.schedule,
    required this.amountText,
    required this.accountName,
    required this.onToggle,
    required this.onSetEnd,
  });

  final RecurringSchedule schedule;
  final String amountText, accountName;
  final VoidCallback onToggle, onSetEnd;

  @override
  Widget build(BuildContext context) {
    final end = schedule.endMonth;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(schedule.name, style: Theme.of(context).textTheme.titleMedium),
            Text(
              '${scheduleTypeLabel(schedule.type)} · day ${schedule.dayOfMonth} · '
              '$accountName',
            ),
            Text(
              '$amountText · ${schedule.active ? 'active' : 'paused'} · '
              '${end == null ? 'no end month' : 'ends $end'}',
            ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: onToggle,
                  child: Text(schedule.active ? 'Pause' : 'Resume'),
                ),
                OutlinedButton(
                  onPressed: onSetEnd,
                  child: const Text('Set end month'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
