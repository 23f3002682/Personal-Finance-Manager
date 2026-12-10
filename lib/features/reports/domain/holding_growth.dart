/// Growth chart series (design §7): value at each month end next to
/// cumulative net invested. Pure Dart; nothing is stored.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../investments/domain/holding_position.dart';
import '../../investments/domain/models.dart';
import '../../investments/domain/portfolio_value.dart';
import '../../investments/domain/valuation.dart';
import 'facts.dart';
import 'report_errors.dart';

/// One point of a growth series.
final class GrowthPoint {
  const GrowthPoint({
    required this.date,
    required this.value,
    required this.stale,
    required this.estimate,
    required this.invested,
  });

  final LocalDate date;

  /// Null = unknown (never 0).
  final Money? value;
  final bool stale;
  final bool estimate;

  /// Cumulative net invested; null when the cost is incomplete up to [date].
  final Money? invested;
}

/// One holding's point on [date]; [txns] are all of its transactions.
GrowthPoint growthPoint({
  required LocalDate date,
  required HoldingValue value,
  required List<InvestmentTxn> txns,
}) => GrowthPoint(
  date: date,
  value: value.value,
  stale: value.stale,
  estimate: value.estimate,
  invested: _invested(date, txns),
);

/// The portfolio's point on [date]; [txnsPerHolding] has the transactions of
/// every holding held on [date] (closed ones are left out, as in the report).
GrowthPoint portfolioGrowthPoint({
  required LocalDate date,
  required PortfolioValue total,
  required List<List<InvestmentTxn>> txnsPerHolding,
}) {
  final invested = [for (final txns in txnsPerHolding) _invested(date, txns)];
  return GrowthPoint(
    date: date,
    value: total.hasUnknown ? null : total.knownTotal,
    stale: total.hasStale,
    estimate: total.hasEstimate,
    invested: invested.contains(null)
        ? null
        : reportSum([for (final m in invested) ?m]),
  );
}

/// Each month's last day from [first] to [last], except the month containing
/// [today], which ends on [today].
List<LocalDate> growthDates(YearMonth first, YearMonth last, LocalDate today) {
  if (first.isAfter(last)) {
    throw ArgumentError('First month is after the last month.');
  }
  if (last.isAfter(today.yearMonth)) {
    throw ArgumentError('Last month is after the current month.');
  }
  return [
    for (var i = 0; i <= last.monthsSince(first); i++)
      if (first.addMonths(i) case final m)
        m.contains(today) ? today : m.lastDay,
  ];
}

Money? _invested(LocalDate date, List<InvestmentTxn> txns) {
  final used = txns.where((t) => !t.date.isAfter(date));
  if (!isCostComplete(used)) return null;
  try {
    return netInvested(used, onOrBefore: date);
  } on RangeError {
    throw const ReportException(ReportErrorCode.overflow);
  }
}
