part of 'ai_extraction.dart';

/// Page number and 0-based line index for the id `p<page>l<n>`, or null when
/// [id] is malformed or was not sent.
({int pageNumber, int lineIndex})? _headerLineIndex(
  String id,
  MaskedDocument sent,
) {
  final match = _headerId.firstMatch(id);
  if (match == null || !sent.lines.any((line) => line.id == id)) return null;
  final page = int.tryParse(match[1]!);
  final n = int.tryParse(match[2]!);
  if (page == null || n == null) return null;
  return (pageNumber: page, lineIndex: n - 1);
}

/// True when [headerIndex] comes before the first line of page [pageNumber]
/// whose text in the proposed date column parses as a date and that holds an
/// amount in a debit, credit, amount or balance column (or no line there
/// does), so a line inside or below the table cannot become the header while
/// a dated preamble line without an amount does not bound it (P2-9).
/// False when [doc] has no such page.
bool _headerIsAboveFirstDatedLine(
  int pageNumber,
  int headerIndex,
  _Answer parsed,
  ExtractedDocument doc,
) {
  final page = doc.pages.where((p) => p.pageNumber == pageNumber).firstOrNull;
  if (page == null) return false;
  if (headerIndex < 0 || headerIndex >= page.lines.length) return false;
  // Same column order as parseWithLayout, so a word lands in the same column.
  final columns =
      [
        for (final c in parsed.columns)
          LayoutColumn(field: c.field, left: c.left, right: c.right),
      ]..sort((a, b) {
        final byLeft = a.left.compareTo(b.left);
        if (byLeft != 0) return byLeft;
        final byRight = a.right.compareTo(b.right);
        return byRight != 0 ? byRight : a.field.index.compareTo(b.field.index);
      });
  final dateIndex = columns.indexWhere((c) => c.field == LayoutField.date);
  if (dateIndex < 0) return true;
  // A dated line bounds the header only with an amount in one of these.
  const amountFields = {
    LayoutField.debit,
    LayoutField.credit,
    LayoutField.amount,
    LayoutField.balance,
  };
  bool hasAmount(ExtractedLine line) {
    for (var c = 0; c < columns.length; c++) {
      if (!amountFields.contains(columns[c].field)) continue;
      final text = [
        for (final word in line.words)
          if (assignLayoutColumn(word, columns) == c) word.text,
      ].join(' ');
      if (parseStatementAmount(text) != null) return true;
    }
    return false;
  }

  for (var i = 0; i < page.lines.length; i++) {
    final dateText = [
      for (final word in page.lines[i].words)
        if (assignLayoutColumn(word, columns) == dateIndex) word.text,
    ].join(' ');
    if (dateText.isEmpty) continue;
    final date = parseStatementDate(
      dateText,
      order: DateOrder.dayFirst,
      twoDigitYearCentury: parsed.twoDigitYear ? 2000 : null,
      allowTrailingTime: parsed.dateHasTime,
    );
    if (date != null && hasAmount(page.lines[i])) {
      return headerIndex < i;
    }
  }
  return true;
}

/// True when the masked header line [id] holds at least two words the
/// structure masker left readable (every letter run is a kept word).
bool _hasTwoKeptWords(String id, MaskedDocument sent) {
  final line = sent.lines.firstWhere((l) => l.id == id);
  var kept = 0;
  for (final word in line.words) {
    final runs = _letterRun.allMatches(word.text).toList();
    if (runs.isNotEmpty &&
        runs.every((run) => MaskingService.isKeptWord(run[0]!))) {
      kept++;
    }
  }
  return kept >= 2;
}

/// True when a line between the first and last row-start line of a page is
/// not a row start yet holds both a date and a decimal or grouped amount.
///
/// `parseWithLayout` records `sourceLine` as `i + 1`, where `i` is the 0-based
/// index into `ExtractedPage.lines`; so the line index here is
/// `sourceLine - 1`.
bool _hasUncoveredLine(ExtractedDocument doc, ParsedStatement statement) {
  for (final page in doc.pages) {
    final starts = <int>{
      for (final row in statement.rows)
        if (row.sourcePage == page.pageNumber && row.sourceLine != null)
          row.sourceLine! - 1,
    };
    if (starts.isEmpty) continue;
    final first = starts.reduce((a, b) => a < b ? a : b);
    final last = starts.reduce((a, b) => a > b ? a : b);
    for (var i = first; i <= last && i < page.lines.length; i++) {
      if (i < 0 || starts.contains(i)) continue;
      if (looksLikeTransactionLine(page.lines[i])) return true;
    }
  }
  return false;
}
