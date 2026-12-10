/// The investment ↔ ledger link rule (design §10, D-035). The repository's
/// `linkLedgerEntry` and the backup restore both call [ledgerLinkProblem], so
/// the rule lives once. Pure Dart: no Flutter, Drift or I/O.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'investment_codes.dart';

/// Why a link group breaks the link rule (design §10). Codes only.
enum LinkProblem {
  noTransactions,
  accountType,
  entryKind,
  txnType,
  missingAmount,
  dateWindow,
  zeroTotal,
  direction,
  amount,
}

/// The ledger side of a link, as the rule needs it.
final class LinkEntryFacts {
  const LinkEntryFacts({
    required this.date,
    required this.amount,
    required this.direction,
    required this.kind,
    required this.accountType,
  });

  final LocalDate date;
  final Money amount;
  final EntryDirection direction;
  final TransactionKind kind;
  final AccountType accountType;
}

/// One linked investment transaction, as the rule needs it.
final class LinkTxnFacts {
  const LinkTxnFacts({
    required this.date,
    required this.type,
    required this.amount,
  });

  final LocalDate date;
  final InvestmentTxnType type;
  final Money? amount;
}

/// Maximum days between the entry and each linked transaction (D-035, inclusive).
const int linkWindowDays = 7;

const Set<InvestmentTxnType> _investmentTypes = {
  InvestmentTxnType.buy,
  InvestmentTxnType.sip,
  InvestmentTxnType.sell,
  InvestmentTxnType.maturity,
  InvestmentTxnType.charge,
};

const Set<InvestmentTxnType> _incomeTypes = {
  InvestmentTxnType.dividendPayout,
  InvestmentTxnType.interest,
};

/// Transaction types an entry of [kind] may be linked to; empty for every other kind.
///
/// Switches, `opening`, `dividendReinvest` and the adjustments are never
/// linkable: no bank money moves for them.
Set<InvestmentTxnType> linkableTypes(TransactionKind kind) => switch (kind) {
  TransactionKind.investment => _investmentTypes,
  TransactionKind.income => _incomeTypes,
  _ => const {},
};

/// Null when [txns] may all be linked to [entry]; otherwise the first problem, in the order below.
LinkProblem? ledgerLinkProblem(LinkEntryFacts entry, List<LinkTxnFacts> txns) {
  if (txns.isEmpty) return LinkProblem.noTransactions;
  if (entry.accountType != AccountType.bank &&
      entry.accountType != AccountType.cash &&
      entry.accountType != AccountType.wallet) {
    return LinkProblem.accountType;
  }
  if (entry.kind != TransactionKind.investment &&
      entry.kind != TransactionKind.income) {
    return LinkProblem.entryKind;
  }

  final allowed = linkableTypes(entry.kind);
  var net = Money.zero;
  for (final txn in txns) {
    if (!allowed.contains(txn.type)) return LinkProblem.txnType;
    final amount = txn.amount;
    if (amount == null) return LinkProblem.missingAmount;
    if (entry.date.differenceInDays(txn.date).abs() > linkWindowDays) {
      return LinkProblem.dateWindow;
    }
    // Every linkable type is a plain inflow or outflow.
    net = switch (txn.type.cash) {
      CashEffect.inflow => net + amount,
      CashEffect.outflow => net - amount,
      CashEffect.none || CashEffect.optionalOutflow => net,
    };
  }

  if (net.isZero) return LinkProblem.zeroTotal;
  final needed = net.isNegative ? EntryDirection.debit : EntryDirection.credit;
  if (entry.direction != needed) return LinkProblem.direction;
  if (net.abs() != entry.amount) return LinkProblem.amount;
  return null;
}
