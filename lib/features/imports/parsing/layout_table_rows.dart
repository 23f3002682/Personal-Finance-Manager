part of 'layout_table_parser.dart';

bool _fitsContinuationGap(ExtractedLine line, _PendingRow pending) =>
    line.top - pending.lastBottom <= 1.5 * pending.lastHeight;

/// Starts a row at the tx-start line [item]. [leadingLines] (top to bottom)
/// sit just above it and prefix its narration, reference and ignore cells.
_PendingRow _startPendingRow(
  _ClassifiedLine item,
  List<LayoutColumn> columns, {
  required int pageNumber,
  required int lineNumber,
  List<_ClassifiedLine> leadingLines = const [],
}) {
  final cells = <String, String>{
    'text': [
      for (final lead in leadingLines) lead.line.text,
      item.line.text,
    ].join('\n'),
  };
  for (var i = 0; i < columns.length; i++) {
    final key = _cellKey(columns[i].field, i);
    cells[key] = _isContinuationField(columns[i].field)
        ? [
            for (final lead in leadingLines) lead.columnTexts[i],
            item.columnTexts[i],
          ].where((text) => text.isNotEmpty).join(' ')
        : item.columnTexts[i];
  }
  final issues = <ImportIssue>[
    if (item.strayWords.isNotEmpty)
      const ImportIssue(
        'misaligned_row',
        'Line has text outside the configured columns.',
      ),
  ];
  return _PendingRow(
    cells: cells,
    page: pageNumber,
    line: lineNumber,
    lastBottom: item.line.bottom,
    lastHeight: item.line.bottom - item.line.top,
    issues: issues,
  );
}

void _appendContinuation(
  _PendingRow pending,
  _ClassifiedLine item,
  List<LayoutColumn> columns,
) {
  for (var i = 0; i < columns.length; i++) {
    final text = item.columnTexts[i];
    if (text.isEmpty) continue;
    final field = columns[i].field;
    if (!_isContinuationField(field)) continue;
    final key = _cellKey(field, i);
    final existing = pending.cells[key] ?? '';
    pending.cells[key] = existing.isEmpty ? text : '$existing $text';
  }
  pending.cells['text'] = '${pending.cells['text']}\n${item.line.text}';
  pending.lastBottom = item.line.bottom;
  pending.lastHeight = item.line.bottom - item.line.top;
}

String _cellKey(LayoutField field, int columnIndex) =>
    field == LayoutField.ignore ? 'pdf:ignore#$columnIndex' : field.name;

bool _isContinuationField(LayoutField field) =>
    field == LayoutField.narration ||
    field == LayoutField.reference ||
    field == LayoutField.ignore;
