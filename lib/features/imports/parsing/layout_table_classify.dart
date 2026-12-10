part of 'layout_table_parser.dart';

_ClassifiedLine _classifyLine(
  ExtractedLine line, {
  required List<LayoutColumn> columns,
  required int dateColIndex,
  required PdfLayout layout,
  required int maxHeaderWords,
  required List<_SummaryMatcher> summaryMatchers,
}) {
  final buckets = [for (var i = 0; i < columns.length; i++) <ExtractedWord>[]];
  final strayWords = <ExtractedWord>[];
  for (final word in line.words) {
    final columnIndex = assignLayoutColumn(word, columns);
    if (columnIndex == null) {
      strayWords.add(word);
    } else {
      buckets[columnIndex].add(word);
    }
  }

  final columnTexts = [
    for (final words in buckets) words.map((w) => w.text).join(' '),
  ];
  var onlyContinuationFields = strayWords.isEmpty;
  var hasFinancialColumnText = false;
  var hasFinancialAmount = false;
  final financialColumnWords = <ExtractedWord>[];
  for (var i = 0; i < columns.length; i++) {
    if (buckets[i].isEmpty) continue;
    final field = columns[i].field;
    if (field != LayoutField.narration &&
        field != LayoutField.reference &&
        field != LayoutField.ignore) {
      onlyContinuationFields = false;
    }
    if (_isFinancialField(field)) {
      hasFinancialColumnText = true;
      financialColumnWords.addAll(buckets[i]);
      if (!hasFinancialAmount &&
          _isFinancialColumnAmount(columnTexts[i], layout)) {
        hasFinancialAmount = true;
      }
    }
  }

  final dateWords = buckets[dateColIndex];
  final dateText = columnTexts[dateColIndex];
  final isHeader = _isHeaderLine(
    line,
    layout: layout,
    dateColumnWords: dateWords,
    financialColumnWords: financialColumnWords,
    maxHeaderWords: maxHeaderWords,
    summaryMatchers: summaryMatchers,
  );
  final isTxStart =
      !isHeader &&
      dateText.isNotEmpty &&
      _parseLayoutDate(dateText, layout) != null;

  return _ClassifiedLine(
    line: line,
    columnTexts: columnTexts,
    strayWords: strayWords,
    isHeader: isHeader,
    isTxStart: isTxStart,
    canContinue: !isHeader && !isTxStart && onlyContinuationFields,
    hasFinancialOrStray: hasFinancialColumnText || strayWords.isNotEmpty,
    hasFinancialAmount: hasFinancialAmount,
  );
}

/// Assigns [word] to the first matching [columns] index (or nearest within 3 pt).
int? assignLayoutColumn(ExtractedWord word, List<LayoutColumn> columns) {
  final cx = word.centerX;
  for (var i = 0; i < columns.length; i++) {
    final col = columns[i];
    if (cx >= col.left && cx <= col.right) return i;
  }
  int? nearestIndex;
  var nearestDistance = double.infinity;
  for (var i = 0; i < columns.length; i++) {
    final col = columns[i];
    final distance = cx < col.left ? col.left - cx : cx - col.right;
    if (distance <= 3.0 && distance < nearestDistance) {
      nearestDistance = distance;
      nearestIndex = i;
    }
  }
  return nearestIndex;
}

bool _isHeaderLine(
  ExtractedLine line, {
  required PdfLayout layout,
  required List<ExtractedWord> dateColumnWords,
  required List<ExtractedWord> financialColumnWords,
  required int maxHeaderWords,
  required List<_SummaryMatcher> summaryMatchers,
}) {
  if (_dateColumnHasDate(dateColumnWords, layout)) return false;
  if (financialColumnWords.any((w) => _asciiDigit.hasMatch(w.text))) {
    return false;
  }
  if (_isSummaryDataLine(line, summaryMatchers)) return false;
  var matches = 0;
  var i = 0;
  final words = line.words;
  while (i < words.length) {
    var matchedLen = 0;
    final limit = math.min(maxHeaderWords, words.length - i);
    for (var n = limit; n >= 1; n--) {
      final phrase = _collapseLower(
        words.sublist(i, i + n).map((w) => w.text).join(' '),
      );
      if (layout.headerSynonyms.containsKey(phrase) ||
          statementHeaderSynonyms.containsKey(phrase)) {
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

bool _dateColumnHasDate(List<ExtractedWord> dateWords, PdfLayout layout) {
  if (dateWords.isEmpty) return false;
  final joined = dateWords.map((w) => w.text).join(' ');
  if (_parseLayoutDate(joined, layout) != null) return true;
  for (final word in dateWords) {
    if (_parseLayoutDate(word.text, layout) != null) return true;
  }
  return false;
}
