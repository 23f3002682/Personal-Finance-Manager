part of 'layout_table_parser.dart';

final class _SummaryMatcher {
  const _SummaryMatcher({required this.label, required this.field});

  final String label;
  final String field;
}

final class _SummaryMatch {
  const _SummaryMatch({
    required this.field,
    required this.start,
    required this.end,
    required this.valueText,
    required this.hadColon,
  });

  final String field;
  final int start;
  final int end;
  final String valueText;
  final bool hadColon;
}

List<_SummaryMatcher> _buildSummaryMatchers(Map<String, String> summaryLabels) {
  final seen = <String>{};
  final matchers = <_SummaryMatcher>[];
  for (final entry in summaryLabels.entries) {
    final normalized = _normalizeSummaryLabel(entry.key);
    if (normalized.isEmpty || !seen.add(normalized)) continue;
    matchers.add(_SummaryMatcher(label: normalized, field: entry.value));
  }
  matchers.sort((a, b) {
    final byLen = b.label.length.compareTo(a.label.length);
    if (byLen != 0) return byLen;
    final byLabel = a.label.compareTo(b.label);
    if (byLabel != 0) return byLabel;
    return a.field.compareTo(b.field);
  });
  return matchers;
}

_SummaryMatch? _matchSummaryLine(
  ExtractedLine line,
  List<_SummaryMatcher> matchers,
) {
  final matches = _matchSummaryLineAll(line, matchers);
  return matches.isEmpty ? null : matches.first;
}

List<_SummaryMatch> _matchSummaryLineAll(
  ExtractedLine line,
  List<_SummaryMatcher> matchers,
) {
  if (matchers.isEmpty) return const [];
  final rawCollapsed = _collapseWhitespace(line.text);
  if (rawCollapsed.isEmpty) return const [];
  final lower = rawCollapsed.toLowerCase();

  final spans = <({String field, int start, int end})>[];
  for (final matcher in matchers) {
    final start = _findBoundedMatch(lower, matcher.label, occupied: spans);
    if (start == null) continue;
    spans.add((
      field: matcher.field,
      start: start,
      end: start + matcher.label.length,
    ));
  }
  if (spans.isEmpty) return const [];
  spans.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    if (byStart != 0) return byStart;
    final byEnd = a.end.compareTo(b.end);
    return byEnd != 0 ? byEnd : a.field.compareTo(b.field);
  });

  final matches = <_SummaryMatch>[];
  for (var i = 0; i < spans.length; i++) {
    final span = spans[i];
    final nextStart = i + 1 < spans.length
        ? spans[i + 1].start
        : rawCollapsed.length;
    var slice = rawCollapsed.substring(span.end, nextStart).trimLeft();
    final hadColon = slice.startsWith(':');
    if (hadColon) {
      slice = slice.substring(1).trimLeft();
    }
    matches.add(
      _SummaryMatch(
        field: span.field,
        start: span.start,
        end: span.end,
        valueText: slice,
        hadColon: hadColon,
      ),
    );
  }
  return matches;
}

bool _isSummaryDataLine(ExtractedLine line, List<_SummaryMatcher> matchers) {
  final matches = _matchSummaryLineAll(line, matchers);
  for (final match in matches) {
    if (match.hadColon || _asciiDigit.hasMatch(match.valueText)) return true;
  }
  return false;
}

int? _findBoundedMatch(
  String text,
  String pattern, {
  required List<({String field, int start, int end})> occupied,
}) {
  var searchFrom = 0;
  while (searchFrom <= text.length - pattern.length) {
    final index = text.indexOf(pattern, searchFrom);
    if (index < 0) return null;
    final end = index + pattern.length;
    final leftOk = index == 0 || !_isWordChar(text.codeUnitAt(index - 1));
    final rightOk = end == text.length || !_isWordChar(text.codeUnitAt(end));
    final overlaps = occupied.any((s) => index < s.end && end > s.start);
    if (leftOk && rightOk && !overlaps) {
      return index;
    }
    searchFrom = index + 1;
  }
  return null;
}

bool _isWordChar(int codeUnit) {
  final isLower = codeUnit >= 0x61 && codeUnit <= 0x7a;
  final isUpper = codeUnit >= 0x41 && codeUnit <= 0x5a;
  final isDigit = codeUnit >= 0x30 && codeUnit <= 0x39;
  return isLower || isUpper || isDigit;
}

String _normalizeSummaryLabel(String value) {
  var normalized = _collapseLower(value);
  while (normalized.endsWith(':')) {
    normalized = normalized.substring(0, normalized.length - 1).trimRight();
  }
  return normalized;
}
