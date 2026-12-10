import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'balances.dart';
import 'facts.dart';
import 'flags.dart';
import 'income_expenditure.dart';
import 'period.dart';

/// The change in all account balances over a period, explained line by line
/// (design §4.2, identity test 1).
final class BalanceChange {
  /// Creates a statement.
  const BalanceChange({
    required this.period,
    required this.opening,
    required this.closing,
    required this.saved,
    required this.adjustments,
    required this.unclassified,
    required this.inTransit,
    required this.netInvested,
    required this.openingAdded,
    required this.flags,
  });

  /// The period the statement covers.
  final ReportPeriod period;

  /// Sum of every account's balance immediately before the period.
  final Money opening;

  /// Sum of every account's balance at the end of the period.
  final Money closing;

  /// Saved, from the Income & Expenditure statement.
  final Money saved;

  /// Credits − debits of `adjustment` entries.
  final Money adjustments;

  /// Credits − debits of `unclassified` entries.
  final Money unclassified;

  /// Credits − debits of movement legs whose other leg is outside the period.
  final Money inTransit;

  /// Debits − credits of `investment` entries (positive when money went in).
  final Money netInvested;

  /// Configured openings of accounts opened inside the period after `from`.
  final Money openingAdded;

  /// Quality flags of the figures.
  final ReportFlags flags;

  /// `closing − opening`.
  Money get change => reportSum([closing, ...negatedSummands(opening)]);

  /// saved + adjustments + unclassified + inTransit − netInvested +
  /// openingAdded.
  Money get explained => reportSum([
    saved,
    adjustments,
    unclassified,
    inTransit,
    ...negatedSummands(netInvested),
    openingAdded,
  ]);

  /// `change − explained`; zero on valid data, returned as is otherwise.
  Money get unexplained => reportSum([
    closing,
    ...negatedSummands(opening),
    ...negatedSummands(saved),
    ...negatedSummands(adjustments),
    ...negatedSummands(unclassified),
    ...negatedSummands(inTransit),
    netInvested,
    ...negatedSummands(openingAdded),
  ]);
}

/// Builds the balance-change statement; throws [ArgumentError] unless
/// [facts], [transit] and [incomeExpenditure] share one period.
BalanceChange buildBalanceChange({
  required IncomeExpenditure incomeExpenditure,
  required FactSet facts,
  required FactSet transit,
  required List<PeriodBalance> balances,
}) {
  final period = facts.period;
  if (transit.period != period || incomeExpenditure.period != period) {
    throw ArgumentError('Periods of the report inputs differ');
  }
  Money creditsLessDebits(LedgerLine line) =>
      facts.signedTotal((fact) => ledgerLineOf(fact.kind) == line);
  return BalanceChange(
    period: period,
    opening: reportSum(balances.map((balance) => balance.opening)),
    closing: reportSum(balances.map((balance) => balance.closing)),
    saved: incomeExpenditure.saved,
    adjustments: creditsLessDebits(LedgerLine.adjustment),
    unclassified: creditsLessDebits(LedgerLine.unclassified),
    inTransit: transit.signedTotal(),
    netInvested: reportSum([
      for (final fact in facts.facts)
        if (ledgerLineOf(fact.kind) == LedgerLine.investment)
          fact.direction == EntryDirection.debit ? fact.amount : -fact.amount,
    ]),
    openingAdded: openingAdded(balances, period),
    flags: incomeExpenditure.flags,
  );
}
