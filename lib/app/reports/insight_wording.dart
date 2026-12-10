import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../features/ai/domain/ai_client.dart';
import '../../features/reports/domain/insights.dart';
import '../investments/investment_labels.dart';

String _money(Money m) => MoneyFormat.format(m, hideZeroPaise: true);

String _signed(Money m) =>
    MoneyFormat.format(m, showSign: true, hideZeroPaise: true);

String _abs(Money m) => _money(m.abs());

/// A percentage-points figure: the rate text without its trailing `%`.
String _points(int bp) {
  final text = formatBp(bp.abs());
  return text.substring(0, text.length - 1);
}

/// Plain-words title and detail of [insight]; the screen shows these
/// unchanged and does no arithmetic of its own.
({String title, String detail}) insightText(
  Insight insight, {
  required Map<String, String> categoryNames,
}) {
  String category(String id) => categoryNames[id] ?? '(unknown category)';
  return switch (insight) {
    NetWorthSplitInsight(
      :final change,
      :final saved,
      :final market,
      :final other,
    ) =>
      (
        title: 'Net worth ${_signed(change)}',
        detail:
            'Saved ${_signed(saved)} · '
            'Market ${market == null ? 'not available' : _signed(market)} · '
            'Other ${other == null ? 'not available' : _signed(other)}',
      ),
    SavingsRateInsight(
      :final currentBp,
      :final previousAverageBp,
      :final changeBp,
    ) =>
      (
        title: 'Savings rate ${formatBp(currentBp)}',
        detail:
            '${changeBp > 0 ? 'Up' : 'Down'} ${_points(changeBp)} percentage '
            'points from the 3-month average of ${formatBp(previousAverageBp)}',
      ),
    BudgetInsight(
      :final code,
      :final categoryId,
      :final planned,
      :final actual,
      :final usedBp,
    ) =>
      code == InsightCode.budgetOver
          ? (
              title: '${category(categoryId)} is over budget',
              detail: 'Spent ${_money(actual)} of ${_money(planned)}',
            )
          : (
              title: '${category(categoryId)} is close to its budget',
              detail:
                  'Spent ${_money(actual)} of ${_money(planned)}'
                  '${usedBp == null ? '' : ' (${formatBp(usedBp)})'}',
            ),
    CategoryChangeInsight(
      :final code,
      :final categoryId,
      :final current,
      :final previousAverage,
      :final change,
      :final changeBp,
    ) =>
      (
        title:
            '${category(categoryId)} spending '
            '${code == InsightCode.categoryUp ? 'up' : 'down'} ${_abs(change)}',
        detail:
            '${_money(current)} this month against a 3-month average of '
            '${_money(previousAverage)} '
            '(${changeBp > 0 ? '+' : ''}${formatBp(changeBp)})',
      ),
    LargeTransactionInsight(
      :final categoryId,
      :final merchant,
      :final date,
      :final amount,
      :final median,
      :final timesMedian,
    ) =>
      (
        title: 'Large expense of ${_money(amount)}',
        detail:
            '${merchant ?? category(categoryId)} on ${date.toIso()} · '
            '$timesMedian× the usual ${category(categoryId)} expense of '
            '${_money(median)}',
      ),
    NewMerchantInsight(:final merchant, :final amount, :final count) => (
      title: 'New merchant: $merchant',
      detail:
          '${_money(amount)} in $count '
          '${count == 1 ? 'purchase' : 'purchases'}',
    ),
    RecurringChangedInsight(
      :final scheduleName,
      :final expected,
      :final actual,
    ) =>
      (
        title: '$scheduleName changed',
        detail: '${_money(actual)} instead of ${_money(expected)}',
      ),
  };
}

/// A fixed message for a failed AI review; never carries response text.
String aiReviewErrorText(AiErrorCode code) => switch (code) {
  AiErrorCode.noKey => 'Add your Gemini key in Settings.',
  AiErrorCode.noModel => 'Choose a Gemini model in Settings.',
  AiErrorCode.offline => 'You are offline. Nothing was sent.',
  AiErrorCode.timeout => 'Gemini took too long. Try again.',
  AiErrorCode.quota => 'Gemini quota reached. Try again later.',
  AiErrorCode.unauthorized => 'Gemini did not accept the key.',
  AiErrorCode.refused => 'Gemini declined to write this review.',
  AiErrorCode.malformed =>
    "Gemini's answer could not be used. Nothing was saved.",
  AiErrorCode.server => 'Gemini had a problem. Try again later.',
};
