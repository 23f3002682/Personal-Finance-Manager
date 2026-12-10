import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../features/reports/domain/period.dart';
import '../../features/reports/domain/spending.dart';
import '../investments/investment_labels.dart';
import '../phase_d/phase_d_common.dart';
import 'chart_series.dart';
import 'report_period_picker.dart';
import 'report_widgets.dart';
import 'reports_providers.dart';

/// [period] against the like period before it (purchases view); while
/// [period] is still running, against the same elapsed span (REP-3).
final spendingComparisonProvider = FutureProvider.autoDispose
    .family<SpendingComparison, ReportPeriod>((ref, period) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.spending.vsPrevious(period, today: s.clock.today());
    });

/// Label of the growth row: names the exact span when the comparison period
/// was cut to the elapsed part of a running period.
String comparisonLabel(SpendingComparison c) {
  final previous = c.previous?.period;
  if (previous == null || previous.kind != ReportPeriodKind.custom) {
    return 'vs previous period';
  }
  return 'vs same span, ${previous.from} to ${previous.to}';
}

/// Income and expenditure of one month, as the report returns them.
typedef MonthTrend = ({YearMonth month, Money income, Money expenditure});

/// The 12 months ending at `last`, ascending.
final monthlyTrendProvider = FutureProvider.autoDispose
    .family<List<MonthTrend>, YearMonth>((ref, last) async {
      final s = await ref.watch(reportServicesProvider.future);
      final trend = <MonthTrend>[];
      for (final m in trailingMonths(last, 12)) {
        final statement = await s.reports.incomeExpenditure(
          ReportPeriod.month(m),
        );
        trend.add((
          month: m,
          income: statement.income,
          expenditure: statement.expenditure,
        ));
      }
      return trend;
    });

/// The [max] largest positive lines, largest first (ties: smaller category id
/// first, `null` last). Zero and negative lines never enter a chart.
List<CategorySpend> topSpendingLines(SpendingByCategory s, {int max = 8}) {
  if (max < 1) throw ArgumentError.value(max, 'max', 'Must be positive');
  final lines = [
    for (final line in s.lines)
      if (line.total.isPositive) line,
  ]..sort(_compareTop);
  return lines.take(max).toList();
}

/// Total of the positive lines that [top] leaves out. The donut draws it as one
/// grey slice (the legend's grey dots), so the shown slices keep their true
/// share instead of filling the whole ring. Zero when nothing is left out.
Money otherSpendingTotal(SpendingByCategory s, List<CategorySpend> top) => [
  for (final line in s.lines)
    if (line.total.isPositive && !top.any((t) => identical(t, line)))
      line.total,
].total;

int _compareTop(CategorySpend a, CategorySpend b) {
  final c = b.total.compareTo(a.total);
  if (c != 0) return c;
  final x = a.categoryId;
  final y = b.categoryId;
  if (x == null) return y == null ? 0 : 1;
  if (y == null) return -1;
  return x.compareTo(y);
}

/// Spending by category and the 12-month income vs expenditure trend.
class SpendingTab extends ConsumerWidget {
  const SpendingTab({super.key, required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setup = ref.watch(reportSetupProvider);
    final lookups = ref.watch(reportLookupsProvider);
    final today = setup.value?.today;
    final lookupsValue = lookups.value;
    if (today == null || lookupsValue == null) {
      if (setup.hasError || lookups.hasError) {
        return Center(
          child: Text(reportErrorMessage(setup.error ?? lookups.error!)),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    final last = statementDate(period, today: today).yearMonth;
    final summary = _SummarySection(period: period);
    final categories = _CategorySection(period: period, lookups: lookupsValue);
    final trend = _TrendSection(last: last);
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 1000) {
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [summary, categories, trend],
          );
        }
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              summary,
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: ListView(children: [categories])),
                    const SizedBox(width: 12),
                    Expanded(child: ListView(children: [trend])),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Spinner, fixed error copy or [data] for one section, inside a report card.
Widget _section<T>(AsyncValue<T> value, Widget Function(T data) data) =>
    ReportCard(
      child: value.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        ),
        error: (error, _) => Padding(
          padding: const EdgeInsets.all(16),
          child: Text(reportErrorMessage(error)),
        ),
        data: data,
      ),
    );

class _SummarySection extends ConsumerWidget {
  const _SummarySection({required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      _section(ref.watch(spendingComparisonProvider(period)), (c) {
        final growth = c.totalGrowthBp;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportFlagsBanner(c.current.flags),
            MoneyRow(
              label: 'Total spending',
              amount: c.current.total,
              bold: true,
            ),
            TextRow(
              label: comparisonLabel(c),
              value: growth == null ? 'Not available' : formatBp(growth),
            ),
            Text(
              'Purchases view: card spending counts when you buy, refunds '
              'are netted. Sub-categories roll up into their current parent.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        );
      });
}

/// The growth of a category line: `—` when not available, `+` when positive.
String categoryGrowthText(int? bp) => bp == null
    ? '—'
    : bp > 0
    ? '+${formatBp(bp)}'
    : formatBp(bp);

class _CategorySection extends ConsumerWidget {
  const _CategorySection({required this.period, required this.lookups});

  final ReportPeriod period;
  final ReportLookups lookups;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SectionTitle('By category'),
      _section(ref.watch(spendingComparisonProvider(period)), (c) {
        final top = topSpendingLines(c.current);
        final others = otherSpendingTotal(c.current, top);
        final colorOf = {
          for (var i = 0; i < top.length; i++)
            top[i].categoryId: paletteColor(i),
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (top.isEmpty)
              const Text('No spending in this period.')
            else
              SizedBox(
                height: 220,
                child: PieChart(
                  PieChartData(
                    sections: [
                      for (var i = 0; i < top.length; i++)
                        PieChartSectionData(
                          value: chartAmount(top[i].total),
                          color: paletteColor(i),
                          showTitle: false,
                          radius: 56,
                        ),
                      if (others.isPositive)
                        PieChartSectionData(
                          value: chartAmount(others),
                          color: Colors.grey,
                          showTitle: false,
                          radius: 56,
                        ),
                    ],
                    centerSpaceRadius: 48,
                    sectionsSpace: 2,
                  ),
                  duration: Duration.zero,
                ),
              ),
            for (final line in c.categories)
              _CategoryRow(
                dot: colorOf[line.categoryId] ?? Colors.grey,
                name: lookups.category(line.categoryId),
                amount: line.current,
                growth: categoryGrowthText(line.growthBp),
              ),
          ],
        );
      }),
    ],
  );
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    required this.dot,
    required this.name,
    required this.amount,
    required this.growth,
  });

  final Color dot;
  final String name;
  final Money amount;
  final String growth;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(name)),
        const SizedBox(width: 8),
        Text(
          MoneyFormat.format(amount),
          style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
        ),
        // Wide enough for '-100.00%' and never wrapped onto two lines.
        SizedBox(
          width: 88,
          child: Text(
            growth,
            textAlign: TextAlign.end,
            softWrap: false,
            maxLines: 1,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    ),
  );
}

class _TrendSection extends ConsumerWidget {
  const _TrendSection({required this.last});

  final YearMonth last;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Income vs expenditure, last 12 months'),
        Row(
          children: [
            _LegendDot(color: scheme.primary, label: 'Income'),
            const SizedBox(width: 16),
            _LegendDot(color: scheme.error, label: 'Expenditure'),
          ],
        ),
        const SizedBox(height: 8),
        _section(ref.watch(monthlyTrendProvider(last)), (trend) {
          return SizedBox(
            height: 240,
            child: LayoutBuilder(
              builder: (context, box) {
                // 12 labels fit from ~540px; the card padding trims a 600px column.
                final every = box.maxWidth >= 540 ? 1 : 3;
                return BarChart(
                  BarChartData(
                    barGroups: [
                      for (var i = 0; i < trend.length; i++)
                        BarChartGroupData(
                          x: i,
                          barRods: [
                            BarChartRodData(
                              toY: chartAmount(trend[i].income),
                              color: scheme.primary,
                              width: 6,
                            ),
                            BarChartRodData(
                              toY: chartAmount(trend[i].expenditure),
                              color: scheme.error,
                              width: 6,
                            ),
                          ],
                        ),
                    ],
                    titlesData: FlTitlesData(
                      leftTitles: const AxisTitles(),
                      topTitles: const AxisTitles(),
                      rightTitles: const AxisTitles(),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 28,
                          interval: 1,
                          getTitlesWidget: (value, meta) {
                            final i = value.toInt();
                            if (i < 0 || i >= trend.length || i % every != 0) {
                              return const SizedBox.shrink();
                            }
                            return SideTitleWidget(
                              meta: meta,
                              child: Text(
                                monthTick(trend[i].month),
                                style: Theme.of(context).textTheme.labelSmall,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    gridData: const FlGridData(show: false),
                    borderData: FlBorderData(show: false),
                    barTouchData: BarTouchData(enabled: false),
                  ),
                  duration: Duration.zero,
                );
              },
            ),
          );
        }),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 6),
      Text(label),
    ],
  );
}
