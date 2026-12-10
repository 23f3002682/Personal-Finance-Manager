part of 'pdf_layout_screen.dart';

final _whitespaceRun = RegExp(r'\s+');

List<LayoutColumn>? _tryBuildColumns(List<PdfColumnDraft> colRows) {
  final cols = <LayoutColumn>[];
  for (final row in colRows) {
    final left = double.tryParse(row.fromCtrl.text.trim());
    final right = double.tryParse(row.toCtrl.text.trim());
    if (left == null || right == null) return null;
    try {
      cols.add(LayoutColumn(field: row.field, left: left, right: right));
    } on FormatException {
      return null;
    }
  }
  return cols;
}

({PdfLayout? layout, String? error}) _buildValidatedLayout(
  List<PdfColumnDraft> colRows,
  PdfLayoutOptionsDraft options,
) {
  final cols = _tryBuildColumns(colRows);
  if (cols == null) {
    return (
      layout: null,
      error: 'The columns are not valid: Check the columns.',
    );
  }
  final validationError = _validateLayoutDraft(cols, options);
  if (validationError != null) {
    return (layout: null, error: validationError);
  }
  try {
    return (
      layout: PdfLayout(
        statementType: options.statementType,
        columns: cols,
        dateOrder: options.dateOrder,
        twoDigitYearCentury: options.twoDigit20xx ? 2000 : null,
        dateHasTime: options.dateHasTime,
        newestFirst: options.newestFirst,
        unsignedAmountMeans: options.unsignedAmountMeans,
        summaryLabels: {
          for (final s in options.summaryRows)
            s.labelCtrl.text.trim(): s.target,
        },
      ),
      error: null,
    );
  } on FormatException {
    return (layout: null, error: _describeLayoutError(cols));
  }
}

bool _hasColumnOverlap(List<LayoutColumn> cols) {
  final sorted = [...cols]..sort((a, b) => a.left.compareTo(b.left));
  for (var i = 0; i + 1 < sorted.length; i++) {
    if (sorted[i + 1].left < sorted[i].right) return true;
  }
  return false;
}

String? _validateLayoutDraft(
  List<LayoutColumn> cols,
  PdfLayoutOptionsDraft options,
) {
  final seenLabels = <String>{};
  for (final row in options.summaryRows) {
    final label = row.labelCtrl.text.trim();
    if (label.isEmpty) return 'A summary label is empty.';
    if (!seenLabels.add(label.toLowerCase())) {
      return 'Each summary label can be used once.';
    }
  }
  final amountCount = cols.where((c) => c.field == LayoutField.amount).length;
  final hasDebitOrCredit = cols.any(
    (c) => c.field == LayoutField.debit || c.field == LayoutField.credit,
  );
  if (amountCount > 0 && hasDebitOrCredit) {
    return 'Use either an Amount column or Debit and Credit columns.';
  }
  if (options.unsignedAmountMeans != null && amountCount != 1) {
    return '"Unsigned amount means" needs a single Amount column.';
  }
  return null;
}

String _describeLayoutError(List<LayoutColumn> cols) {
  final reasons = <String>[];
  if (_hasColumnOverlap(cols)) {
    reasons.add('Columns must not overlap.');
  }
  if (!cols.any((c) => c.field == LayoutField.date)) {
    reasons.add('Select a Date column.');
  }
  if (!cols.any((c) => c.field == LayoutField.narration)) {
    reasons.add('Select a Description column.');
  }
  final hasAmount = cols.any((c) => c.field == LayoutField.amount);
  final hasDebitOrCredit = cols.any(
    (c) => c.field == LayoutField.debit || c.field == LayoutField.credit,
  );
  if (!hasAmount && !hasDebitOrCredit) {
    reasons.add('Select Amount or Debit/Credit.');
  }
  if (reasons.isEmpty) {
    reasons.add('Check the columns.');
  }
  return 'The columns are not valid: ${reasons.join(' ')}';
}

/// Fills the drafts from [profile] and finds the page and line holding its
/// signature: the first match in page order, else line 0 of the initial page.
({int pageNumber, int? headerLineIndex}) _prefillFromProfile(
  BankProfile profile,
  List<PdfColumnDraft> colRows,
  PdfLayoutOptionsDraft options,
  List<IntakePdfPage> pages,
  int initialPageNumber,
) {
  final layout = profile.pdfLayout;
  if (layout == null) {
    return (pageNumber: initialPageNumber, headerLineIndex: null);
  }
  for (final old in colRows) {
    old.dispose();
  }
  colRows
    ..clear()
    ..addAll([
      for (final col in layout.columns) PdfColumnDraft.fromColumn(col),
    ]);
  options
    ..statementType = layout.statementType
    ..dateOrder = layout.dateOrder
    ..twoDigit20xx = layout.twoDigitYearCentury == 2000
    ..dateHasTime = layout.dateHasTime
    ..newestFirst = layout.newestFirst
    ..unsignedAmountMeans = layout.unsignedAmountMeans;
  for (final old in options.summaryRows) {
    old.dispose();
  }
  options.summaryRows
    ..clear()
    ..addAll([
      for (final entry in layout.summaryLabels.entries)
        PdfSummaryDraft()
          ..labelCtrl.text = entry.key
          ..target = entry.value,
    ]);
  final sig = profile.signature;
  if (sig.isNotEmpty) {
    for (final page in pages) {
      final match = page.lines.indexWhere(
        (line) => normalizeSignature(line.trim().split(_whitespaceRun)) == sig,
      );
      if (match >= 0) {
        return (pageNumber: page.pageNumber, headerLineIndex: match);
      }
    }
  }
  final initial = pages.firstWhere((p) => p.pageNumber == initialPageNumber);
  return (
    pageNumber: initialPageNumber,
    headerLineIndex: initial.lines.isEmpty ? null : 0,
  );
}
