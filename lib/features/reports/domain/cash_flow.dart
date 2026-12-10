import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'balances.dart';
import 'facts.dart';
import 'flags.dart';
import 'period.dart';
import 'report_errors.dart';

/// Whether [type] is in the cash-flow statement's cash set (D-064 b).
///
/// This is the statement's own set: loans are not cash here, unlike the
/// cash-outlay view where they count as cash-like.
bool isCashAccount(AccountType type) => switch (type) {
  AccountType.bank || AccountType.cash || AccountType.wallet => true,
  AccountType.creditCard || AccountType.loan => false,
};

/// Grouped `transfer` legs on one cash account, keyed by the account type of
/// each leg's other leg and whether that leg is dated outside the period.
final class CashTransferLeg {
  /// Creates a group; throws [ArgumentError] on a blank id, a non-cash
  /// account type, a non-positive amount or a count below one.
  CashTransferLeg({
    required this.accountId,
    required this.accountType,
    required this.direction,
    required this.counterpartType,
    required this.counterpartOutside,
    required this.month,
    required this.amount,
    required this.count,
  }) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'Must not be blank');
    }
    if (!isCashAccount(accountType)) {
      throw ArgumentError.value(
        accountType,
        'accountType',
        'Must be a cash account',
      );
    }
    if (!amount.isPositive) {
      throw ArgumentError.value(amount.paise, 'amount', 'Must be positive');
    }
    if (count < 1) {
      throw ArgumentError.value(count, 'count', 'Must be at least 1');
    }
  }

  /// The cash account the legs are on.
  final String accountId;

  /// The type of that account (always a cash type).
  final AccountType accountType;

  /// Debit or credit.
  final EntryDirection direction;

  /// The account type of the link's other leg.
  final AccountType counterpartType;

  /// True when the other leg is dated before `from` or after `to`.
  final bool counterpartOutside;

  /// The calendar month of the legs.
  final YearMonth month;

  /// The group's sum (always positive).
  final Money amount;

  /// The group's number of legs.
  final int count;

  /// Credit → [amount], debit → `-amount`.
  Money get signedAmount =>
      direction == EntryDirection.credit ? amount : -amount;
}

/// The cash-flow statement of the cash accounts over a period (design §4.4,
/// identity test 2). Every amount is signed as its effect on cash.
final class CashFlow {
  /// Creates a statement; derived lines are computed exactly and throw
  /// [ReportException] outside 64 bits.
  CashFlow({
    required this.period,
    required this.income,
    required this.expenses,
    required this.refunds,
    required this.reimbursements,
    required this.cardSettlements,
    required this.investing,
    required this.financing,
    required this.transfersInTransit,
    required this.adjustments,
    required this.unclassified,
    required this.openingAdded,
    required this.opening,
    required this.closing,
    required this.flags,
  }) : operating = reportSum([
         income,
         expenses,
         refunds,
         reimbursements,
         cardSettlements,
       ]),
       other = reportSum([adjustments, unclassified, openingAdded]),
       change = reportSum([closing, ...negatedSummands(opening)]),
       explained = reportSum([
         income,
         expenses,
         refunds,
         reimbursements,
         cardSettlements,
         investing,
         financing,
         transfersInTransit,
         adjustments,
         unclassified,
         openingAdded,
       ]),
       unexplained = reportSum([
         closing,
         ...negatedSummands(opening),
         ...negatedSummands(income),
         ...negatedSummands(expenses),
         ...negatedSummands(refunds),
         ...negatedSummands(reimbursements),
         ...negatedSummands(cardSettlements),
         ...negatedSummands(investing),
         ...negatedSummands(financing),
         ...negatedSummands(transfersInTransit),
         ...negatedSummands(adjustments),
         ...negatedSummands(unclassified),
         ...negatedSummands(openingAdded),
       ]);

  /// The period the statement covers.
  final ReportPeriod period;

  /// `income` entries (+).
  final Money income;

  /// `expense` entries (−).
  final Money expenses;

  /// `refund` entries (+).
  final Money refunds;

  /// `reimbursement` entries (+).
  final Money reimbursements;

  /// `cardPayment` legs plus `transfer` legs whose other leg is on a card.
  final Money cardSettlements;

  /// Operating: income + expenses + refunds + reimbursements +
  /// card settlements.
  final Money operating;

  /// `investment` entries (debit −, credit +).
  final Money investing;

  /// `transfer` legs whose other leg is on a loan account.
  final Money financing;

  /// `transfer` legs whose other leg is on a cash account outside the period.
  final Money transfersInTransit;

  /// `adjustment` entries.
  final Money adjustments;

  /// `unclassified` entries.
  final Money unclassified;

  /// Configured openings of cash accounts opened inside the period after
  /// `from`.
  final Money openingAdded;

  /// Other: adjustments + unclassified + opening balances added.
  final Money other;

  /// Sum of the cash accounts' balances immediately before the period.
  final Money opening;

  /// Sum of the cash accounts' balances at the end of the period.
  final Money closing;

  /// `closing − opening`.
  final Money change;

  /// operating + investing + financing + transfers in transit + other.
  final Money explained;

  /// `change − explained`; zero on valid data, returned as is otherwise.
  final Money unexplained;

  /// Quality flags of the figures.
  final ReportFlags flags;
}

/// Builds the cash-flow statement of `facts.period`; throws [ArgumentError]
/// if a transfer leg's month is outside it and [ReportException] on overflow.
CashFlow buildCashFlow({
  required FactSet facts,
  required List<CashTransferLeg> transferLegs,
  required List<PeriodBalance> balances,
  required ReportFlags flags,
}) {
  final period = facts.period;
  final months = period.months.toSet();
  final income = <Money>[];
  final expenses = <Money>[];
  final refunds = <Money>[];
  final reimbursements = <Money>[];
  final cardSettlements = <Money>[];
  final investing = <Money>[];
  final financing = <Money>[];
  final transit = <Money>[];
  final adjustments = <Money>[];
  final unclassified = <Money>[];

  for (final fact in facts.facts) {
    if (!isCashAccount(fact.accountType)) continue;
    final line = switch (fact.kind) {
      TransactionKind.income => income,
      TransactionKind.expense => expenses,
      TransactionKind.refund => refunds,
      TransactionKind.reimbursement => reimbursements,
      TransactionKind.cardPayment => cardSettlements,
      TransactionKind.investment => investing,
      TransactionKind.adjustment => adjustments,
      TransactionKind.unclassified => unclassified,
      // Transfers come only from [transferLegs], which know the other leg.
      TransactionKind.transfer => null,
    };
    line?.add(fact.signedAmount);
  }

  for (final leg in transferLegs) {
    if (!months.contains(leg.month)) {
      throw ArgumentError.value(
        leg.month,
        'transferLegs',
        'Month outside period',
      );
    }
    final line = switch (leg.counterpartType) {
      // A cash-to-cash pair inside the period cancels and is not shown.
      AccountType.bank ||
      AccountType.cash ||
      AccountType.wallet => leg.counterpartOutside ? transit : null,
      AccountType.loan => financing,
      AccountType.creditCard => cardSettlements,
    };
    line?.add(leg.signedAmount);
  }

  final cash = [
    for (final balance in balances)
      if (isCashAccount(balance.accountType)) balance,
  ];
  return CashFlow(
    period: period,
    income: reportSum(income),
    expenses: reportSum(expenses),
    refunds: reportSum(refunds),
    reimbursements: reportSum(reimbursements),
    cardSettlements: reportSum(cardSettlements),
    investing: reportSum(investing),
    financing: reportSum(financing),
    transfersInTransit: reportSum(transit),
    adjustments: reportSum(adjustments),
    unclassified: reportSum(unclassified),
    openingAdded: openingAdded(cash, period),
    opening: reportSum(cash.map((balance) => balance.opening)),
    closing: reportSum(cash.map((balance) => balance.closing)),
    flags: flags,
  );
}
