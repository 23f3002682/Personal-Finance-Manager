import 'package:flutter/material.dart';

import '../../core/dates/local_date.dart';
import '../../features/investments/domain/investment_codes.dart';
import '../../features/investments/domain/models.dart';
import 'investment_labels.dart';

/// What the "Add holding" form collects; the caller stores it.
typedef HoldingInput = ({
  String instrumentId,
  String accountRef,
  LocalDate openedOn,
  int? rateBp,
  Compounding? compounding,
  FdPayout? payout,
  LocalDate? maturityDate,
});

/// Asks for a new holding; null when cancelled. [instruments] are the
/// unarchived ones, in the order to show.
Future<HoldingInput?> askHolding(
  BuildContext context, {
  required List<Instrument> instruments,
  required LocalDate today,
}) => showDialog<HoldingInput>(
  context: context,
  builder: (_) => _HoldingFormDialog(instruments: instruments, today: today),
);

const String _dateError = 'Use YYYY-MM-DD';

class _HoldingFormDialog extends StatefulWidget {
  const _HoldingFormDialog({required this.instruments, required this.today});
  final List<Instrument> instruments;
  final LocalDate today;

  @override
  State<_HoldingFormDialog> createState() => _HoldingFormState();
}

class _HoldingFormState extends State<_HoldingFormDialog> {
  final _form = GlobalKey<FormState>();
  final _accountRef = TextEditingController();
  final _rate = TextEditingController();
  final _maturity = TextEditingController();
  late final _opened = TextEditingController(text: '${widget.today}');
  Instrument? _instrument;
  Compounding? _compounding;
  FdPayout? _payout;

  @override
  void dispose() {
    for (final c in [_accountRef, _rate, _maturity, _opened]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _hasTerms => switch (_instrument?.valuationMethod) {
    ValuationMethod.fdAccrual || ValuationMethod.principal => true,
    _ => false,
  };

  void _save() {
    if (!_form.currentState!.validate()) return;
    final terms = _hasTerms;
    Navigator.pop<HoldingInput>(context, (
      instrumentId: _instrument!.id,
      accountRef: _accountRef.text.trim(),
      openedOn: LocalDate.tryParse(_opened.text.trim())!,
      rateBp: terms ? parseRateBp(_rate.text) : null,
      compounding: terms ? _compounding : null,
      payout: terms ? _payout : null,
      maturityDate: terms && _maturity.text.trim().isNotEmpty
          ? LocalDate.tryParse(_maturity.text.trim())
          : null,
    ));
  }

  List<Widget> _termsFields() => [
    TextFormField(
      controller: _rate,
      decoration: const InputDecoration(labelText: 'Rate %'),
      validator: (v) {
        final text = (v ?? '').trim();
        if (text.isEmpty) return null;
        return parseRateBp(text) == null ? 'Up to 2 decimals, e.g. 7.25' : null;
      },
    ),
    DropdownButtonFormField<Compounding?>(
      initialValue: _compounding,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Compounding'),
      items: [
        const DropdownMenuItem<Compounding?>(child: Text('—')),
        for (final c in Compounding.values)
          DropdownMenuItem<Compounding?>(value: c, child: Text(c.wire)),
      ],
      onChanged: (v) => setState(() => _compounding = v),
    ),
    DropdownButtonFormField<FdPayout?>(
      initialValue: _payout,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Payout'),
      items: [
        const DropdownMenuItem<FdPayout?>(child: Text('—')),
        for (final p in FdPayout.values)
          DropdownMenuItem<FdPayout?>(value: p, child: Text(p.wire)),
      ],
      onChanged: (v) => setState(() => _payout = v),
    ),
    TextFormField(
      controller: _maturity,
      decoration: const InputDecoration(labelText: 'Maturity date'),
      validator: (v) {
        final text = (v ?? '').trim();
        if (text.isEmpty) return null;
        return LocalDate.tryParse(text) == null ? _dateError : null;
      },
    ),
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.instruments.isEmpty) {
      return AlertDialog(
        title: const Text('Add holding'),
        content: const Text('Add an instrument first.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
    }
    return AlertDialog(
      title: const Text('Add holding'),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<Instrument>(
                initialValue: _instrument,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Instrument'),
                items: [
                  for (final i in widget.instruments)
                    DropdownMenuItem(value: i, child: Text(i.name)),
                ],
                validator: (v) => v == null ? 'Required' : null,
                onChanged: (v) => setState(() => _instrument = v),
              ),
              TextFormField(
                controller: _accountRef,
                decoration: const InputDecoration(
                  labelText: 'Account reference',
                ),
              ),
              TextFormField(
                controller: _opened,
                decoration: const InputDecoration(labelText: 'Opened on'),
                validator: (v) => LocalDate.tryParse((v ?? '').trim()) == null
                    ? _dateError
                    : null,
              ),
              if (_hasTerms) ..._termsFields(),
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
