import 'package:flutter/material.dart';

import '../features/imports/domain/pdf_layout.dart';

/// Mutable UI draft for one PDF column range in the layout editor.
final class PdfColumnDraft {
  PdfColumnDraft({required this.field, String from = '', String to = ''})
    : fromCtrl = TextEditingController(text: from),
      toCtrl = TextEditingController(text: to);

  factory PdfColumnDraft.fromColumn(LayoutColumn column) => PdfColumnDraft(
    field: column.field,
    from: column.left.toStringAsFixed(1),
    to: column.right.toStringAsFixed(1),
  );

  LayoutField field;
  final TextEditingController fromCtrl;
  final TextEditingController toCtrl;

  void dispose() {
    fromCtrl.dispose();
    toCtrl.dispose();
  }
}

/// Returns the user-facing dropdown label for [field].
String layoutFieldLabel(LayoutField field) => switch (field) {
  LayoutField.date => 'Date',
  LayoutField.valueDate => 'Value date',
  LayoutField.narration => 'Description',
  LayoutField.reference => 'Reference',
  LayoutField.debit => 'Debit',
  LayoutField.credit => 'Credit',
  LayoutField.amount => 'Amount',
  LayoutField.direction => 'Dr/Cr',
  LayoutField.balance => 'Balance',
  LayoutField.ignore => 'Ignore',
};

/// Column range editor rows and live 8-line cell preview table.
class PdfLayoutColumnEditor extends StatelessWidget {
  const PdfLayoutColumnEditor({
    super.key,
    required this.columns,
    required this.previewColumns,
    required this.previewRows,
    required this.previewMessage,
    required this.busy,
    required this.onAddColumn,
    required this.onRemoveColumn,
    required this.onFieldChanged,
    required this.onRangeChanged,
  });

  final List<PdfColumnDraft> columns;
  final List<LayoutColumn> previewColumns;
  final List<List<String>>? previewRows;
  final String? previewMessage;
  final bool busy;
  final VoidCallback onAddColumn;
  final ValueChanged<int> onRemoveColumn;
  final void Function(int index, LayoutField field) onFieldChanged;
  final VoidCallback onRangeChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Columns',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            OutlinedButton.icon(
              onPressed: busy ? null : onAddColumn,
              icon: const Icon(Icons.add),
              label: const Text('Add column'),
            ),
          ],
        ),
        for (var i = 0; i < columns.length; i++) _columnCard(context, i),
        const SizedBox(height: 4),
        Text(
          'Preview (first 8 data lines)',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (previewMessage != null)
          Text(previewMessage!)
        else if (previewRows != null && previewColumns.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columnSpacing: 12,
              horizontalMargin: 8,
              columns: [
                for (final col in previewColumns)
                  DataColumn(label: Text(layoutFieldLabel(col.field))),
              ],
              rows: [
                for (final row in previewRows!)
                  DataRow(
                    cells: [for (final cell in row) DataCell(Text(cell))],
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _columnCard(BuildContext context, int index) {
    final col = columns[index];
    final dropdown = DropdownButtonFormField<LayoutField>(
      key: ValueKey('pdf-col-field-$index-${col.field.name}'),
      initialValue: col.field,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Field'),
      items: [
        for (final f in LayoutField.values)
          DropdownMenuItem(
            value: f,
            child: Text(layoutFieldLabel(f), overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: busy
          ? null
          : (value) {
              if (value != null) onFieldChanged(index, value);
            },
    );
    final fromField = TextField(
      controller: col.fromCtrl,
      enabled: !busy,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: const InputDecoration(labelText: 'from'),
      onChanged: (_) => onRangeChanged(),
    );
    final toField = TextField(
      controller: col.toCtrl,
      enabled: !busy,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: const InputDecoration(labelText: 'to'),
      onChanged: (_) => onRangeChanged(),
    );
    final removeBtn = IconButton(
      tooltip: 'Remove column',
      icon: const Icon(Icons.delete_outline),
      onPressed: busy ? null : () => onRemoveColumn(index),
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 520) {
              return Row(
                spacing: 8,
                children: [
                  Expanded(flex: 3, child: dropdown),
                  Expanded(flex: 2, child: fromField),
                  Expanded(flex: 2, child: toField),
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
                    Expanded(child: dropdown),
                    removeBtn,
                  ],
                ),
                Row(
                  spacing: 8,
                  children: [
                    Expanded(child: fromField),
                    Expanded(child: toField),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
