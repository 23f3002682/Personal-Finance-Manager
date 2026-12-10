import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import '../../investments/domain/investment_codes.dart';
import '../../investments/domain/models.dart';
import 'balance_change.dart';
import 'balance_sheet.dart';
import 'balances.dart';
import 'facts.dart';
import 'flags.dart';
import 'income_expenditure.dart';
import 'period.dart';
import 'report_errors.dart';

/// Saved × 10,000 ÷ income in basis points, rounded half away from zero
/// (D-065 e); null when [income] ≤ 0.
int? savingsRateBp({required Money saved, required Money income}) {
  if (!income.isPositive) return null;
  final numerator = BigInt.from(saved.paise) * BigInt.from(10000);
  final divisor = BigInt.from(income.paise);
  final magnitude = numerator.abs();
  var quotient = magnitude ~/ divisor;
  if (BigInt.two * (magnitude % divisor) >= divisor) quotient += BigInt.one;
  final rate = numerator.isNegative ? -quotient : quotient;
  if (!rate.isValidInt) throw const ReportException(ReportErrorCode.overflow);
  return rate.toInt();
}

/// Money put into (+) or taken out of (−) a holding by [txn] (D-065 d);
/// payouts are ledger income, never capital flows (D-061 (2)).
Money capitalFlowOf(InvestmentTxn txn) => switch (txn.type) {
  InvestmentTxnType.buy ||
  InvestmentTxnType.sip ||
  InvestmentTxnType.switchIn ||
  InvestmentTxnType.charge => _requiredAmount(txn),
  InvestmentTxnType.sell ||
  InvestmentTxnType.switchOut ||
  InvestmentTxnType.maturity => -_requiredAmount(txn),
  InvestmentTxnType.opening => txn.amount ?? Money.zero,
  InvestmentTxnType.dividendReinvest ||
  InvestmentTxnType.dividendPayout ||
  InvestmentTxnType.interest ||
  InvestmentTxnType.adjustAdd ||
  InvestmentTxnType.adjustRemove => Money.zero,
};

/// Whether [txn] adds (or removes) holdings without any cost (D-065 d).
bool isAddedWithoutCost(InvestmentTxn txn) => switch (txn.type) {
  InvestmentTxnType.opening => txn.amount == null,
  InvestmentTxnType.adjustAdd || InvestmentTxnType.adjustRemove => true,
  InvestmentTxnType.buy ||
  InvestmentTxnType.sip ||
  InvestmentTxnType.sell ||
  InvestmentTxnType.switchIn ||
  InvestmentTxnType.switchOut ||
  InvestmentTxnType.dividendReinvest ||
  InvestmentTxnType.dividendPayout ||
  InvestmentTxnType.interest ||
  InvestmentTxnType.maturity ||
  InvestmentTxnType.charge => false,
};

/// Value of a unit-valued no-cost [txn] at [price], negative for
/// `adjust_remove`; null when [price] is unknown.
Money? unitAdditionValue(InvestmentTxn txn, UnitPrice? price) {
  if (!isAddedWithoutCost(txn)) {
    throw ArgumentError('Not a holding added without cost');
  }
  final units = txn.units;
  if (units == null) throw StateError('Invalid investment row');
  if (price == null) return null;
  final Money value;
  try {
    value = valueOf(units, price);
  } on RangeError {
    throw const ReportException(ReportErrorCode.overflow);
  }
  return txn.type == InvestmentTxnType.adjustRemove ? -value : value;
}

Money _requiredAmount(InvestmentTxn txn) {
  final amount = txn.amount;
  if (amount == null) throw StateError('Invalid investment row');
  return amount;
}

/// The change in net worth over a period, split into Saved + Market + Other
/// (design §4.5, identity test 3).
final class NetWorthChange {
  NetWorthChange._({
    required this.period,
    required this.openingNetWorth,
    required this.closingNetWorth,
    required this.change,
    required this.openingHoldings,
    required this.closingHoldings,
    required this.income,
    required this.saved,
    required this.savingsRateBp,
    required this.market,
    required this.capitalFlows,
    required this.netInvestedLedger,
    required this.adjustments,
    required this.unclassified,
    required this.inTransit,
    required this.openingAdded,
    required this.addedWithoutCost,
    required this.investmentNotMatched,
    required this.other,
    required this.unexplained,
    required this.flags,
  });

  /// The period the split covers.
  final ReportPeriod period;

  /// Net worth at the end of the day before the period.
  final Money openingNetWorth;

  /// Net worth at the end of the period.
  final Money closingNetWorth;

  /// `closingNetWorth − openingNetWorth`.
  final Money change;

  /// Known holdings value on the opening balance sheet.
  final Money openingHoldings;

  /// Known holdings value on the closing balance sheet.
  final Money closingHoldings;

  /// Income, from the Income & Expenditure statement.
  final Money income;

  /// Saved, from the Income & Expenditure statement.
  final Money saved;

  /// Saved ÷ income in basis points; null when income ≤ 0.
  final int? savingsRateBp;

  /// Change in holdings not explained by money in or out; null when unknown.
  final Money? market;

  /// Money put into holdings minus money taken out, from their transactions.
  final Money capitalFlows;

  /// Debits − credits of `investment` ledger entries.
  final Money netInvestedLedger;

  /// Credits − debits of `adjustment` entries.
  final Money adjustments;

  /// Credits − debits of `unclassified` entries.
  final Money unclassified;

  /// Movement legs whose other leg is outside the period.
  final Money inTransit;

  /// Configured openings of accounts opened on or after `from`.
  final Money openingAdded;

  /// Value of holdings added or removed without cost; null when unknown.
  final Money? addedWithoutCost;

  /// [capitalFlows] − [netInvestedLedger].
  final Money investmentNotMatched;

  /// Sum of the six Other lines; null when [addedWithoutCost] is null.
  final Money? other;

  /// change − saved − market − other; zero on valid data, never forced.
  final Money? unexplained;

  /// Statement flags of the period plus the value flags of both sheets.
  final ReportFlags flags;
}

/// Builds the net-worth change split; throws [ArgumentError] unless the
/// sheets and statements fit [period], and `ReportException` (overflow)
/// when a sum leaves 64 bits.
NetWorthChange buildNetWorthChange({
  required ReportPeriod period,
  required BalanceSheet opening,
  required BalanceSheet closing,
  required IncomeExpenditure incomeExpenditure,
  required BalanceChange balanceChange,
  required List<PeriodBalance> balances,
  required Money capitalFlows,
  required Money? addedWithoutCost,
}) {
  if (opening.date != period.from.addDays(-1) || closing.date != period.to) {
    throw ArgumentError('Balance sheet dates do not fit the period');
  }
  if (incomeExpenditure.period != period || balanceChange.period != period) {
    throw ArgumentError('Periods of the report inputs differ');
  }
  // Accounts opened on `from` are in BalanceChange.opening but not on the
  // opening balance sheet (D-065 d).
  final openingAdded = reportSum([
    balanceChange.openingAdded,
    for (final balance in balances)
      if (balance.openingDate == period.from) balance.configuredOpening,
  ]);
  final investmentNotMatched = reportSum([
    capitalFlows,
    ...negatedSummands(balanceChange.netInvested),
  ]);
  final other = addedWithoutCost == null
      ? null
      : reportSum([
          balanceChange.adjustments,
          balanceChange.unclassified,
          balanceChange.inTransit,
          openingAdded,
          addedWithoutCost,
          investmentNotMatched,
        ]);
  final valueUnknown =
      opening.flags.unknownValues || closing.flags.unknownValues;
  final market = addedWithoutCost == null || valueUnknown
      ? null
      : reportSum([
          closing.investments,
          ...negatedSummands(opening.investments),
          ...negatedSummands(capitalFlows),
          ...negatedSummands(addedWithoutCost),
        ]);
  final change = reportSum([
    closing.netWorth,
    ...negatedSummands(opening.netWorth),
  ]);
  final saved = incomeExpenditure.saved;
  final income = incomeExpenditure.income;
  final unexplained = market == null || other == null
      ? null
      : reportSum([
          change,
          ...negatedSummands(saved),
          ...negatedSummands(market),
          ...negatedSummands(other),
        ]);
  final statementFlags = incomeExpenditure.flags;
  return NetWorthChange._(
    period: period,
    openingNetWorth: opening.netWorth,
    closingNetWorth: closing.netWorth,
    change: change,
    openingHoldings: opening.investments,
    closingHoldings: closing.investments,
    income: income,
    saved: saved,
    savingsRateBp: savingsRateBp(saved: saved, income: income),
    market: market,
    capitalFlows: capitalFlows,
    netInvestedLedger: balanceChange.netInvested,
    adjustments: balanceChange.adjustments,
    unclassified: balanceChange.unclassified,
    inTransit: balanceChange.inTransit,
    openingAdded: openingAdded,
    addedWithoutCost: addedWithoutCost,
    investmentNotMatched: investmentNotMatched,
    other: other,
    unexplained: unexplained,
    // Not `merge`: that would count the statement months twice.
    flags: ReportFlags(
      unclassifiedCount: statementFlags.unclassifiedCount,
      incompleteStatementMonths: statementFlags.incompleteStatementMonths,
      missingStatementMonths: statementFlags.missingStatementMonths,
      inTransit: statementFlags.inTransit,
      unknownValues: valueUnknown || addedWithoutCost == null,
      staleValues: opening.flags.staleValues || closing.flags.staleValues,
      estimatedValues:
          opening.flags.estimatedValues || closing.flags.estimatedValues,
    ),
  );
}
