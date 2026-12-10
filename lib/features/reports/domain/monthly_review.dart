/// G-02 monthly review request: the facts payload sent to the AI, the
/// placeholders each fact may use, and the input fingerprint. Pure Dart.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../ai/domain/ai_client.dart';
import '../../ai/domain/ai_prompts.dart';
import 'insights.dart';
import 'spending.dart';

/// The names the AI may write in braces; the app fills in each value.
enum ReviewPlaceholder {
  category,
  merchant,
  schedule,
  amount,
  current,
  previousAverage,
  change,
  changePercent,
  changePoints,
  planned,
  actual,
  used,
  savingsRate,
  previousSavingsRate,
  saved,
  market,
  other,
  netWorthChange,
  median,
  timesMedian,
  expected,
  count,
}

/// The context fact's code; insight facts use [InsightCode].
enum ReviewFactCode { reviewContext }

/// Everything one monthly review call needs. Built only by
/// [buildMonthlyReviewRequest].
final class MonthlyReviewRequest {
  MonthlyReviewRequest._({
    required this.payload,
    required this.month,
    required this.inputHash,
    required this.insights,
    required Map<String, String> categoryNames,
    required Map<String, int> insightIndexByFactId,
    required Map<String, Set<ReviewPlaceholder>> placeholdersByFactId,
  }) : categoryNames = Map.unmodifiable(categoryNames),
       insightIndexByFactId = Map.unmodifiable(insightIndexByFactId),
       placeholdersByFactId = Map.unmodifiable({
         for (final entry in placeholdersByFactId.entries)
           entry.key: Set<ReviewPlaceholder>.unmodifiable(entry.value),
       });

  /// Always [AiPrompt.monthlyReviewV1].
  final AiPrompt prompt = AiPrompt.monthlyReviewV1;

  /// Exactly what is sent and what a preview shows.
  final AiPayload payload;

  /// The month reviewed.
  final YearMonth month;

  /// SHA-256 (64 lower-case hex) of the payload and every shown figure and
  /// name. Never sent.
  final String inputHash;

  /// The insights the request was built from.
  final MonthlyInsights insights;

  /// Category id to the name the review renders.
  final Map<String, String> categoryNames;

  /// 'f2' → index in insights.shown; and the allowed placeholders per fact id.
  final Map<String, int> insightIndexByFactId;

  /// Placeholders each insight fact may use (insight facts only).
  final Map<String, Set<ReviewPlaceholder>> placeholdersByFactId;
}

/// Builds the request for [insights], or null when nothing is shown.
MonthlyReviewRequest? buildMonthlyReviewRequest(
  MonthlyInsights insights, {
  required Map<String, String> categoryNames,
}) {
  if (insights.shown.isEmpty) return null;
  final flags = insights.flags;
  final facts = <AiFact>[
    AiFact(
      id: 'f1',
      code: ReviewFactCode.reviewContext,
      values: {
        'insightCount': insights.shown.length,
        'hiddenCount': insights.hiddenCount,
        'provisional': flags.provisional,
        'incompleteStatements': flags.incompleteStatements,
        'missingStatements': flags.missingStatements,
        'unknownValues': flags.unknownValues,
        'staleValues': flags.staleValues,
        'estimatedValues': flags.estimatedValues,
        'inTransit': flags.inTransit,
      },
    ),
  ];
  final indexByFactId = <String, int>{};
  final placeholdersByFactId = <String, Set<ReviewPlaceholder>>{};
  for (var i = 0; i < insights.shown.length; i++) {
    final id = 'f${i + 2}';
    final (uses, values) = _factOf(insights.shown[i]);
    facts.add(
      AiFact(
        id: id,
        code: insights.shown[i].code,
        values: {...values, 'uses': uses},
      ),
    );
    indexByFactId[id] = i;
    placeholdersByFactId[id] = uses.toSet();
  }
  final payload = AiPayload.facts(facts);
  final fingerprint = _fingerprintOf(insights, categoryNames);
  final hash = sha256
      .convert(utf8.encode('${payload.body}\n$fingerprint'))
      .toString();
  return MonthlyReviewRequest._(
    payload: payload,
    month: insights.month,
    inputHash: hash,
    insights: insights,
    categoryNames: categoryNames,
    insightIndexByFactId: indexByFactId,
    placeholdersByFactId: placeholdersByFactId,
  );
}

/// The placeholders an insight may use, and its other (int/bool) values.
(List<ReviewPlaceholder>, Map<String, Object>) _factOf(Insight insight) {
  switch (insight) {
    case NetWorthSplitInsight(:final change, :final saved, :final market):
      return (
        [
          ReviewPlaceholder.netWorthChange,
          ReviewPlaceholder.saved,
          if (market != null) ReviewPlaceholder.market,
          if (insight.other != null) ReviewPlaceholder.other,
        ],
        {
          'changeSign': change.paise.sign,
          'savedSign': saved.paise.sign,
          'marketKnown': market != null,
          'otherKnown': insight.other != null,
          if (market != null) 'marketSign': market.paise.sign,
        },
      );
    case SavingsRateInsight():
      return (
        const [
          ReviewPlaceholder.savingsRate,
          ReviewPlaceholder.previousSavingsRate,
          ReviewPlaceholder.changePoints,
        ],
        {
          'savingsRateBp': insight.currentBp,
          'previousAverageBp': insight.previousAverageBp,
          'changeBp': insight.changeBp,
        },
      );
    case BudgetInsight(:final usedBp):
      return (
        [
          ReviewPlaceholder.category,
          ReviewPlaceholder.planned,
          ReviewPlaceholder.actual,
          if (usedBp != null) ReviewPlaceholder.used,
        ],
        {'usedBp': ?usedBp},
      );
    case CategoryChangeInsight():
      return (
        const [
          ReviewPlaceholder.category,
          ReviewPlaceholder.current,
          ReviewPlaceholder.previousAverage,
          ReviewPlaceholder.change,
          ReviewPlaceholder.changePercent,
        ],
        {'changeBp': insight.changeBp},
      );
    case LargeTransactionInsight():
      return (
        const [
          ReviewPlaceholder.category,
          ReviewPlaceholder.amount,
          ReviewPlaceholder.median,
          ReviewPlaceholder.timesMedian,
        ],
        {'timesMedian': insight.timesMedian},
      );
    case NewMerchantInsight():
      return (
        const [
          ReviewPlaceholder.merchant,
          ReviewPlaceholder.amount,
          ReviewPlaceholder.count,
        ],
        {'count': insight.count},
      );
    case RecurringChangedInsight():
      final changeBp = recurringChangeBp(insight);
      return (
        [
          ReviewPlaceholder.schedule,
          ReviewPlaceholder.expected,
          ReviewPlaceholder.actual,
          ReviewPlaceholder.change,
          if (changeBp != null) ReviewPlaceholder.changePercent,
        ],
        {'higher': insight.difference.isPositive, 'changeBp': ?changeBp},
      );
  }
}

/// `growthBp(actual, expected)`; null only when [RecurringChangedInsight.expected]
/// is not positive (the insight rules never build one like that).
int? recurringChangeBp(RecurringChangedInsight insight) =>
    growthBp(insight.actual, insight.expected);

/// Every input that can change the rendered review, field by field.
String _fingerprintOf(MonthlyInsights insights, Map<String, String> names) {
  final flags = insights.flags;
  final header = [
    insights.month.toIso(),
    insights.hiddenCount,
    flags.unclassifiedCount,
    flags.incompleteStatementMonths,
    flags.missingStatementMonths,
    flags.unknownValues,
    flags.staleValues,
    flags.estimatedValues,
    flags.inTransit,
  ].join('\u001f');
  String p(Money? m) => m == null ? '' : '${m.paise}';
  String name(String id) => names[id] ?? '';
  final parts = [
    for (final insight in insights.shown)
      [
        insight.code.name,
        ...switch (insight) {
          NetWorthSplitInsight() => [
            p(insight.change),
            p(insight.saved),
            p(insight.market),
            p(insight.other),
          ],
          SavingsRateInsight() => [
            '${insight.currentBp}',
            '${insight.previousAverageBp}',
            '${insight.changeBp}',
          ],
          BudgetInsight() => [
            insight.categoryId,
            name(insight.categoryId),
            p(insight.planned),
            p(insight.actual),
            '${insight.usedBp ?? ''}',
          ],
          CategoryChangeInsight() => [
            insight.categoryId,
            name(insight.categoryId),
            p(insight.current),
            p(insight.previousAverage),
            p(insight.change),
            '${insight.changeBp}',
          ],
          LargeTransactionInsight() => [
            insight.entryId,
            insight.date.toIso(),
            insight.categoryId,
            name(insight.categoryId),
            insight.merchant ?? '',
            p(insight.amount),
            p(insight.median),
            '${insight.timesMedian}',
          ],
          NewMerchantInsight() => [
            insight.merchant,
            p(insight.amount),
            '${insight.count}',
          ],
          RecurringChangedInsight() => [
            insight.scheduleId,
            insight.scheduleName,
            p(insight.expected),
            p(insight.actual),
            p(insight.difference),
          ],
        },
      ].join('\u001f'),
  ];
  return [header, ...parts].join('\u001e');
}
