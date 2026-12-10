/// Provider-independent representation of text extracted from a statement.
///
/// Coordinates use a **top-left origin, y increasing downwards**, in PDF points
/// (1/72 inch). This file is pure Dart (no Flutter, no pdfrx) so parsers and
/// the CLI probe can use it anywhere.
library;

/// One word with its bounding box.
final class ExtractedWord {
  const ExtractedWord({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => left / 2 + right / 2;
  double get centerY => top / 2 + bottom / 2;

  /// Runtime validation also covers words built with the const constructor.
  void validateGeometry() {
    if (text.trim().isEmpty ||
        !left.isFinite ||
        !top.isFinite ||
        !right.isFinite ||
        !bottom.isFinite ||
        left < 0 ||
        top < 0 ||
        right <= left ||
        bottom <= top) {
      throw ArgumentError(
        'A word needs text and finite, positive-area geometry.',
      );
    }
  }

  @override
  String toString() => 'ExtractedWord("$text" @ $left,$top)';
}

/// A visual line: words sharing (approximately) the same baseline.
final class ExtractedLine {
  ExtractedLine(List<ExtractedWord> words)
    : words = List<ExtractedWord>.unmodifiable(
        <ExtractedWord>[...words]..sort((a, b) => a.left.compareTo(b.left)),
      ) {
    if (words.isEmpty) {
      throw ArgumentError('A line needs at least one word');
    }
    for (final word in words) {
      word.validateGeometry();
    }
  }

  final List<ExtractedWord> words;

  String get text => words.map((w) => w.text).join(' ');
  double get left => words.first.left;
  double get right => words.map((w) => w.right).reduce((a, b) => a > b ? a : b);
  double get top => words.map((w) => w.top).reduce((a, b) => a < b ? a : b);
  double get bottom =>
      words.map((w) => w.bottom).reduce((a, b) => a > b ? a : b);
  double get centerY => top / 2 + bottom / 2;

  /// Text of the words whose horizontal centre lies in `[from, to)`.
  String textBetween(double from, double to) => words
      .where((w) => w.centerX >= from && w.centerX < to)
      .map((w) => w.text)
      .join(' ');

  @override
  String toString() => text;
}

final class ExtractedPage {
  ExtractedPage({
    required this.pageNumber,
    required this.width,
    required this.height,
    required List<ExtractedLine> lines,
  }) : lines = List.unmodifiable(lines) {
    if (pageNumber <= 0 ||
        !width.isFinite ||
        !height.isFinite ||
        width <= 0 ||
        height <= 0) {
      throw ArgumentError(
        'A page needs a positive number and finite dimensions.',
      );
    }
    for (final line in lines) {
      for (final word in line.words) {
        word.validateGeometry();
        if (word.right > width || word.bottom > height) {
          throw ArgumentError('Word geometry lies outside the page.');
        }
      }
    }
  }

  /// 1-based.
  final int pageNumber;
  final double width;
  final double height;

  /// Lines ordered top to bottom.
  final List<ExtractedLine> lines;

  String get text => lines.map((l) => l.text).join('\n');
}

final class ExtractedDocument {
  ExtractedDocument({
    required this.sourceName,
    required List<ExtractedPage> pages,
  }) : pages = List.unmodifiable(pages);

  final String sourceName;
  final List<ExtractedPage> pages;

  Iterable<ExtractedLine> get allLines => pages.expand((p) => p.lines);

  String get fullText => pages.map((p) => p.text).join('\n');

  int get characterCount =>
      allLines.fold<int>(0, (sum, l) => sum + l.text.length);

  /// True when (almost) no text was found — typically a scanned/image PDF,
  /// which the importer does not support.
  bool get hasTextLayer => characterCount >= 20;
}

/// Builds lines from loose words by clustering on vertical centre.
///
/// A word joins the current line when its centre is within [tolerance] ×
/// (word height) of the line's running centre.
List<ExtractedLine> groupWordsIntoLines(
  List<ExtractedWord> words, {
  double tolerance = 0.5,
}) {
  if (!tolerance.isFinite || tolerance < 0) {
    throw ArgumentError('Line tolerance must be finite and nonnegative.');
  }
  for (final word in words) {
    word.validateGeometry();
    if (!(word.height * tolerance).isFinite) {
      throw ArgumentError('The line grouping limit must be finite.');
    }
  }
  if (words.isEmpty) return const [];
  final sorted = [...words]
    ..sort((a, b) {
      final byY = a.centerY.compareTo(b.centerY);
      return byY != 0 ? byY : a.left.compareTo(b.left);
    });

  final lines = <List<ExtractedWord>>[];
  var currentCenter = 0.0;
  for (final word in sorted) {
    if (lines.isEmpty) {
      lines.add([word]);
      currentCenter = word.centerY;
      continue;
    }
    final limit = word.height * tolerance;
    if ((word.centerY - currentCenter).abs() <= limit) {
      final current = lines.last..add(word);
      currentCenter += (word.centerY - currentCenter) / current.length;
    } else {
      lines.add([word]);
      currentCenter = word.centerY;
    }
  }
  return lines.map(ExtractedLine.new).toList(growable: false);
}
