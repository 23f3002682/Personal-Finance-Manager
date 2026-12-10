import 'package:flutter/material.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../core/money/quantity.dart';
import '../../features/investments/domain/investment_codes.dart';

/// What the "Add transaction" form collects; the caller stores it.
typedef TxnInput = ({
  LocalDate date,
  InvestmentTxnType type,
  Units? units,
  UnitPrice? price,
  Money? amount,
  String note,
});

/// Asks for a new transaction; null when cancelled. Units and price are
/// asked only when [usesUnits]. Nothing about the shape is checked here.
Future<TxnInput?> askTxn(
  BuildContext context, {
  required LocalDate today,
  required bool usesUnits,
}) => showDialog<TxnInput>(
  context: context,
  builder: (_) => _TxnFormDialog(today: today, usesUnits: usesUnits),
);

class _TxnFormDialog extends StatefulWidget {
  const _TxnFormDialog({required this.today, required this.usesUnits});
  final LocalDate today;
  final bool usesUnits;

  @override
  State<_TxnFormDialog> createState() => _TxnFormState();
}

class _TxnFormState extends State<_TxnFormDialog> {
  static const _decimalsError = 'Up to 6 decimals';

  final _form = GlobalKey<FormState>();
  final _units = TextEditingController();
  final _price = TextEditingController();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  late final _date = TextEditingController(text: '${widget.today}');
  InvestmentTxnType _type = InvestmentTxnType.buy;

  @override
  void dispose() {
    for (final c in [_units, _price, _amount, _note, _date]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _optional(String? v, Object? Function(String) parse, String error) {
    final text = (v ?? '').trim();
    return text.isEmpty || parse(text) != null ? null : error;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final units = _units.text.trim();
    final price = _price.text.trim();
    final amount = _amount.text.trim();
    final usesUnits = widget.usesUnits;
    Navigator.pop<TxnInput>(context, (
      date: LocalDate.tryParse(_date.text.trim())!,
      type: _type,
      units: usesUnits && units.isNotEmpty ? Units.tryParse(units) : null,
      price: usesUnits && price.isNotEmpty ? UnitPrice.tryParse(price) : null,
      amount: amount.isEmpty ? null : MoneyFormat.tryParse(amount),
      note: _note.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add transaction'),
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
            DropdownButtonFormField<InvestmentTxnType>(
              initialValue: _type,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Type'),
              items: [
                for (final t in InvestmentTxnType.values)
                  DropdownMenuItem(value: t, child: Text(t.wire)),
              ],
              onChanged: (v) => setState(() => _type = v ?? _type),
            ),
            if (widget.usesUnits) ...[
              TextFormField(
                controller: _units,
                decoration: const InputDecoration(labelText: 'Units'),
                validator: (v) => _optional(v, Units.tryParse, _decimalsError),
              ),
              TextFormField(
                controller: _price,
                decoration: const InputDecoration(labelText: 'Price per unit'),
                validator: (v) =>
                    _optional(v, UnitPrice.tryParse, _decimalsError),
              ),
            ],
            TextFormField(
              controller: _amount,
              decoration: const InputDecoration(labelText: 'Amount'),
              validator: (v) =>
                  _optional(v, MoneyFormat.tryParse, 'Not an amount'),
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
