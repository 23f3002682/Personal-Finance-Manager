import 'package:flutter/material.dart';

import '../../features/investments/domain/investment_codes.dart';
import '../../features/investments/domain/models.dart';

/// What the "Add instrument" form collects; the caller stores it.
typedef InstrumentInput = ({
  String categoryId,
  String name,
  String? isin,
  String? amfiCode,
  String? symbol,
  ValuationMethod method,
});

/// Asks for a new instrument; null when cancelled. [categories] are the
/// unarchived ones, in the order to show.
Future<InstrumentInput?> askInstrument(
  BuildContext context, {
  required List<InstrumentCategory> categories,
}) => showDialog<InstrumentInput>(
  context: context,
  builder: (_) => _InstrumentFormDialog(categories: categories),
);

String? _blankToNull(String text) {
  final trimmed = text.trim();
  return trimmed.isEmpty ? null : trimmed;
}

class _InstrumentFormDialog extends StatefulWidget {
  const _InstrumentFormDialog({required this.categories});
  final List<InstrumentCategory> categories;

  @override
  State<_InstrumentFormDialog> createState() => _InstrumentFormState();
}

class _InstrumentFormState extends State<_InstrumentFormDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _isin = TextEditingController();
  final _amfi = TextEditingController();
  final _symbol = TextEditingController();
  String? _categoryId;
  ValuationMethod _method = ValuationMethod.nav;

  @override
  void dispose() {
    for (final c in [_name, _isin, _amfi, _symbol]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop<InstrumentInput>(context, (
      categoryId: _categoryId!,
      name: _name.text.trim(),
      isin: _blankToNull(_isin.text),
      amfiCode: _blankToNull(_amfi.text),
      symbol: _blankToNull(_symbol.text),
      method: _method,
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add instrument'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _categoryId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                for (final c in widget.categories)
                  DropdownMenuItem(value: c.id, child: Text(c.name)),
              ],
              validator: (v) => v == null ? 'Required' : null,
              onChanged: (v) => setState(() => _categoryId = v),
            ),
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name'),
              validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
            ),
            TextFormField(
              controller: _isin,
              decoration: const InputDecoration(labelText: 'ISIN'),
            ),
            TextFormField(
              controller: _amfi,
              decoration: const InputDecoration(labelText: 'AMFI code'),
            ),
            TextFormField(
              controller: _symbol,
              decoration: const InputDecoration(labelText: 'Symbol'),
            ),
            DropdownButtonFormField<ValuationMethod>(
              initialValue: _method,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Valuation method'),
              items: [
                for (final m in ValuationMethod.values)
                  DropdownMenuItem(value: m, child: Text(m.wire)),
              ],
              onChanged: (v) => setState(() => _method = v ?? _method),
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
