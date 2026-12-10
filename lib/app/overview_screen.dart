import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/dates/local_date.dart';
import '../core/money/money_format.dart';
import '../features/personal/domain/ledger_calculator.dart';
import '../features/reports/domain/balance_sheet.dart';
import '../features/reports/domain/income_expenditure.dart';
import '../features/reports/domain/networth_change.dart';
import '../features/reports/domain/period.dart';
import 'app_services.dart';
import 'overview_widgets.dart';
import 'reports/reports_providers.dart';

/// Live net worth, one month's income statement and its savings rate.
typedef OverviewFigures = ({
  BalanceSheet netWorth,
  IncomeExpenditure month,
  int? savingsRateBp,
});

/// The Overview hero figures for [month]. Watching [snapshotProvider] makes it
/// refresh whenever the ledger changes.
final overviewFiguresProvider = FutureProvider.autoDispose
    .family<OverviewFigures, YearMonth>((ref, month) async {
      await ref.watch(snapshotProvider.future);
      final s = await ref.watch(reportServicesProvider.future);
      final netWorth = await s.netWorth.now();
      final statement = await s.reports.incomeExpenditure(
        ReportPeriod.month(month),
      );
      return (
        netWorth: netWorth,
        month: statement,
        savingsRateBp: savingsRateBp(
          saved: statement.saved,
          income: statement.income,
        ),
      );
    });

/// The Overview: hero figures, month view, account balances, categories.
class OverviewScreen extends ConsumerStatefulWidget {
  const OverviewScreen({
    super.key,
    required this.services,
    required this.snapshot,
  });
  final AppServices services;
  final OverviewSnapshot snapshot;
  @override
  ConsumerState<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends ConsumerState<OverviewScreen> {
  late YearMonth _month = widget.services.clock.today().yearMonth;
  LedgerView _view = LedgerView.cashOutlay;
  @override
  Widget build(BuildContext context) {
    final data = widget.snapshot;
    const calculator = LedgerCalculator();
    final report = calculator.report(
      accounts: data.accounts,
      transactions: data.entries,
      view: _view,
      from: _month.firstDay,
      to: _month.lastDay,
    );
    final balances = calculator.accountBalances(
      accounts: data.accounts,
      transactions: data.entries,
      to: _month.lastDay,
    );
    final figures = ref.watch(overviewFiguresProvider(_month));
    final theme = Theme.of(context);
    final categories =
        [
          for (final e in report.byCategory.entries)
            (e.key.label ?? data.categoryName(e.key.categoryId), e.value),
        ]..sort((a, b) {
          // Largest first, like the Budgets "Not budgeted" list; ties by name.
          final byAmount = b.$2.compareTo(a.$2);
          return byAmount != 0 ? byAmount : a.$1.compareTo(b.$1);
        });
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 100),
      children: [
        figures.when(
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => const Text('Could not load net worth.'),
          data: (f) => NetWorthCard(f.netWorth),
        ),
        MonthSelector(
          label: _month.toIso(),
          onPrevious: _month == YearMonth(1, 1)
              ? null
              : () => setState(() => _month = _month.previous),
          onNext: _month == YearMonth(9999, 12)
              ? null
              : () => setState(() => _month = _month.next),
        ),
        if (figures.hasValue)
          MonthCards(
            figures.requireValue.month,
            figures.requireValue.savingsRateBp,
          ),
        const SizedBox(height: 6),
        const QuickLinks(),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<LedgerView>(
                  segments: const [
                    ButtonSegment(
                      value: LedgerView.cashOutlay,
                      label: Text('Cash outlay'),
                    ),
                    ButtonSegment(
                      value: LedgerView.purchases,
                      label: Text('Purchases'),
                    ),
                  ],
                  selected: {_view},
                  onSelectionChanged: (v) => setState(() => _view = v.single),
                ),
                const SizedBox(height: 16),
                // Keyed through a wrapper so a finder can scope to this
                // figure's Text.
                KeyedSubtree(
                  key: const Key('overview-spending-total'),
                  child: Text(
                    MoneyFormat.format(report.total),
                    style: theme.textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _view == LedgerView.cashOutlay
                      ? 'Bank/cash/wallet spending, including card bill payments. Excludes own-account transfers.'
                      : 'Purchases, including credit cards, net of refunds. Excludes bill payments.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (report.isProvisional)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Provisional · ${report.unclassifiedCount} entries need classification.',
              ),
            ),
          ),
        const SizedBox(height: 24),
        if (data.accounts.isEmpty) ...[
          Text(
            'Account balances at month end',
            style: theme.textTheme.titleMedium,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'Start by adding an account using the wallet icon above.',
            ),
          ),
        ] else
          GroupedCard(
            title: 'Account balances at month end',
            rows: [
              for (final account in data.accounts)
                AmountTile(
                  icon: accountTypeIcon(account.type),
                  title:
                      '${account.name}${account.archived ? ' (archived)' : ''}',
                  subtitle: accountSubtitle(account.type),
                  amount: MoneyFormat.format(
                    balances[account.id]!.closingBalance,
                  ),
                ),
            ],
          ),
        if (categories.isNotEmpty) ...[
          const SizedBox(height: 16),
          GroupedCard(
            title: 'Categories',
            rows: [
              for (final (name, amount) in categories)
                AmountTile(title: name, amount: MoneyFormat.format(amount)),
            ],
          ),
        ],
      ],
    );
  }
}
