import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../features/investments/domain/investment_codes.dart';
import '../../features/reports/domain/balance_sheet.dart';
import '../../features/reports/domain/investments_report.dart';
import '../../features/reports/domain/networth_change.dart';
import '../../features/reports/domain/period.dart';
import '../investments/investment_labels.dart';
import '../phase_d/phase_d_common.dart';
import 'chart_series.dart';
import 'report_period_picker.dart';
import 'report_widgets.dart';
import 'reports_providers.dart';

/// The net-worth change split of an elapsed period.
final netWorthChangeProvider = FutureProvider.autoDispose
    .family<NetWorthChange, ReportPeriod>((ref, period) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.netWorthChange.change(period);
    });

/// The investments report on one date.
final investmentsReportProvider = FutureProvider.autoDispose
    .family<InvestmentsReport, LocalDate>((ref, date) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.investmentsReport.report(date);
    });

/// The 12 month-end balance sheets ending at `last`, ascending.
final netWorthTimelineProvider = FutureProvider.autoDispose
    .family<List<BalanceSheet>, YearMonth>((ref, last) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.netWorth.timeline(trailingMonths(last, 12).first, last);
    });

/// The display name of [c].
String assetClassLabel(AssetClass c) => switch (c) {
  AssetClass.equity => 'Equity',
  AssetClass.debt => 'Debt',
  AssetClass.hybrid => 'Hybrid',
  AssetClass.gold => 'Gold',
  AssetClass.realEstate => 'Real estate',
  AssetClass.cash => 'Cash',
  AssetClass.other => 'Other',
};

/// [m] formatted, or `Not available` when it is unknown (never 0).
String moneyOrNotAvailable(Money? m) =>
    m == null ? 'Not available' : MoneyFormat.format(m);

/// Net-worth change, 12-month net worth and investments of [period].
class PortfolioTab extends ConsumerWidget {
  const PortfolioTab({super.key, required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setup = ref.watch(reportSetupProvider);
    final lookups = ref.watch(reportLookupsProvider);
    final setupValue = setup.value;
    final lookupsValue = lookups.value;
    if (setupValue == null || lookupsValue == null) {
      if (setup.hasError || lookups.hasError) {
        return Center(
          child: Text(reportErrorMessage(setup.error ?? lookups.error!)),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    final today = setupValue.today;
    final date = statementDate(period, today: today);
    final change = _ChangeSection(period: period, today: today);
    final timeline = _TimelineSection(last: date.yearMonth);
    final investments = _InvestmentsSection(date: date, lookups: lookupsValue);
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 1000) {
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [change, timeline, investments],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _column([change, timeline]),
            _column([investments]),
          ],
        );
      },
    );
  }
}

Widget _column(List<Widget> children) => Expanded(
  child: ListView(padding: const EdgeInsets.all(12), children: children),
);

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

class _ChangeSection extends ConsumerWidget {
  const _ChangeSection({required this.period, required this.today});

  final ReportPeriod period;
  final LocalDate today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The service refuses a period that ends after today.
    final elapsed = elapsedPeriod(period, today: today);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Net-worth change'),
        _section(ref.watch(netWorthChangeProvider(elapsed)), (c) {
          final rate = c.savingsRateBp;
          final unexplained = c.unexplained;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ReportFlagsBanner(c.flags),
              if (elapsed != period)
                Text(
                  'So far: ${elapsed.from} to $today.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              MoneyRow(label: 'Opening net worth', amount: c.openingNetWorth),
              MoneyRow(label: 'Closing net worth', amount: c.closingNetWorth),
              MoneyRow(label: 'Change', amount: c.change, bold: true),
              MoneyRow(label: 'Saved', amount: c.saved, bold: true),
              TextRow(label: 'Market', value: moneyOrNotAvailable(c.market)),
              MoneyRow(label: 'Adjustments', amount: c.adjustments),
              MoneyRow(label: 'Unclassified', amount: c.unclassified),
              MoneyRow(label: 'In transit', amount: c.inTransit),
              MoneyRow(label: 'Opening balances added', amount: c.openingAdded),
              TextRow(
                label: 'Holdings added without cost',
                value: moneyOrNotAvailable(c.addedWithoutCost),
              ),
              MoneyRow(
                label: 'Investment money not matched',
                amount: c.investmentNotMatched,
              ),
              TextRow(
                label: 'Other (total)',
                value: moneyOrNotAvailable(c.other),
              ),
              if (unexplained == null || !unexplained.isZero)
                TextRow(
                  label: 'Unexplained',
                  value: moneyOrNotAvailable(unexplained),
                ),
              TextRow(
                label: 'Savings rate',
                value: rate == null ? 'Not available' : formatBp(rate),
              ),
            ],
          );
        }),
      ],
    );
  }
}

class _TimelineSection extends ConsumerWidget {
  const _TimelineSection({required this.last});

  final YearMonth last;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SectionTitle('Net worth, last 12 months'),
      _section(ref.watch(netWorthTimelineProvider(last)), (sheets) {
        final now = sheets.last;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportFlagsBanner(now.flags),
            _NetWorthLine(sheets: sheets),
            MoneyRow(label: 'Net worth now', amount: now.netWorth, bold: true),
            Text(
              'As of ${now.date}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (now.investmentsAsOf case final asOf? when asOf != now.date)
              Text(
                'Investment values as of $asOf.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        );
      }),
    ],
  );
}

/// The net worth of each sheet as a line, one point per month.
class _NetWorthLine extends StatelessWidget {
  const _NetWorthLine({required this.sheets});

  final List<BalanceSheet> sheets;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall;
    return SizedBox(
      height: 220,
      child: LayoutBuilder(
        builder: (context, box) {
          // 12 labels fit from ~540px; the card padding trims a 600px column.
          final every = box.maxWidth >= 540 ? 1 : 3;
          return LineChart(
            LineChartData(
              lineBarsData: [
                LineChartBarData(
                  spots: [
                    for (var i = 0; i < sheets.length; i++)
                      FlSpot(i.toDouble(), chartAmount(sheets[i].netWorth)),
                  ],
                  isCurved: false,
                  barWidth: 3,
                  color: Theme.of(context).colorScheme.primary,
                  dotData: const FlDotData(show: true),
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
                      if (i < 0 || i >= sheets.length || i % every != 0) {
                        return const SizedBox.shrink();
                      }
                      return SideTitleWidget(
                        meta: meta,
                        fitInside: SideTitleFitInsideData.fromTitleMeta(meta),
                        child: Text(
                          monthTick(sheets[i].date.yearMonth),
                          style: style,
                        ),
                      );
                    },
                  ),
                ),
              ),
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              lineTouchData: const LineTouchData(enabled: false),
            ),
            duration: Duration.zero,
          );
        },
      ),
    );
  }
}

class _InvestmentsSection extends ConsumerWidget {
  const _InvestmentsSection({required this.date, required this.lookups});

  final LocalDate date;
  final ReportLookups lookups;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SectionTitle('Investments on $date'),
      _section(ref.watch(investmentsReportProvider(date)), (r) {
        final xirr = r.xirr;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportFlagsBanner(r.flags),
            if (r.holdings.isEmpty)
              const Text('No investments held on this date.')
            else ...[
              MoneyRow(
                label: r.hasUnknown ? 'Value (known part)' : 'Value',
                amount: r.value,
                bold: true,
              ),
              TextRow(
                label: 'Invested',
                value: moneyOrNotAvailable(r.invested),
              ),
              TextRow(label: 'Gain', value: moneyOrNotAvailable(r.gain)),
              if (xirr != null) Text(xirrLine(xirr)),
              const SectionTitle('Allocation by asset class'),
              _Allocation(lines: r.allocation),
              const SectionTitle('By category'),
              for (final line in r.categories)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    lookups.instrumentCategory(line.categoryId) +
                        (line.hasUnknown ? ' (some values unknown)' : ''),
                  ),
                  subtitle: Text(_categorySubtitle(line)),
                ),
            ],
          ],
        );
      }),
    ],
  );
}

String _categorySubtitle(CategoryReportLine line) {
  final xirr = line.xirr;
  return [
    'Value ${MoneyFormat.format(line.value)}',
    'Invested ${moneyOrNotAvailable(line.invested)}',
    'Gain ${moneyOrNotAvailable(line.gain)}',
    if (xirr != null) xirrLine(xirr),
  ].join(' · ');
}

class _Allocation extends StatelessWidget {
  const _Allocation({required this.lines});

  final List<AllocationLine> lines;

  @override
  Widget build(BuildContext context) {
    // Only positive lines are charted; the legend lists every line.
    final charted = [
      for (final l in lines)
        if (l.value.isPositive) l,
    ];
    final colorOf = {
      for (var i = 0; i < charted.length; i++)
        charted[i].assetClass: paletteColor(i),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (charted.isNotEmpty)
          SizedBox(
            height: 220,
            child: PieChart(
              PieChartData(
                sections: [
                  for (var i = 0; i < charted.length; i++)
                    PieChartSectionData(
                      value: chartAmount(charted[i].value),
                      color: paletteColor(i),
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
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 6,
                  backgroundColor: colorOf[line.assetClass] ?? Colors.grey,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(assetClassLabel(line.assetClass))),
                const SizedBox(width: 8),
                Text(
                  MoneyFormat.format(line.value),
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                SizedBox(
                  width: 72,
                  child: Text(
                    line.shareBp == null ? 'n/a' : formatBp(line.shareBp!),
                    textAlign: TextAlign.end,
                    softWrap: false,
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
