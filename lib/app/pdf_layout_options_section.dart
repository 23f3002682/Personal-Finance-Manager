import 'package:flutter/material.dart';

import '../features/imports/domain/bank_profile.dart';
import '../features/imports/parsing/statement_values.dart';

const _summaryFieldOptions = [
  ('openingBalance', 'Opening balance'),
  ('closingBalance', 'Closing balance'),
  ('periodStart', 'Period start'),
  ('periodEnd', 'Period end'),
  ('totalDue', 'Total due'),
  ('minimumDue', 'Minimum due'),
  ('dueDate', 'Due date'),
];

/// Mutable UI draft for one summary label mapping row.
final class PdfSummaryDraft {
  final TextEditingController labelCtrl = TextEditingController();
  String target = 'openingBalance';

  void dispose() => labelCtrl.dispose();
}

/// Mutable UI state for PDF layout options and summary labels.
final class PdfLayoutOptionsDraft {
  StatementType statementType = StatementType.bank;
  DateOrder dateOrder = DateOrder.dayFirst;
  bool twoDigit20xx = false;
  bool dateHasTime = false;
  bool newestFirst = false;
  String? unsignedAmountMeans;
  final List<PdfSummaryDraft> summaryRows = [];

  void dispose() {
    for (final row in summaryRows) {
      row.dispose();
    }
  }
}

/// Options and summary-label rows for configuring a [PdfLayout].
class PdfLayoutOptionsSection extends StatelessWidget {
  const PdfLayoutOptionsSection({
    super.key,
    required this.options,
    required this.busy,
    required this.onChanged,
  });

  final PdfLayoutOptionsDraft options;
  final bool busy;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Options', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        DropdownButtonFormField<StatementType>(
          key: ValueKey('pdf-stmt-type-${options.statementType}'),
          initialValue: options.statementType,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Statement type'),
          items: const [
            DropdownMenuItem(value: StatementType.bank, child: Text('Bank')),
            DropdownMenuItem(
              value: StatementType.creditCard,
              child: Text('Credit card'),
            ),
          ],
          onChanged: busy
              ? null
              : (v) {
                  if (v == null) return;
                  options.statementType = v;
                  onChanged();
                },
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<DateOrder>(
          key: ValueKey('pdf-date-order-${options.dateOrder}'),
          initialValue: options.dateOrder,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Date order'),
          items: const [
            DropdownMenuItem(
              value: DateOrder.dayFirst,
              child: Text('Day first'),
            ),
            DropdownMenuItem(
              value: DateOrder.monthFirst,
              child: Text('Month first'),
            ),
          ],
          onChanged: busy
              ? null
              : (v) {
                  if (v == null) return;
                  options.dateOrder = v;
                  onChanged();
                },
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Two-digit years are 20xx'),
          value: options.twoDigit20xx,
          onChanged: busy
              ? null
              : (v) {
                  options.twoDigit20xx = v ?? false;
                  onChanged();
                },
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Dates include a time'),
          value: options.dateHasTime,
          onChanged: busy
              ? null
              : (v) {
                  options.dateHasTime = v ?? false;
                  onChanged();
                },
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Newest row first'),
          value: options.newestFirst,
          onChanged: busy
              ? null
              : (v) {
                  options.newestFirst = v ?? false;
                  onChanged();
                },
        ),
        DropdownButtonFormField<String?>(
          key: ValueKey('pdf-unsigned-${options.unsignedAmountMeans}'),
          initialValue: options.unsignedAmountMeans,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Unsigned amounts mean'),
          items: const [
            DropdownMenuItem(value: null, child: Text('Not applicable')),
            DropdownMenuItem(value: 'debit', child: Text('Debit')),
            DropdownMenuItem(value: 'credit', child: Text('Credit')),
          ],
          onChanged: busy
              ? null
              : (v) {
                  options.unsignedAmountMeans = v;
                  onChanged();
                },
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                'Summary labels',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () {
                      options.summaryRows.add(PdfSummaryDraft());
                      onChanged();
                    },
              icon: const Icon(Icons.add),
              label: const Text('Add label'),
            ),
          ],
        ),
        for (var i = 0; i < options.summaryRows.length; i++)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _summaryRow(i),
          ),
      ],
    );
  }

  Widget _summaryRow(int index) {
    final row = options.summaryRows[index];
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelField = TextField(
          controller: row.labelCtrl,
          enabled: !busy,
          decoration: const InputDecoration(labelText: 'Label text'),
        );
        final targetField = DropdownButtonFormField<String>(
          key: ValueKey('pdf-sum-target-$index-${row.target}'),
          initialValue: row.target,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Field'),
          items: [
            for (final (key, label) in _summaryFieldOptions)
              DropdownMenuItem(value: key, child: Text(label)),
          ],
          onChanged: busy
              ? null
              : (v) {
                  if (v == null) return;
                  row.target = v;
                  onChanged();
                },
        );
        final removeBtn = IconButton(
          tooltip: 'Remove summary label',
          icon: const Icon(Icons.delete_outline),
          onPressed: busy
              ? null
              : () {
                  options.summaryRows.removeAt(index).dispose();
                  onChanged();
                },
        );
        if (constraints.maxWidth >= 520) {
          return Row(
            spacing: 8,
            children: [
              Expanded(child: labelField),
              Expanded(child: targetField),
              removeBtn,
            ],
          );
        }
        return Column(
          spacing: 8,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(child: labelField),
                removeBtn,
              ],
            ),
            targetField,
          ],
        );
      },
    );
  }
}
