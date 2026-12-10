part of 'layout_table_parser.dart';

// B-7 (TASK-060): some banks centre a multi-line narration on the row's
// date/amount line, so its first line sits *above* that line. This pre-pass
// finds those leading lines so the main loop can give them to the row below
// instead of the row above (or dropping them as unattached).

/// Leading lines of one page: every leading index, and per tx-start index its
/// leading indices top to bottom.
typedef _LeadingLines = ({
  Set<int> leadingIndices,
  Map<int, List<int>> byTxStart,
});

/// Finds the leading lines of every tx start on one page (TASK-060 Decision 2).
_LeadingLines _findLeadingLines(
  List<_ClassifiedLine> classified, {
  required int preTableCount,
  required List<_SummaryMatcher> summaryMatchers,
}) {
  final leadingIndices = <int>{};
  final byTxStart = <int, List<int>>{};
  bool isCandidate(int index) =>
      classified[index].canContinue &&
      _matchSummaryLine(classified[index].line, summaryMatchers) == null;

  int? firstTxStart;
  for (var d = preTableCount; d < classified.length; d++) {
    if (!classified[d].isTxStart) continue;
    final previousTxStart = firstTxStart;
    firstTxStart ??= d;

    var start = d;
    while (start - 1 >= preTableCount && isCandidate(start - 1)) {
      start--;
    }
    final m = d - start;
    if (m == 0) continue;

    final run = [for (var i = start; i < d; i++) classified[i].line];
    final txLine = classified[d].line;

    // g[0] is measured from the line above the run only when a row is pending.
    final p = start - 1;
    final pCounts =
        p >= preTableCount &&
        !classified[p].isHeader &&
        previousTxStart != null &&
        previousTxStart < start;
    final gaps = <double>[
      pCounts ? _lineGap(classified[p].line, run[0]) : double.infinity,
      for (var i = 1; i < m; i++) _lineGap(run[i - 1], run[i]),
      _lineGap(run[m - 1], txLine),
    ];

    // Split at the largest gap (ties go to the larger index), but only when it
    // clearly beats the gap to the tx-start line.
    var j = 0;
    for (var i = 1; i <= m; i++) {
      if (gaps[i] >= gaps[j]) j = i;
    }
    final s = j < m && gaps[j] - gaps[m] >= 0.25 * _lineHeight(run[j]) ? j : m;

    // Keep only the tightly chained tail that reaches the tx-start line.
    var k = m;
    for (var i = m; i > s; i--) {
      if (!_gapFits(gaps[i], run[i - 1])) break;
      k = i - 1;
    }

    if (k == m) continue;
    final indices = [for (var i = start + k; i < d; i++) i];
    leadingIndices.addAll(indices);
    byTxStart[d] = indices;
  }
  return (leadingIndices: leadingIndices, byTxStart: byTxStart);
}

double _lineHeight(ExtractedLine line) => line.bottom - line.top;

/// Vertical gap from [upper] to [lower]; negative when the lines overlap.
double _lineGap(ExtractedLine upper, ExtractedLine lower) =>
    lower.top - upper.bottom;

/// Same rule as `_fitsContinuationGap`: at most 1.5 × the upper line's height.
bool _gapFits(double gap, ExtractedLine upper) =>
    gap <= 1.5 * _lineHeight(upper);
