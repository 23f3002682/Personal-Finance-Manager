import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import 'facts.dart';
import 'flags.dart';
import 'period.dart';

/// Income of one income source across the analysis months.
final class IncomeSourceSeries {
  /// Creates a series; [byMonth] is copied unmodifiable.
  IncomeSourceSeries({
    required this.incomeSourceId,
    required List<Money> byMonth,
    required this.total,
    required this.count,
  }) : byMonth = List.unmodifiable(byMonth);

  /// The income source; null collects income without a source.
  final String? incomeSourceId;

  /// Income per analysis month, zero-filled.
  final List<Money> byMonth;

  /// Total income of the source.
  final Money total;

  /// Number of income entries.
  final int count;
}

/// Income of one period by source and month (design §7).
final class IncomeAnalysis {
  /// Creates an analysis; the lists are copied unmodifiable.
  IncomeAnalysis({
    required this.period,
    required List<YearMonth> months,
    required List<IncomeSourceSeries> sources,
    required List<Money> monthTotals,
    required this.total,
    required this.flags,
  }) : months = List.unmodifiable(months),
       sources = List.unmodifiable(sources),
       monthTotals = List.unmodifiable(monthTotals);

  /// The period analysed.
  final ReportPeriod period;

  /// The calendar months of the period.
  final List<YearMonth> months;

  /// Sources by total descending, then id; the no-source series last.
  final List<IncomeSourceSeries> sources;

  /// All sources' income per month.
  final List<Money> monthTotals;

  /// Total income; equals the Income & Expenditure income.
  final Money total;

  /// Quality flags of the figures.
  final ReportFlags flags;
}

/// Groups the income facts of [facts] by source and month.
IncomeAnalysis buildIncomeAnalysis(FactSet facts, ReportFlags flags) {
  final months = facts.period.months;
  final first = months.first;
  final amounts = <String?, List<List<Money>>>{};
  final counts = <String?, int>{};
  for (final fact in facts.facts) {
    if (ledgerLineOf(fact.kind) != LedgerLine.income) continue;
    final cells = amounts.putIfAbsent(
      fact.incomeSourceId,
      () => List.generate(months.length, (_) => <Money>[]),
    );
    cells[fact.month.monthsSince(first)].add(fact.amount);
    counts[fact.incomeSourceId] =
        (counts[fact.incomeSourceId] ?? 0) + fact.count;
  }
  final sources = [
    for (final entry in amounts.entries)
      () {
        final byMonth = [for (final cell in entry.value) reportSum(cell)];
        return IncomeSourceSeries(
          incomeSourceId: entry.key,
          byMonth: byMonth,
          total: reportSum(byMonth),
          count: counts[entry.key]!,
        );
      }(),
  ]..sort(_compareSeries);
  final monthTotals = [
    for (var i = 0; i < months.length; i++)
      reportSum(sources.map((source) => source.byMonth[i])),
  ];
  return IncomeAnalysis(
    period: facts.period,
    months: months,
    sources: sources,
    monthTotals: monthTotals,
    total: reportSum(monthTotals),
    flags: flags,
  );
}

int _compareSeries(IncomeSourceSeries a, IncomeSourceSeries b) {
  final aId = a.incomeSourceId;
  final bId = b.incomeSourceId;
  if (aId == null || bId == null) {
    return aId == null ? (bId == null ? 0 : 1) : -1;
  }
  final c = b.total.compareTo(a.total);
  return c != 0 ? c : aId.compareTo(bId);
}
