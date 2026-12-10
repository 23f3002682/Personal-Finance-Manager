/// Where a PDF statement's transaction table starts (TASK-060).
///
/// Real statements can open with cover pages (account summary, disclaimers)
/// before the table. These helpers are pure Dart and layout-free.
library;

import '../domain/extracted_document.dart';
import 'header_vocabulary.dart';
import 'statement_values.dart';

/// Position of the transaction table's column-heading line.
final class TableStart {
  /// Creates a table start at [lineIndex] on page [pageNumber].
  const TableStart({required this.pageNumber, required this.lineIndex});

  /// [ExtractedPage.pageNumber] of the heading line.
  final int pageNumber;

  /// 0-based index into that page's lines.
  final int lineIndex;

  @override
  bool operator ==(Object other) =>
      other is TableStart &&
      other.pageNumber == pageNumber &&
      other.lineIndex == lineIndex;

  @override
  int get hashCode => Object.hash(pageNumber, lineIndex);

  @override
  String toString() => 'TableStart(page $pageNumber, line $lineIndex)';
}

/// The page number most likely to hold the start of the transaction table.
///
/// The earliest page with a header-like line followed by a transaction-looking
/// line wins; then the earliest page with any transaction-looking line; then
/// the earliest non-empty page; then the first page. Throws [ArgumentError]
/// when [doc] has no pages.
int suggestTableStartPage(ExtractedDocument doc) {
  if (doc.pages.isEmpty) {
    throw ArgumentError('The document has no pages.');
  }
  // Earliest, not "most rows": a later page would push real rows into the
  // pre-table region of parseWithLayout.
  for (final page in doc.pages) {
    final headerIndex = page.lines.indexWhere(_isHeaderLike);
    if (headerIndex < 0) continue;
    for (var i = headerIndex + 1; i < page.lines.length; i++) {
      if (looksLikeTransactionLine(page.lines[i])) return page.pageNumber;
    }
  }
  for (final page in doc.pages) {
    if (page.lines.any(looksLikeTransactionLine)) return page.pageNumber;
  }
  for (final page in doc.pages) {
    if (page.lines.isNotEmpty) return page.pageNumber;
  }
  return doc.pages.first.pageNumber;
}

/// True when [line] holds a date (up to 3 words, [order] (day first by
/// default), century 2000, optional trailing time) and an amount containing
/// `.` or `,`.
bool looksLikeTransactionLine(
  ExtractedLine line, {
  DateOrder order = DateOrder.dayFirst,
}) {
  var hasDate = false;
  var hasAmount = false;
  final words = line.words;
  bool isDate(String text) =>
      parseStatementDate(
        text,
        order: order,
        twoDigitYearCentury: 2000,
        allowTrailingTime: true,
      ) !=
      null;
  for (var i = 0; i < words.length; i++) {
    final token = words[i].text;
    // A date may be split over two or three words ("02 Apr 2025").
    if (!hasDate &&
        (isDate(token) ||
            (i + 1 < words.length && isDate('$token ${words[i + 1].text}')) ||
            (i + 2 < words.length &&
                isDate('$token ${words[i + 1].text} ${words[i + 2].text}')))) {
      hasDate = true;
    }
    if (!hasAmount &&
        (token.contains('.') || token.contains(',')) &&
        parseStatementAmount(token) != null) {
      hasAmount = true;
    }
    if (hasDate && hasAmount) return true;
  }
  return false;
}

/// At least two greedy longest-phrase matches against
/// [statementHeaderSynonyms] (no layout synonyms).
bool _isHeaderLike(ExtractedLine line) {
  final words = line.words;
  var matches = 0;
  var i = 0;
  while (i < words.length) {
    var matchedLen = 0;
    final remaining = words.length - i;
    final limit = _maxHeaderPhraseWords < remaining
        ? _maxHeaderPhraseWords
        : remaining;
    for (var n = limit; n >= 1; n--) {
      final phrase = words
          .sublist(i, i + n)
          .map((w) => w.text)
          .join(' ')
          .trim()
          .replaceAll(_whitespace, ' ')
          .toLowerCase();
      if (statementHeaderSynonyms.containsKey(phrase)) {
        matchedLen = n;
        break;
      }
    }
    if (matchedLen > 0) {
      matches++;
      if (matches >= 2) return true;
      i += matchedLen;
    } else {
      i++;
    }
  }
  return false;
}

final _whitespace = RegExp(r'\s+');

final int _maxHeaderPhraseWords = statementHeaderSynonyms.keys.fold(1, (
  longest,
  key,
) {
  final count = key.trim().split(_whitespace).length;
  return count > longest ? count : longest;
});
