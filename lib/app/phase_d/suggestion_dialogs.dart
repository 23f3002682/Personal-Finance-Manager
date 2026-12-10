import 'package:flutter/material.dart';

import '../../features/personal/domain/models.dart';
import '../../features/recurring/domain/schedule.dart';
import '../ledger_forms.dart';
import 'phase_d_providers.dart';

/// Answers of the salary "Yes" dialog.
typedef SalaryAnswer = ({
  String sourceName,
  ScheduleType scheduleType,
  String categoryId,
  bool createSchedule,
});

/// Answers of the recurring "Create schedule" dialog.
typedef RecurringAnswer = ({
  String name,
  ScheduleType type,
  String? categoryId,
});

/// Answers of the unknown-payee "Classify…" dialog.
typedef ClassifyAnswer = ({
  TransactionKind kind,
  String? categoryId,
  String? merchant,
  String? incomeSourceId,
});

DropdownButtonFormField<String> _optionalPicker({
  required String label,
  required String? value,
  required Iterable<(String, String)> options,
  required ValueChanged<String?> onChanged,
  bool optional = true,
  Key? key,
}) => DropdownButtonFormField<String>(
  key: key,
  initialValue: value,
  isExpanded: true,
  decoration: InputDecoration(labelText: label),
  items: [
    if (optional) const DropdownMenuItem(child: Text('None')),
    for (final (id, name) in options)
      DropdownMenuItem(value: id, child: Text(name)),
  ],
  onChanged: onChanged,
);

List<Widget> _actions(BuildContext context, VoidCallback? onSave) => [
  TextButton(
    onPressed: () => Navigator.pop(context),
    child: const Text('Cancel'),
  ),
  FilledButton(onPressed: onSave, child: const Text('Save')),
];

/// "Yes, this is my salary": source name, schedule type, income category and
/// whether to create a schedule.
class SalaryAcceptDialog extends StatefulWidget {
  const SalaryAcceptDialog({super.key, required this.lookups});
  final PhaseDLookups lookups;

  @override
  State<SalaryAcceptDialog> createState() => _SalaryAcceptDialogState();
}

class _SalaryAcceptDialogState extends State<SalaryAcceptDialog> {
  final _name = TextEditingController();
  ScheduleType _type = ScheduleType.salary;
  String? _categoryId;
  bool _createSchedule = true;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final categoryId = _categoryId;
    return AlertDialog(
      title: const Text('This is my salary'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Source name'),
            ),
            DropdownButtonFormField<ScheduleType>(
              initialValue: _type,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Schedule type'),
              items: [
                for (final type in [ScheduleType.salary, ScheduleType.income])
                  DropdownMenuItem(value: type, child: Text(type.name)),
              ],
              onChanged: (type) => setState(() => _type = type ?? _type),
            ),
            _optionalPicker(
              label: 'Income category',
              value: categoryId,
              optional: false,
              options: [
                for (final c in widget.lookups.categoriesOfType(
                  CategoryType.income,
                ))
                  (c.id, c.name),
              ],
              onChanged: (v) => setState(() => _categoryId = v),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _createSchedule,
              title: const Text('Also create a schedule'),
              onChanged: (v) => setState(() => _createSchedule = v ?? false),
            ),
          ],
        ),
      ),
      actions: _actions(
        context,
        categoryId == null
            ? null
            : () => Navigator.pop<SalaryAnswer>(context, (
                sourceName: _name.text,
                scheduleType: _type,
                categoryId: categoryId,
                createSchedule: _createSchedule,
              )),
      ),
    );
  }
}

/// "Create schedule" from a recurring-payment suggestion.
class RecurringAcceptDialog extends StatefulWidget {
  const RecurringAcceptDialog({
    super.key,
    required this.lookups,
    required this.suggestedType,
  });
  final PhaseDLookups lookups;
  final ScheduleType suggestedType;

  @override
  State<RecurringAcceptDialog> createState() => _RecurringAcceptDialogState();
}

class _RecurringAcceptDialogState extends State<RecurringAcceptDialog> {
  final _name = TextEditingController();
  late ScheduleType _type = widget.suggestedType;
  String? _categoryId;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Create schedule'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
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
            onChanged: (type) => setState(() {
              _type = type ?? _type;
              _categoryId = null;
            }),
          ),
          _optionalPicker(
            key: ValueKey(_type),
            label: 'Category',
            value: _categoryId,
            options: [
              for (final c in widget.lookups.categoriesForSchedule(_type))
                (c.id, c.name),
            ],
            onChanged: (v) => setState(() => _categoryId = v),
          ),
        ],
      ),
    ),
    actions: _actions(
      context,
      () => Navigator.pop<RecurringAnswer>(context, (
        name: _name.text,
        type: _type,
        categoryId: _categoryId,
      )),
    ),
  );
}

/// "Classify…" for an unknown-payee group.
class ClassifyDialog extends StatefulWidget {
  const ClassifyDialog({
    super.key,
    required this.lookups,
    required this.direction,
  });
  final PhaseDLookups lookups;
  final EntryDirection direction;

  @override
  State<ClassifyDialog> createState() => _ClassifyDialogState();
}

class _ClassifyDialogState extends State<ClassifyDialog> {
  final _merchant = TextEditingController();
  late TransactionKind _kind = widget.direction == EntryDirection.credit
      ? TransactionKind.income
      : TransactionKind.expense;
  String? _categoryId, _incomeSourceId;

  @override
  void dispose() {
    _merchant.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lookups = widget.lookups;
    return AlertDialog(
      title: const Text('Classify'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<TransactionKind>(
              initialValue: _kind,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Kind'),
              items: [
                for (final kind in TransactionKind.values)
                  DropdownMenuItem(value: kind, child: Text(kindLabel(kind))),
              ],
              onChanged: (kind) => setState(() {
                _kind = kind ?? _kind;
                _categoryId = null;
                _incomeSourceId = null;
              }),
            ),
            _optionalPicker(
              key: ValueKey(('category', _kind)),
              label: 'Category',
              value: _categoryId,
              options: [
                for (final c in lookups.categories)
                  if (!c.archived && categoryFitsKind(c, _kind))
                    (c.id, categoryLabel(c, lookups.categories)),
              ],
              onChanged: (v) => setState(() => _categoryId = v),
            ),
            TextField(
              controller: _merchant,
              decoration: const InputDecoration(
                labelText: 'Merchant (optional)',
              ),
            ),
            if (_kind == TransactionKind.income)
              _optionalPicker(
                key: ValueKey(('source', _kind)),
                label: 'Income source',
                value: _incomeSourceId,
                options: [
                  for (final s in lookups.openIncomeSources) (s.id, s.name),
                ],
                onChanged: (v) => setState(() => _incomeSourceId = v),
              ),
          ],
        ),
      ),
      actions: _actions(
        context,
        () => Navigator.pop<ClassifyAnswer>(context, (
          kind: _kind,
          categoryId: _categoryId,
          merchant: _merchant.text.trim().isEmpty ? null : _merchant.text,
          incomeSourceId: _incomeSourceId,
        )),
      ),
    );
  }
}
