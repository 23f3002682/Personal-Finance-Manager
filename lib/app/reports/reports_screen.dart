import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/reports/domain/period.dart';
import '../../features/reports/domain/report_errors.dart';
import '../app_services.dart';
import '../investments/investments_providers.dart';
import '../phase_d/phase_d_common.dart';
import 'budgets_tab.dart';
import 'export_dialog.dart';
import 'portfolio_tab.dart';
import 'report_export.dart';
import 'report_period_picker.dart';
import 'reports_providers.dart';
import 'review_tab.dart';
import 'spending_tab.dart';
import 'statements_tab.dart';

/// The tabs of the Reports screen.
enum ReportsTab { statements, spending, portfolio, budgets, review }

/// Period bar plus the Statements, Spending, Portfolio, Budgets and Review tabs.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key, this.initialTab = ReportsTab.statements});

  final ReportsTab initialTab;

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportPeriodMode _mode = ReportPeriodMode.month;
  ReportPeriod? _period;
  bool _exporting = false;

  @override
  Widget build(BuildContext context) {
    final setup = ref.watch(reportSetupProvider).value;
    return _scaffold(context, setup);
  }

  Widget _scaffold(BuildContext context, ReportSetup? setup) =>
      DefaultTabController(
        length: ReportsTab.values.length,
        initialIndex: widget.initialTab.index,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Reports'),
            actions: [
              IconButton(
                tooltip: 'Export report',
                icon: const Icon(Icons.ios_share),
                onPressed: setup == null || _exporting
                    ? null
                    : () => _export(setup),
              ),
              IconButton(
                tooltip: 'Refresh reports',
                icon: const Icon(Icons.refresh),
                onPressed: () => ref.invalidate(reportServicesProvider),
              ),
            ],
            bottom: const TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(text: 'Statements'),
                Tab(text: 'Spending'),
                Tab(text: 'Portfolio'),
                Tab(text: 'Budgets'),
                Tab(text: 'Review'),
              ],
            ),
          ),
          body: asyncView(ref.watch(reportSetupProvider), _body),
        ),
      );

  ReportPeriod _currentPeriod(ReportSetup setup) => _period ??= currentPeriod(
    _mode,
    today: setup.today,
    fyStartMonth: setup.fyStartMonth,
  );

  Future<void> _export(ReportSetup setup) async {
    if (_exporting) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _exporting = true);
    try {
      final choice = await showExportReportDialog(context);
      if (choice == null || !mounted) return;
      final period = _currentPeriod(setup);
      final s = await container.read(reportServicesProvider.future);
      if (!mounted) return;
      final lookups = await loadReportLookups(
        await container.read(servicesProvider.future),
        await container.read(investmentServicesProvider.future),
      );
      if (!mounted) return;
      final table = await loadExportTable(
        s,
        lookups,
        choice.report,
        period: period,
        today: setup.today,
      );
      final name = exportFileName(
        choice.report,
        choice.format,
        period: period,
        statementDate: statementDate(period, today: setup.today),
      );
      if (!mounted) return;
      await container
          .read(reportExporterProvider)
          .exportAndShare(table, choice.format, name);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is ReportException
                ? reportErrorMessage(e)
                : 'Could not export this report.',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _body(ReportSetup setup) {
    final period = _currentPeriod(setup);
    return Column(
      children: [
        ReportPeriodBar(
          mode: _mode,
          period: period,
          today: setup.today,
          onModeChanged: (mode) => setState(() {
            _mode = mode;
            _period = currentPeriod(
              mode,
              today: setup.today,
              fyStartMonth: setup.fyStartMonth,
            );
          }),
          onPeriodChanged: (p) => setState(() => _period = p),
        ),
        Expanded(
          child: TabBarView(
            children: [
              StatementsTab(period: period),
              SpendingTab(period: period),
              PortfolioTab(period: period),
              BudgetsTab(period: period),
              ReviewTab(period: period),
            ],
          ),
        ),
      ],
    );
  }
}
