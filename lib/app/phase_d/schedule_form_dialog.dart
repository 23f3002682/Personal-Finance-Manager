import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money_format.dart';
import '../../features/recurring/domain/schedule.dart';
import 'phase_d_actions.dart';
import 'phase_d_common.dart';
import 'phase_d_providers.dart';

/// Help text under the day field (D-049d).
const scheduleDayHelp =
    'For a salary due on the 1st that usually arrives on the 28th–31st, '
    'choose the 30th or 31st.';

/// Form that creates a schedule; stays open when the service refuses it.
class ScheduleFormDialog extends ConsumerStatefulWidget {
  const ScheduleFormDialog({
    super.key,
    required this.lookups,
    required this.startMonth,
  });
  final PhaseDLookups lookups;

  /// Prefilled start month (today's month).
  final YearMonth startMonth;

  @override
  ConsumerState<ScheduleFormDialog> createState() => _ScheduleFormState();
}

class _ScheduleFormState extends ConsumerState<ScheduleFormDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _day = TextEditingController();
  final _matchKey = TextEditingController();
  final _amount = TextEditingController();
  late final _start = TextEditingController(text: '${widget.startMonth}');
  ScheduleType _type = ScheduleType.values.first;
  String? _accountId, _counterAccountId, _categoryId, _incomeSourceId;

  @override
  void dispose() {
    for (final c in [_name, _day, _matchKey, _amount, _start]) {
      c.dispose();
    }
    super.dispose();
  }

  void _setType(ScheduleType type) => setState(() {
    _type = type;
    // Fields that do not apply to the new type are cleared.
    _categoryId = null;
    if (type != ScheduleType.emi) _counterAccountId = null;
    if (!isIncomeSchedule(type)) _incomeSourceId = null;
  });

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final ok = await guardedRun(
      context,
      () => ref
          .read(phaseDActionsProvider)
          .createSchedule(
            name: _name.text,
            type: _type,
            dayOfMonth: int.parse(_day.text.trim()),
            accountId: _accountId!,
            counterAccountId: _counterAccountId,
            categoryId: _categoryId,
            incomeSourceId: _incomeSourceId,
            matchKey: _matchKey.text.trim().isEmpty ? null : _matchKey.text,
            startMonth: tryParseMonth(_start.text)!,
            amount: MoneyFormat.tryParse(_amount.text)!,
          ),
    );
    if (ok && mounted) Navigator.pop(context);
  }

  DropdownButtonFormField<String> _picker({
    required String label,
    required String? value,
    required Iterable<(String, String)> options,
    required ValueChanged<String?> onChanged,
    bool optional = false,
  }) => DropdownButtonFormField<String>(
    key: ValueKey('$label-$_type'),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      if (optional) const DropdownMenuItem(child: Text('None')),
      for (final (id, name) in options)
        DropdownMenuItem(value: id, child: Text(name)),
    ],
    validator: optional ? null : (v) => v == null ? 'Choose one' : null,
    onChanged: onChanged,
  );

  @override
  Widget build(BuildContext context) {
    final lookups = widget.lookups;
    final accounts = [for (final a in lookups.openAccounts) (a.id, a.name)];
    return AlertDialog(
      title: const Text('Add schedule'),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              DropdownButtonFormField<ScheduleType>(
                initialValue: _type,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Type'),
                items: [
                  for (final type in ScheduleType.values)
                    DropdownMenuItem(value: type, child: Text(type.name)),
                ],
                onChanged: (type) => _setType(type ?? _type),
              ),
              TextFormField(
                controller: _day,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Day of month (1-31)',
                  helperText: scheduleDayHelp,
                  helperMaxLines: 3,
                ),
                validator: (v) => int.tryParse((v ?? '').trim()) == null
                    ? 'Enter a whole number'
                    : null,
              ),
              _picker(
                label: 'Account',
                value: _accountId,
                options: accounts,
                onChanged: (v) => setState(() => _accountId = v),
              ),
              if (_type == ScheduleType.emi)
                _picker(
                  label: 'Counter account',
                  value: _counterAccountId,
                  options: accounts,
                  onChanged: (v) => setState(() => _counterAccountId = v),
                ),
              _picker(
                label: 'Category',
                value: _categoryId,
                optional: true,
                options: [
                  for (final c in lookups.categoriesForSchedule(_type))
                    (c.id, c.name),
                ],
                onChanged: (v) => setState(() => _categoryId = v),
              ),
              if (isIncomeSchedule(_type))
                _picker(
                  label: 'Income source',
                  value: _incomeSourceId,
                  optional: true,
                  options: [
                    for (final s in lookups.openIncomeSources) (s.id, s.name),
                  ],
                  onChanged: (v) => setState(() => _incomeSourceId = v),
                ),
              TextFormField(
                controller: _matchKey,
                decoration: const InputDecoration(
                  labelText: 'Match key (optional)',
                ),
              ),
              TextFormField(
                controller: _start,
                decoration: const InputDecoration(
                  labelText: 'Start month (YYYY-MM)',
                ),
                validator: (v) =>
                    tryParseMonth(v ?? '') == null ? 'Use YYYY-MM' : null,
              ),
              TextFormField(
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Amount'),
                validator: (v) => MoneyFormat.tryParse(v ?? '') == null
                    ? 'Enter an amount'
                    : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
