import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../investments/domain/portfolio_value.dart';
import '../../investments/domain/valuation.dart';
import '../../personal/domain/models.dart';
import 'balances.dart';
import 'facts.dart';
import 'flags.dart';
import 'report_errors.dart';

/// One account on a balance sheet, with its signed ledger balance.
final class BalanceSheetAccount {
  /// Creates a line for [accountId].
  const BalanceSheetAccount({
    required this.accountId,
    required this.accountType,
    required this.balance,
  });

  /// The account.
  final String accountId;

  /// The account's type.
  final AccountType accountType;

  /// The balance at the end of the sheet's date, signed as in the ledger.
  final Money balance;

  /// Positive amount owed for a liability account (`Money.zero` if non-negative);
  /// throws `ReportException(overflow)` if [balance] is `Money.min`.
  Money get owed {
    if (!balance.isNegative) return Money.zero;
    try {
      return -balance;
    } on RangeError {
      throw const ReportException(ReportErrorCode.overflow);
    }
  }
}

/// Assets, liabilities and net worth at the end of one date (D-064 a).
final class BalanceSheet {
  BalanceSheet._({
    required this.date,
    required this.assetAccounts,
    required this.liabilityAccounts,
    required this.accountAssets,
    required this.liabilities,
    required this.investmentsByCategory,
    required this.categoriesWithUnknown,
    required this.investments,
    required this.investmentsAsOf,
    required this.totalAssets,
    required this.netWorth,
    required this.flags,
  });

  /// The date the sheet is drawn up at (end of day).
  final LocalDate date;

  /// Accounts with a positive balance, by account type then id.
  final List<BalanceSheetAccount> assetAccounts;

  /// Accounts with a negative balance, by account type then id.
  final List<BalanceSheetAccount> liabilityAccounts;

  /// Sum of the positive account balances.
  final Money accountAssets;

  /// Sum of what the negative accounts owe, as a positive amount.
  final Money liabilities;

  /// Known investment value per instrument category id (always assets).
  final Map<String, Money> investmentsByCategory;

  /// Category ids with at least one holding of unknown value.
  final List<String> categoriesWithUnknown;

  /// Known investment value in total.
  final Money investments;

  /// Earliest as-of date of a held holding with a known value, if any.
  final LocalDate? investmentsAsOf;

  /// [accountAssets] + [investments].
  final Money totalAssets;

  /// [totalAssets] − [liabilities].
  final Money netWorth;

  /// Statement and valuation flags; never provisional or in transit.
  final ReportFlags flags;
}

/// Builds the balance sheet at the end of [date]; throws `ReportException`
/// (overflow) when a sum leaves 64 bits.
BalanceSheet buildBalanceSheet({
  required LocalDate date,
  required List<PeriodBalance> balances,
  required PortfolioValue portfolio,
  required Iterable<HoldingValue> holdingValues,
  required ({int incomplete, int missing}) statementGaps,
}) {
  final assets = <BalanceSheetAccount>[];
  final owed = <BalanceSheetAccount>[];
  for (final balance in balances) {
    final closing = balance.closing;
    // Zero balances (including accounts not yet open) are not listed.
    if (closing.isZero) continue;
    final line = BalanceSheetAccount(
      accountId: balance.accountId,
      accountType: balance.accountType,
      balance: closing,
    );
    (closing.isPositive ? assets : owed).add(line);
  }
  assets.sort(_compareAccounts);
  owed.sort(_compareAccounts);

  final accountAssets = reportSum([for (final a in assets) a.balance]);
  final liabilities = reportSum([
    for (final a in owed) ...negatedSummands(a.balance),
  ]);
  final investments = portfolio.knownTotal;
  final totalAssets = reportSum([accountAssets, investments]);
  final netWorth = reportSum([totalAssets, ...negatedSummands(liabilities)]);

  return BalanceSheet._(
    date: date,
    assetAccounts: List.unmodifiable(assets),
    liabilityAccounts: List.unmodifiable(owed),
    accountAssets: accountAssets,
    liabilities: liabilities,
    investmentsByCategory: Map.unmodifiable(portfolio.byCategory),
    categoriesWithUnknown: List.unmodifiable(portfolio.categoriesWithUnknown),
    investments: investments,
    investmentsAsOf: _earliestKnownAsOf(holdingValues),
    totalAssets: totalAssets,
    netWorth: netWorth,
    flags: ReportFlags(
      incompleteStatementMonths: statementGaps.incomplete,
      missingStatementMonths: statementGaps.missing,
      unknownValues: portfolio.hasUnknown,
      staleValues: portfolio.hasStale,
      estimatedValues: portfolio.hasEstimate,
    ),
  );
}

LocalDate? _earliestKnownAsOf(Iterable<HoldingValue> values) {
  LocalDate? earliest;
  for (final value in values) {
    final asOf = value.asOf;
    if (value.value == null || value.basis == ValueBasis.notHeld) continue;
    if (asOf == null) continue;
    if (earliest == null || asOf.isBefore(earliest)) earliest = asOf;
  }
  return earliest;
}

int _compareAccounts(BalanceSheetAccount a, BalanceSheetAccount b) {
  final byType = a.accountType.index.compareTo(b.accountType.index);
  return byType != 0 ? byType : a.accountId.compareTo(b.accountId);
}
