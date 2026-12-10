import 'package:flutter/material.dart';

import '../core/money/money_format.dart';
import '../features/personal/domain/models.dart';
import '../features/reports/domain/balance_sheet.dart';
import '../features/reports/domain/income_expenditure.dart';
import 'investments/investment_labels.dart' show formatBp;
import 'ledger_forms.dart' show accountTypeLabel;
import 'phase_d/phase_d_screen.dart';
import 'reports/report_widgets.dart';
import 'reports/reports_screen.dart';

const _tabular = [FontFeature.tabularFigures()];
const _heroTop = Color(0xFF19524A);
const _heroBottom = Color(0xFF246B61);
const _mint = Color(0xFFCDEBE4);
const _forest = Color(0xFF1B6B3A);
const _terracotta = Color(0xFFA8442F);
const _teal = Color(0xFF246B61);

/// The hero Net worth card: deep-teal gradient with white / mint text.
class NetWorthCard extends StatelessWidget {
  const NetWorthCard(this.sheet, {super.key});
  final BalanceSheet sheet;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final soft = theme.textTheme.bodySmall?.copyWith(color: _mint);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          clipBehavior: Clip.antiAlias,
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [_heroTop, _heroBottom],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Net worth',
                  style: theme.textTheme.titleMedium?.copyWith(color: _mint),
                ),
                const SizedBox(height: 4),
                Text(
                  MoneyFormat.format(sheet.netWorth),
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontFeatures: _tabular,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Today · assets ${MoneyFormat.format(sheet.totalAssets)} · '
                  'liabilities ${MoneyFormat.format(sheet.liabilities)}',
                  style: soft,
                ),
                if (sheet.investmentsAsOf case final asOf?
                    when asOf != sheet.date)
                  Text('Investment values as of $asOf.', style: soft),
              ],
            ),
          ),
        ),
        ReportFlagsBanner(sheet.flags),
      ],
    );
  }
}

/// `‹ YYYY-MM ›` in a compact pill.
class MonthSelector extends StatelessWidget {
  const MonthSelector({
    super.key,
    required this.label,
    required this.onPrevious,
    required this.onNext,
  });
  final String label;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Previous month',
                onPressed: onPrevious,
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                label,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontFeatures: _tabular,
                ),
              ),
              IconButton(
                tooltip: 'Next month',
                onPressed: onNext,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Income / Expenditure / Saved / Savings rate: four columns on tablets, a
/// 2×2 grid on phones.
class MonthCards extends StatelessWidget {
  const MonthCards(this.month, this.savingsRateBp, {super.key});
  final IncomeExpenditure month;
  final int? savingsRateBp;
  @override
  Widget build(BuildContext context) {
    final rate = savingsRateBp;
    final cards = [
      FigureCard(
        'Income',
        MoneyFormat.format(month.income),
        Icons.south_west,
        _forest,
      ),
      FigureCard(
        'Expenditure',
        MoneyFormat.format(month.expenditure),
        Icons.north_east,
        _terracotta,
      ),
      FigureCard(
        'Saved',
        MoneyFormat.format(month.saved),
        Icons.savings_outlined,
        _forest,
      ),
      FigureCard(
        'Savings rate',
        rate == null ? 'Not available' : formatBp(rate),
        Icons.percent,
        _teal,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final perRow = c.maxWidth >= 680 ? 4 : 2;
            return Column(
              children: [
                for (var i = 0; i < cards.length; i += perRow)
                  // IntrinsicHeight gives the stretched cards one shared height.
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var j = i; j < i + perRow; j++) ...[
                          if (j > i) const SizedBox(width: 12),
                          Expanded(child: cards[j]),
                        ],
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        ReportFlagsBanner(month.flags),
      ],
    );
  }
}

/// One labelled KPI inside its own [Card].
class FigureCard extends StatelessWidget {
  const FigureCard(this.label, this.value, this.icon, this.color, {super.key});
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: theme.textTheme.titleMedium?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
                fontFeatures: _tabular,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A titled [Card] whose rows are separated by dividers.
class GroupedCard extends StatelessWidget {
  const GroupedCard({super.key, required this.title, required this.rows});
  final String title;
  final List<Widget> rows;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
        child: Text(title, style: Theme.of(context).textTheme.titleMedium),
      ),
      Card(
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              rows[i],
            ],
          ],
        ),
      ),
    ],
  );
}

/// One row of a [GroupedCard]: leading icon, title/subtitle, bold amount.
class AmountTile extends StatelessWidget {
  const AmountTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.amount,
    this.icon,
  });
  final String title;
  final String? subtitle;
  final String amount;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: icon == null
        ? null
        : CircleAvatar(
            radius: 18,
            backgroundColor: Theme.of(context).colorScheme.primaryContainer,
            child: Icon(icon, size: 18),
          ),
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    trailing: Text(
      amount,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.w700, fontFeatures: _tabular),
    ),
  );
}

/// Icon for an account type in the balances list.
IconData accountTypeIcon(AccountType type) => switch (type) {
  AccountType.bank => Icons.account_balance_outlined,
  AccountType.cash => Icons.payments_outlined,
  AccountType.wallet => Icons.account_balance_wallet_outlined,
  AccountType.creditCard => Icons.credit_card,
  AccountType.loan => Icons.real_estate_agent_outlined,
};

/// Subtitle of an account tile: readable type label, never the raw enum name.
String accountSubtitle(AccountType type) =>
    '${accountTypeLabel(type)} · Closing balance';

/// Shortcuts to Budgets and Rules & recurring.
class QuickLinks extends StatelessWidget {
  const QuickLinks({super.key});
  void _push(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      ActionChip(
        avatar: const Icon(Icons.savings_outlined),
        label: const Text('Budgets'),
        onPressed: () =>
            _push(context, const ReportsScreen(initialTab: ReportsTab.budgets)),
      ),
      ActionChip(
        avatar: const Icon(Icons.rule),
        label: const Text('Rules & recurring'),
        onPressed: () => _push(context, const PhaseDScreen()),
      ),
    ],
  );
}
