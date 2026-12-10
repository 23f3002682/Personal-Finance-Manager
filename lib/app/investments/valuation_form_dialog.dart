import 'package:flutter/material.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../core/money/money_format.dart';

/// What the "Add valuation" form collects; the caller stores it.
typedef ValuationInput = ({LocalDate date, Money value, String note});

/// Asks for a new valuation; null when cancelled.
Future<ValuationInput?> askValuation(
  BuildContext context, {
  required LocalDate today,
}) => showDialog<ValuationInput>(
  context: context,
  builder: (_) => _ValuationFormDialog(today: today),
);

class _ValuationFormDialog extends StatefulWidget {
  const _ValuationFormDialog({required this.today});
  final LocalDate today;

  @override
  State<_ValuationFormDialog> createState() => _ValuationFormState();
}

class _ValuationFormState extends State<_ValuationFormDialog> {
  final _form = GlobalKey<FormState>();
  final _value = TextEditingController();
  final _note = TextEditingController();
  late final _date = TextEditingController(text: '${widget.today}');

  @override
  void dispose() {
    for (final c in [_value, _note, _date]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop<ValuationInput>(context, (
      date: LocalDate.tryParse(_date.text.trim())!,
      value: MoneyFormat.tryParse(_value.text.trim())!,
      note: _note.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add valuation'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _date,
              decoration: const InputDecoration(labelText: 'Date'),
              validator: (v) => LocalDate.tryParse((v ?? '').trim()) == null
                  ? 'Use YYYY-MM-DD'
                  : null,
            ),
            TextFormField(
              controller: _value,
              decoration: const InputDecoration(labelText: 'Value'),
              validator: (v) => MoneyFormat.tryParse((v ?? '').trim()) == null
                  ? 'Not an amount'
                  : null,
            ),
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(labelText: 'Note'),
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
