import 'dart:math' as math;

import '../domain/extracted_document.dart';
import '../domain/pdf_layout.dart';
import 'header_vocabulary.dart';
import 'layout_table_parser.dart';
import 'statement_values.dart';

/// Splits up to [maxLines] extracted [lines] into cells matching [columns].
List<List<String>> previewCells(
  List<ExtractedLine> lines,
  List<LayoutColumn> columns, {
  int maxLines = 8,
}) {
  if (maxLines <= 0 || lines.isEmpty) return const [];
  final rows = <List<String>>[];
  for (final line in lines.take(maxLines)) {
    if (columns.isEmpty) {
      rows.add(const []);
      continue;
    }
    final buckets = [for (var i = 0; i < columns.length; i++) <String>[]];
    for (final word in line.words) {
      final index = assignLayoutColumn(word, columns);
      if (index != null) buckets[index].add(word.text);
    }
    rows.add([for (final words in buckets) words.join(' ')]);
  }
  return rows;
}

/// Proposes left-to-right column ranges and fields from a PDF page header and
/// its following date-led rows for offline column assignment.
List<LayoutColumn> proposeColumns(
  ExtractedDocument doc, {
  required int pageNumber,
  required int headerLineIndex,
}) {
  final page = _findPage(doc, pageNumber);
  if (page == null ||
      page.lines.isEmpty ||
      headerLineIndex < 0 ||
      headerLineIndex >= page.lines.length) {
    return const [];
  }

  final headerLine = page.lines[headerLineIndex];
  final intervals = <_Interval>[];
  _addLineIntervals(headerLine, intervals);

  for (var i = headerLineIndex + 1; i < page.lines.length; i++) {
    final line = page.lines[i];
    if (_isProposalDataLine(line)) {
      _addLineIntervals(line, intervals);
    }
  }
  if (intervals.isEmpty) return const [];

  intervals.sort((a, b) {
    final byLeft = a.left.compareTo(b.left);
    if (byLeft != 0) return byLeft;
    return a.right.compareTo(b.right);
  });

  final clusters = <_Interval>[intervals.first];
  for (var i = 1; i < intervals.length; i++) {
    final current = clusters.last;
    final next = intervals[i];
    if (next.left - current.right < 2.0) {
      current.right = math.max(current.right, next.right);
    } else {
      clusters.add(_Interval(next.left, next.right));
    }
  }

  final bounds = [
    for (final cluster in clusters)
      _Interval(
        math.max(0.0, cluster.left - 1.0),
        math.min(14400.0, cluster.right + 1.0),
      ),
  ];

  // Neighbour clusters are >= 2 pt apart, so +/-1 padding at most meets cleanly;
  // midpoint clamping still guards IEEE-754 rounding near exact 2 pt gaps.
  for (var i = 1; i < bounds.length; i++) {
    if (bounds[i].left < bounds[i - 1].right) {
      final mid = (bounds[i - 1].right + bounds[i].left) / 2.0;
      bounds[i - 1].right = mid;
      bounds[i].left = mid;
    }
  }

  final headerWords = _sortedFiniteWords(headerLine);
  final seenFields = <LayoutField>{};
  final result = <LayoutColumn>[];

  for (var i = 0; i < clusters.length; i++) {
    final bound = bounds[i];
    if (bound.left >= bound.right ||
        bound.left < 0.0 ||
        bound.right > 14400.0) {
      continue;
    }
    final cluster = clusters[i];
    final wordsInCluster = [
      for (final word in headerWords)
        if (_wordCenter(word) >= cluster.left &&
            _wordCenter(word) <= cluster.right)
          word.text,
    ];
    var field = _matchHeaderField(wordsInCluster);
    if (field != LayoutField.ignore && !seenFields.add(field)) {
      field = LayoutField.ignore;
    }
    result.add(
      LayoutColumn(field: field, left: bound.left, right: bound.right),
    );
  }

  return result;
}

final class _Interval {
  _Interval(this.left, this.right);

  double left;
  double right;
}

ExtractedPage? _findPage(ExtractedDocument doc, int pageNumber) {
  for (final page in doc.pages) {
    if (page.pageNumber == pageNumber) return page;
  }
  return null;
}

bool _isProposalDataLine(ExtractedLine line) {
  final words = _sortedFiniteWords(line);
  if (words.isEmpty) return false;
  final firstWord = words.first.text.trim();
  if (firstWord.isEmpty) return false;
  return parseStatementDate(firstWord, order: DateOrder.dayFirst) != null ||
      _datePrefixPattern.hasMatch(firstWord);
}

void _addLineIntervals(ExtractedLine line, List<_Interval> out) {
  for (final word in line.words) {
    if (!word.left.isFinite || !word.right.isFinite) continue;
    final rawLeft = math.min(word.left, word.right).clamp(0.0, 14400.0);
    final rawRight = math.max(word.left, word.right).clamp(0.0, 14400.0);
    out.add(_Interval(rawLeft.toDouble(), rawRight.toDouble()));
  }
}

List<ExtractedWord> _sortedFiniteWords(ExtractedLine line) {
  final words = [
    for (final word in line.words)
      if (word.left.isFinite && word.right.isFinite) word,
  ];
  words.sort((a, b) {
    final byLeft = a.left.compareTo(b.left);
    if (byLeft != 0) return byLeft;
    final byRight = a.right.compareTo(b.right);
    if (byRight != 0) return byRight;
    final byTop = a.top.compareTo(b.top);
    if (byTop != 0) return byTop;
    return a.text.compareTo(b.text);
  });
  return words;
}

double _wordCenter(ExtractedWord word) =>
    ((word.left + word.right) / 2.0).clamp(0.0, 14400.0).toDouble();

LayoutField _matchHeaderField(List<String> words) {
  if (words.isEmpty) return LayoutField.ignore;
  final normalized = words
      .join(' ')
      .trim()
      .replaceAll(_whitespaceRun, ' ')
      .toLowerCase();
  if (normalized.isEmpty) return LayoutField.ignore;
  final tokens = normalized.split(' ');
  final fieldsByName = LayoutField.values.asNameMap();

  for (var len = tokens.length; len >= 1; len--) {
    for (var start = 0; start <= tokens.length - len; start++) {
      final phrase = tokens.sublist(start, start + len).join(' ');
      final matched = statementHeaderSynonyms[phrase];
      if (matched == null) continue;
      return fieldsByName[matched] ?? LayoutField.ignore;
    }
  }
  return LayoutField.ignore;
}

final _datePrefixPattern = RegExp(r'^\d{1,2}[/.-]');
final _whitespaceRun = RegExp(r'\s+');
