import '../../core/money/money.dart';
import '../../features/reports/domain/balance_sheet.dart';
import '../../features/reports/domain/cash_flow.dart';
import '../../features/reports/domain/period.dart';
import '../../features/reports/domain/report_table.dart';
import '../../features/reports/domain/spending.dart';
import 'report_period_picker.dart';
import 'report_widgets.dart';
import 'reports_providers.dart';

/// `Period: 2026-11 (2026-11-01 to 2026-11-30)`.
String periodNote(ReportPeriod p) =>
    'Period: ${periodLabel(p)} (${p.from} to ${p.to})';

TextCell _t(String text) => TextCell(text);

MoneyCell _m(Money amount) => MoneyCell(amount);

/// The Income & Expenditure statement as an exportable table.
ReportTable incomeExpenditureTable(
  IncomeExpenditureView view,
  ReportLookups lookups,
) {
  final s = view.statement;
  final rate = view.savingsRateBp;
  return ReportTable(
    title: 'Income & Expenditure',
    notes: [...flagLines(s.flags), periodNote(s.period)],
    columns: const ['Section', 'Line', 'Amount (₹)'],
    rows: [
      for (final line in s.incomeLines)
        [
          _t('Income'),
          _t(
            line.incomeSourceId != null
                ? lookups.incomeSource(line.incomeSourceId!)
                : lookups.category(line.categoryId),
          ),
          _m(line.amount),
        ],
      [_t('Income'), _t('Total income'), _m(s.income)],
      for (final line in s.expenditureLines)
        [
          _t('Expenditure'),
          _t(lookups.category(line.categoryId)),
          _m(line.amount),
        ],
      [_t('Expenditure'), _t('Total expenditure'), _m(s.expenditure)],
      [
        _t('Reimbursements'),
        _t('Reimbursements received'),
        _m(s.reimbursements),
      ],
      [_t('Saved'), _t('Saved'), _m(s.saved)],
      [
        _t('Saved'),
        _t('Savings rate (%)'),
        rate == null ? _t('Not available') : PercentCell(rate),
      ],
    ],
  );
}

/// The balance sheet as an exportable table.
ReportTable balanceSheetTable(BalanceSheet b, ReportLookups lookups) {
  final asOf = b.investmentsAsOf;
  return ReportTable(
    title: 'Balance sheet',
    notes: [
      ...flagLines(b.flags),
      'Date: ${b.date}',
      if (asOf != null && asOf != b.date) 'Investment values as of $asOf.',
    ],
    columns: const ['Section', 'Line', 'Amount (₹)'],
    rows: [
      for (final a in b.assetAccounts)
        [_t('Assets'), _t(lookups.account(a.accountId)), _m(a.balance)],
      for (final e in b.investmentsByCategory.entries)
        [
          _t('Assets'),
          _t(
            lookups.instrumentCategory(e.key) +
                (b.categoriesWithUnknown.contains(e.key)
                    ? ' (some values unknown)'
                    : ''),
          ),
          _m(e.value),
        ],
      [_t('Assets'), _t('Total assets'), _m(b.totalAssets)],
      for (final a in b.liabilityAccounts)
        [_t('Liabilities'), _t(lookups.account(a.accountId)), _m(a.owed)],
      [_t('Liabilities'), _t('Total liabilities'), _m(b.liabilities)],
      [_t('Net worth'), _t('Net worth'), _m(b.netWorth)],
    ],
  );
}

/// The cash-flow statement as an exportable table.
ReportTable cashFlowTable(CashFlow c) => ReportTable(
  title: 'Cash flow',
  notes: [...flagLines(c.flags), periodNote(c.period)],
  columns: const ['Line', 'Amount (₹)'],
  rows: [
    [_t('Opening cash'), _m(c.opening)],
    [_t('Income'), _m(c.income)],
    [_t('Expenses'), _m(c.expenses)],
    [_t('Refunds'), _m(c.refunds)],
    [_t('Reimbursements'), _m(c.reimbursements)],
    [_t('Card settlements'), _m(c.cardSettlements)],
    [_t('Operating'), _m(c.operating)],
    [_t('Investing'), _m(c.investing)],
    [_t('Financing'), _m(c.financing)],
    [_t('Transfers in transit'), _m(c.transfersInTransit)],
    [_t('Adjustments'), _m(c.adjustments)],
    [_t('Unclassified'), _m(c.unclassified)],
    [_t('Opening balances added'), _m(c.openingAdded)],
    [_t('Closing cash'), _m(c.closing)],
    if (!c.unexplained.isZero) [_t('Unexplained'), _m(c.unexplained)],
  ],
);

/// Spending by top-level category as an exportable table.
ReportTable spendingByCategoryTable(
  SpendingByCategory s,
  ReportLookups lookups,
) => ReportTable(
  title: 'Spending by category',
  notes: [
    ...flagLines(s.flags),
    periodNote(s.period),
    'Purchases view: card spending counts when you buy, refunds are netted. '
        'Sub-categories roll up into their current parent.',
  ],
  columns: const ['Category', 'Own (₹)', 'Sub-categories (₹)', 'Total (₹)'],
  rows: [
    for (final line in s.lines)
      [
        _t(lookups.category(line.categoryId)),
        _m(line.own),
        _m(line.childrenTotal),
        _m(line.total),
      ],
    [_t('Total'), const BlankCell(), const BlankCell(), _m(s.total)],
  ],
);
