// Shared builders for the pure insight-rule tests (TASK-115); not a test.
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/domain/budget_month.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balance_change.dart';
import 'package:expense_manager/features/reports/domain/balance_sheet.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/income_expenditure.dart';
import 'package:expense_manager/features/reports/domain/insight_rules.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/domain/networth_change.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:expense_manager/features/reports/domain/spending_breakdowns.dart';

/// April 2024: its averages read Jan–Mar, its medians Oct–Mar.
final insightMonth = YearMonth(2024, 4);

/// Spending of [month] with one top-level line per entry of [totals].
SpendingByCategory spendingOf(YearMonth month, Map<String?, int> totals) =>
    SpendingByCategory(
      period: ReportPeriod.month(month),
      tagId: null,
      lines: [
        for (final MapEntry(key: id, value: paise) in totals.entries)
          CategorySpend(
            categoryId: id,
            own: Money(paise),
            children: const [],
            childrenTotal: Money.zero,
            total: Money(paise),
          ),
      ],
      total: Money(totals.values.fold(0, (a, b) => a + b)),
      flags: ReportFlags.none,
    );

/// Merchant spending of [month]; values are (paise, count).
MerchantSpending merchantsOf(YearMonth month, Map<String?, (int, int)> lines) =>
    MerchantSpending(
      period: ReportPeriod.month(month),
      tagId: null,
      lines: [
        for (final MapEntry(key: merchant, value: (paise, count))
            in lines.entries)
          MerchantSpend(merchant: merchant, amount: Money(paise), count: count),
      ],
      total: Money(lines.values.fold(0, (a, b) => a + b.$1)),
      flags: ReportFlags.none,
    );

/// A budget month of [month] with [lines]; `exists` follows the lines.
BudgetMonthView budgetOf(
  YearMonth month, [
  List<BudgetLine> lines = const [],
  bool? exists,
]) => BudgetMonthView(
  month: month,
  exists: exists ?? lines.isNotEmpty,
  lines: lines,
  planned: Money(lines.fold(0, (a, b) => a + b.planned.paise)),
  actual: Money(lines.fold(0, (a, b) => a + b.actual.paise)),
  unbudgeted: const [],
  unbudgetedActual: Money.zero,
  flags: ReportFlags.none,
);

/// A net-worth change of [month] (change 30,000, saved 30,000); with
/// [knownValues] false, market and other are unknown.
NetWorthChange netWorthOf(YearMonth month, {bool knownValues = true}) {
  final period = ReportPeriod.month(month);
  BalanceSheet sheet(LocalDate date, int paise) => buildBalanceSheet(
    date: date,
    balances: [
      PeriodBalance(
        accountId: 'a-bank',
        accountType: AccountType.bank,
        openingDate: LocalDate(2000, 1, 1),
        configuredOpening: Money.zero,
        opening: Money(paise),
        closing: Money(paise),
      ),
    ],
    portfolio: const PortfolioValue(
      knownTotal: Money.zero,
      byCategory: {},
      categoriesWithUnknown: [],
      unknownCount: 0,
      hasStale: false,
      hasEstimate: false,
    ),
    holdingValues: const [],
    statementGaps: (incomplete: 0, missing: 0),
  );
  return buildNetWorthChange(
    period: period,
    opening: sheet(period.from.addDays(-1), 100000),
    closing: sheet(period.to, 130000),
    incomeExpenditure: IncomeExpenditure(
      period: period,
      incomeLines: const [],
      income: const Money(50000),
      expenditureLines: const [],
      expenditure: const Money(20000),
      reimbursements: Money.zero,
      reimbursementCount: 0,
      saved: const Money(30000),
      flags: ReportFlags.none,
    ),
    balanceChange: BalanceChange(
      period: period,
      opening: Money.zero,
      closing: Money.zero,
      saved: const Money(30000),
      adjustments: Money.zero,
      unclassified: Money.zero,
      inTransit: Money.zero,
      netInvested: Money.zero,
      openingAdded: Money.zero,
      flags: ReportFlags.none,
    ),
    balances: const [],
    capitalFlows: Money.zero,
    addedWithoutCost: knownValues ? Money.zero : null,
  );
}

/// An expense entry for the large-transaction rule.
InsightExpense expenseOf(
  String id,
  LocalDate date,
  int paise, {
  String? category = 'food',
  String? merchant,
}) => InsightExpense(
  entryId: id,
  date: date,
  categoryId: category,
  merchant: merchant,
  amount: Money(paise),
);

/// Inputs for [insightMonth] (or [month]); every rule is quiet by default
/// and history starts six months earlier.
InsightInputs inputsOf({
  YearMonth? month,
  YearMonth? firstEntryMonth,
  bool noEntries = false,
  Map<String?, int> spending = const {},
  List<Map<String?, int>> previous = const [{}, {}, {}],
  Map<String?, (int, int)> merchants = const {},
  Set<String> seenBefore = const {},
  List<InsightExpense> expenses = const [],
  BudgetMonthView? budget,
  int? savingsRateBp,
  List<int?> previousRates = const [null, null, null],
  List<RecurringDifference> recurring = const [],
  ReportFlags? flags,
  SpendingByCategory? spendingOverride,
  MerchantSpending? merchantsOverride,
  NetWorthChange? netWorthOverride,
}) {
  final m = month ?? insightMonth;
  return InsightInputs(
    month: m,
    firstEntryMonth: noEntries ? null : firstEntryMonth ?? m.addMonths(-6),
    spending: spendingOverride ?? spendingOf(m, spending),
    previousSpending: [
      for (var i = 0; i < previous.length; i++)
        spendingOf(m.addMonths(-1 - i), previous[i]),
    ],
    merchants: merchantsOverride ?? merchantsOf(m, merchants),
    merchantsSeenBefore: seenBefore,
    expenses: expenses,
    budget: budget ?? budgetOf(m),
    savingsRateBp: savingsRateBp,
    previousSavingsRatesBp: previousRates,
    netWorthChange: netWorthOverride ?? netWorthOf(m),
    recurring: recurring,
    flags: flags ?? ReportFlags.none,
  );
}

/// The shown insights of [inputs] without the pinned net-worth split.
List<Insight> rankedOf(InsightInputs inputs) =>
    buildMonthlyInsights(inputs).shown.skip(1).toList();
