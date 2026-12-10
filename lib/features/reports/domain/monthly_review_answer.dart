/// G-02 strict validator for the AI's monthly review answer, the renderer
/// that fills every placeholder with the app's own figure, and the stored
/// JSON codec. Pure Dart.
library;

import 'dart:convert';

import '../../../core/money/money.dart';
import '../../../core/money/money_format.dart';
import '../../ai/domain/ai_client.dart';
import 'insights.dart';
import 'monthly_review.dart';

/// Longest summary kept, in UTF-16 units after trimming.
const int maxReviewSummaryLength = 400;

/// Longest line text kept, in UTF-16 units after trimming.
const int maxReviewLineLength = 240;

/// A validated answer: still placeholders, no figures. Built only by
/// [validateMonthlyReview].
final class MonthlyReviewAnswer {
  MonthlyReviewAnswer._(this.summary, Map<String, String> textByFactId)
    : textByFactId = Map.unmodifiable(textByFactId);

  /// The trimmed summary; it has no placeholders.
  final String summary;

  /// Trimmed line text per answered insight fact id.
  final Map<String, String> textByFactId;
}

/// One rendered sentence about `insights.shown[insightIndex]`.
final class RenderedReviewLine {
  /// Creates a line.
  const RenderedReviewLine({
    required this.insightIndex,
    required this.code,
    required this.text,
  });

  /// Index in the month's shown insights.
  final int insightIndex;

  /// That insight's code.
  final InsightCode code;

  /// The sentence with every placeholder filled.
  final String text;
}

/// The review as shown: a summary and lines sorted by insight index.
final class RenderedMonthlyReview {
  /// Creates a review; [lines] is copied unmodifiable.
  RenderedMonthlyReview({
    required this.summary,
    required List<RenderedReviewLine> lines,
  }) : lines = List.unmodifiable(lines);

  /// One or two sentences about the month.
  final String summary;

  /// Sentences about some of the shown insights, by insight index.
  final List<RenderedReviewLine> lines;
}

final RegExp _placeholder = RegExp(r'\{([a-zA-Z]+)\}');
final RegExp _digit = RegExp(r'\p{Nd}', unicode: true);
final Map<String, ReviewPlaceholder> _placeholderByName = ReviewPlaceholder
    .values
    .asNameMap();

Never _malformed() => throw const AiException(AiErrorCode.malformed);

/// Checks [answer] strictly against [request]; throws
/// `AiException(malformed)` on anything unexpected. Missing lines are allowed.
MonthlyReviewAnswer validateMonthlyReview(
  Map<String, Object?> answer,
  MonthlyReviewRequest request,
) {
  if (answer.length != 2 ||
      !answer.containsKey('summary') ||
      !answer.containsKey('lines')) {
    _malformed();
  }
  final summary = answer['summary'];
  final lines = answer['lines'];
  if (summary is! String || lines is! List) _malformed();
  if (lines.length > request.insightIndexByFactId.length) _malformed();
  final summaryText = _checkedText(summary, maxReviewSummaryLength, const {});
  final textByFactId = <String, String>{};
  for (final line in lines) {
    if (line is! Map ||
        line.length != 2 ||
        !line.containsKey('factId') ||
        !line.containsKey('text')) {
      _malformed();
    }
    final factId = line['factId'];
    final text = line['text'];
    if (factId is! String || text is! String) _malformed();
    final allowed = request.placeholdersByFactId[factId];
    if (factId == 'f1' ||
        !request.insightIndexByFactId.containsKey(factId) ||
        allowed == null ||
        textByFactId.containsKey(factId)) {
      _malformed();
    }
    textByFactId[factId] = _checkedText(text, maxReviewLineLength, allowed);
  }
  return MonthlyReviewAnswer._(summaryText, textByFactId);
}

/// The trimmed [text] when it is clean and uses only [allowed] placeholders.
String _checkedText(
  String text,
  int maxLength,
  Set<ReviewPlaceholder> allowed,
) {
  // The raw text is checked, so a control character anywhere is rejected.
  for (final unit in text.codeUnits) {
    if (unit < 0x20 ||
        (unit >= 0x7f && unit <= 0x9f) ||
        unit == 0x2028 ||
        unit == 0x2029) {
      _malformed();
    }
  }
  final lower = text.toLowerCase();
  if (_digit.hasMatch(text) ||
      text.contains(MoneyFormat.rupeeSymbol) ||
      lower.contains('http') ||
      lower.contains('www.')) {
    _malformed();
  }
  for (final match in _placeholder.allMatches(text)) {
    final placeholder = _placeholderByName[match.group(1)!];
    if (placeholder == null || !allowed.contains(placeholder)) _malformed();
  }
  final rest = text.replaceAll(_placeholder, '');
  if (rest.contains('{') || rest.contains('}')) _malformed();
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.length > maxLength) _malformed();
  return trimmed;
}

/// Fills every placeholder of [answer] with the app's own value.
RenderedMonthlyReview renderMonthlyReview(
  MonthlyReviewAnswer answer,
  MonthlyReviewRequest request,
) {
  final lines = <RenderedReviewLine>[
    for (final MapEntry(key: factId, value: text)
        in answer.textByFactId.entries)
      _renderLine(request, request.insightIndexByFactId[factId]!, text),
  ]..sort((a, b) => a.insightIndex.compareTo(b.insightIndex));
  return RenderedMonthlyReview(summary: answer.summary, lines: lines);
}

RenderedReviewLine _renderLine(
  MonthlyReviewRequest request,
  int index,
  String text,
) {
  final insight = request.insights.shown[index];
  final rendered = text.replaceAllMapped(
    _placeholder,
    (match) => _valueOf(
      insight,
      ReviewPlaceholder.values.byName(match.group(1)!),
      request.categoryNames,
    ),
  );
  return RenderedReviewLine(
    insightIndex: index,
    code: insight.code,
    text: rendered,
  );
}

String _valueOf(
  Insight insight,
  ReviewPlaceholder placeholder,
  Map<String, String> names,
) {
  final value = switch ((placeholder, insight)) {
    (ReviewPlaceholder.category, BudgetInsight(:final categoryId)) ||
    (ReviewPlaceholder.category, CategoryChangeInsight(:final categoryId)) ||
    (
      ReviewPlaceholder.category,
      LargeTransactionInsight(:final categoryId),
    ) => names[categoryId] ?? '(unknown category)',
    (ReviewPlaceholder.merchant, NewMerchantInsight(:final merchant)) =>
      merchant,
    (
      ReviewPlaceholder.schedule,
      RecurringChangedInsight(:final scheduleName),
    ) =>
      scheduleName,
    (ReviewPlaceholder.amount, LargeTransactionInsight(:final amount)) ||
    (
      ReviewPlaceholder.amount,
      NewMerchantInsight(:final amount),
    ) => _abs(amount),
    (ReviewPlaceholder.current, CategoryChangeInsight(:final current)) => _abs(
      current,
    ),
    (
      ReviewPlaceholder.previousAverage,
      CategoryChangeInsight(:final previousAverage),
    ) =>
      _abs(previousAverage),
    (ReviewPlaceholder.change, CategoryChangeInsight(:final change)) => _abs(
      change,
    ),
    (ReviewPlaceholder.change, RecurringChangedInsight(:final difference)) =>
      _abs(difference),
    (ReviewPlaceholder.changePercent, CategoryChangeInsight(:final changeBp)) =>
      _percent(changeBp.abs()),
    (ReviewPlaceholder.changePercent, final RecurringChangedInsight r) =>
      switch (recurringChangeBp(r)) {
        final int bp => _percent(bp.abs()),
        null => null,
      },
    (ReviewPlaceholder.planned, BudgetInsight(:final planned)) => _abs(planned),
    (ReviewPlaceholder.actual, BudgetInsight(:final actual)) ||
    (
      ReviewPlaceholder.actual,
      RecurringChangedInsight(:final actual),
    ) => _abs(actual),
    (ReviewPlaceholder.used, BudgetInsight(:final usedBp)) =>
      usedBp == null ? null : _percent(usedBp.abs()),
    (ReviewPlaceholder.savingsRate, SavingsRateInsight(:final currentBp)) =>
      _percent(currentBp),
    (
      ReviewPlaceholder.previousSavingsRate,
      SavingsRateInsight(:final previousAverageBp),
    ) =>
      _percent(previousAverageBp),
    (ReviewPlaceholder.changePoints, SavingsRateInsight(:final changeBp)) =>
      '${_number(changeBp.abs())} percentage points',
    (ReviewPlaceholder.netWorthChange, NetWorthSplitInsight(:final change)) =>
      _signed(change),
    (ReviewPlaceholder.saved, NetWorthSplitInsight(:final saved)) => _signed(
      saved,
    ),
    (ReviewPlaceholder.market, NetWorthSplitInsight(:final market)) =>
      market == null ? null : _signed(market),
    (ReviewPlaceholder.other, NetWorthSplitInsight(:final other)) =>
      other == null ? null : _signed(other),
    (ReviewPlaceholder.median, LargeTransactionInsight(:final median)) => _abs(
      median,
    ),
    (
      ReviewPlaceholder.timesMedian,
      LargeTransactionInsight(:final timesMedian),
    ) =>
      '$timesMedian',
    (ReviewPlaceholder.expected, RecurringChangedInsight(:final expected)) =>
      _abs(expected),
    (ReviewPlaceholder.count, NewMerchantInsight(:final count)) => '$count',
    _ => null,
  };
  // The validator only allows placeholders the request listed, and the
  // request lists only placeholders whose value exists.
  if (value == null) throw StateError('Placeholder has no value');
  return value;
}

String _abs(Money m) => MoneyFormat.format(m.abs(), hideZeroPaise: true);

String _signed(Money m) =>
    MoneyFormat.format(m, showSign: true, hideZeroPaise: true);

/// `12.34` from 1234 basis points, with a leading `-` when negative.
String _number(int bp) {
  final sign = bp < 0 ? '-' : '';
  // BigInt: `int.abs()` of −2^63 wraps back to −2^63 (F15-3).
  final abs = BigInt.from(bp).abs();
  final hundred = BigInt.from(100);
  final cents = (abs % hundred).toInt().toString().padLeft(2, '0');
  return '$sign${abs ~/ hundred}.$cents';
}

String _percent(int bp) => '${_number(bp)}%';

/// `{"v":1,"summary":…,"lines":[{"index":0,"code":…,"text":…}]}`.
String encodeStoredReview(RenderedMonthlyReview review) => jsonEncode({
  'v': 1,
  'summary': review.summary,
  'lines': [
    for (final line in review.lines)
      {'index': line.insightIndex, 'code': line.code.name, 'text': line.text},
  ],
});

/// Decodes [encodeStoredReview]'s output; throws
/// `StateError('Invalid stored review')` on anything else.
RenderedMonthlyReview decodeStoredReview(String json) {
  Never invalid() => throw StateError('Invalid stored review');
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    invalid();
  }
  if (decoded is! Map ||
      decoded.length != 3 ||
      decoded['v'] != 1 ||
      decoded['v'] is! int) {
    invalid();
  }
  final summary = decoded['summary'];
  final lines = decoded['lines'];
  if (summary is! String || lines is! List) invalid();
  final codes = InsightCode.values.asNameMap();
  final result = <RenderedReviewLine>[];
  for (final line in lines) {
    if (line is! Map || line.length != 3) invalid();
    final index = line['index'];
    final code = codes[line['code']];
    final text = line['text'];
    if (index is! int || index < 0 || code == null || text is! String) {
      invalid();
    }
    if (result.isNotEmpty && index <= result.last.insightIndex) invalid();
    result.add(RenderedReviewLine(insightIndex: index, code: code, text: text));
  }
  return RenderedMonthlyReview(summary: summary, lines: result);
}
