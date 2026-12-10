import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../features/reports/domain/balance_sheet.dart';
import '../../features/reports/domain/cash_flow.dart';
import '../../features/reports/domain/period.dart';
import '../investments/investment_labels.dart';
import '../phase_d/phase_d_common.dart';
import 'report_period_picker.dart';
import 'report_widgets.dart';
import 'reports_providers.dart';

/// Income & Expenditure, Balance sheet and Cash flow of [period].
class StatementsTab extends ConsumerWidget {
  const StatementsTab({super.key, required this.period});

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
    final date = statementDate(period, today: today);
    final income = _IncomeSection(period: period, lookups: lookupsValue);
    final balance = _BalanceSection(date: date, lookups: lookupsValue);
    final cash = _CashFlowSection(period: period);
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 1000) {
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [income, balance, cash],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [income],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [balance, cash],
              ),
            ),
          ],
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

class _IncomeSection extends ConsumerWidget {
  const _IncomeSection({required this.period, required this.lookups});

  final ReportPeriod period;
  final ReportLookups lookups;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SectionTitle('Income & Expenditure'),
      _section(ref.watch(incomeExpenditureProvider(period)), (view) {
        final s = view.statement;
        final rate = view.savingsRateBp;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportFlagsBanner(s.flags),
            for (final line in s.incomeLines)
              MoneyRow(
                label: line.incomeSourceId != null
                    ? lookups.incomeSource(line.incomeSourceId!)
                    : lookups.category(line.categoryId),
                amount: line.amount,
              ),
            MoneyRow(label: 'Total income', amount: s.income, bold: true),
            for (final line in s.expenditureLines)
              MoneyRow(
                label: lookups.category(line.categoryId),
                amount: line.amount,
              ),
            MoneyRow(
              label: 'Total expenditure',
              amount: s.expenditure,
              bold: true,
            ),
            MoneyRow(
              label: 'Reimbursements received',
              amount: s.reimbursements,
            ),
            MoneyRow(label: 'Saved', amount: s.saved, bold: true),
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

class _BalanceSection extends ConsumerWidget {
  const _BalanceSection({required this.date, required this.lookups});

  final LocalDate date;
  final ReportLookups lookups;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SectionTitle('Balance sheet on $date'),
      _section(ref.watch(balanceSheetProvider(date)), (BalanceSheet b) {
        final asOf = b.investmentsAsOf;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportFlagsBanner(b.flags),
            const _Subheading('Assets'),
            for (final a in b.assetAccounts)
              MoneyRow(label: lookups.account(a.accountId), amount: a.balance),
            for (final e in b.investmentsByCategory.entries)
              MoneyRow(
                label:
                    lookups.instrumentCategory(e.key) +
                    (b.categoriesWithUnknown.contains(e.key)
                        ? ' (some values unknown)'
                        : ''),
                amount: e.value,
              ),
            MoneyRow(label: 'Total assets', amount: b.totalAssets, bold: true),
            const _Subheading('Liabilities'),
            for (final a in b.liabilityAccounts)
              MoneyRow(label: lookups.account(a.accountId), amount: a.owed),
            MoneyRow(
              label: 'Total liabilities',
              amount: b.liabilities,
              bold: true,
            ),
            MoneyRow(label: 'Net worth', amount: b.netWorth, bold: true),
            if (asOf != null && asOf != date)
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

class _CashFlowSection extends ConsumerWidget {
  const _CashFlowSection({required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SectionTitle('Cash flow'),
      _section(ref.watch(cashFlowProvider(period)), (CashFlow c) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportFlagsBanner(c.flags),
            MoneyRow(label: 'Opening cash', amount: c.opening),
            MoneyRow(label: 'Income', amount: c.income),
            MoneyRow(label: 'Expenses', amount: c.expenses),
            MoneyRow(label: 'Refunds', amount: c.refunds),
            MoneyRow(label: 'Reimbursements', amount: c.reimbursements),
            MoneyRow(label: 'Card settlements', amount: c.cardSettlements),
            MoneyRow(label: 'Operating', amount: c.operating, bold: true),
            MoneyRow(label: 'Investing', amount: c.investing),
            MoneyRow(label: 'Financing', amount: c.financing),
            MoneyRow(
              label: 'Transfers in transit',
              amount: c.transfersInTransit,
            ),
            MoneyRow(label: 'Adjustments', amount: c.adjustments),
            MoneyRow(label: 'Unclassified', amount: c.unclassified),
            MoneyRow(label: 'Opening balances added', amount: c.openingAdded),
            MoneyRow(label: 'Closing cash', amount: c.closing, bold: true),
            if (!c.unexplained.isZero)
              MoneyRow(label: 'Unexplained', amount: c.unexplained),
          ],
        );
      }),
    ],
  );
}

class _Subheading extends StatelessWidget {
  const _Subheading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
}
