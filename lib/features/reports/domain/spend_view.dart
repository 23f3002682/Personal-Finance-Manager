import '../../../core/money/money.dart';
import '../../personal/domain/ledger_calculator.dart';
import '../../personal/domain/models.dart';
import 'facts.dart';

/// How one entry affects spending in [view]: `1` adds, `-1` reduces, `0` none.
///
/// Mirrors `LedgerCalculator`'s spend rules exactly (the parity bridge).
int spendSign(
  LedgerView view,
  TransactionKind kind,
  AccountType accountType,
  EntryDirection direction,
) {
  final cashLike = _isCashLike(accountType);
  final purchases = view == LedgerView.purchases;
  return switch (kind) {
    TransactionKind.expense => purchases || cashLike ? 1 : 0,
    TransactionKind.cardPayment =>
      !purchases && cashLike && direction == EntryDirection.debit ? 1 : 0,
    TransactionKind.refund => purchases || cashLike ? -1 : 0,
    TransactionKind.reimbursement => !purchases && cashLike ? -1 : 0,
    TransactionKind.income ||
    TransactionKind.transfer ||
    TransactionKind.adjustment ||
    TransactionKind.investment ||
    TransactionKind.unclassified => 0,
  };
}

/// Net spending of [facts] in [view].
Money spendTotal(FactSet facts, LedgerView view) => reportSum([
  for (final fact in facts.facts) fact.amount * _sign(fact, view),
]);

/// Net spending of [facts] in [view] by category; unmodifiable.
///
/// A category is present when at least one of its facts affects spending,
/// even if the amounts cancel to zero (as in `LedgerCalculator`).
Map<ReportCategory, Money> spendByCategory(FactSet facts, LedgerView view) {
  final parts = <ReportCategory, List<Money>>{};
  for (final fact in facts.facts) {
    final sign = _sign(fact, view);
    if (sign == 0) continue;
    parts.putIfAbsent(_categoryOf(fact), () => []).add(fact.amount * sign);
  }
  return Map.unmodifiable({
    for (final entry in parts.entries) entry.key: reportSum(entry.value),
  });
}

int _sign(LedgerFact fact, LedgerView view) =>
    spendSign(view, fact.kind, fact.accountType, fact.direction);

ReportCategory _categoryOf(LedgerFact fact) {
  if (fact.kind == TransactionKind.cardPayment) {
    return ReportCategory.creditCardPayments;
  }
  final categoryId = fact.categoryId;
  return categoryId == null
      ? ReportCategory.uncategorized
      : ReportCategory(categoryId: categoryId);
}

// Loans are cash-like: interest charged to a loan is a real cost.
bool _isCashLike(AccountType type) => switch (type) {
  AccountType.bank => true,
  AccountType.cash => true,
  AccountType.wallet => true,
  AccountType.loan => true,
  AccountType.creditCard => false,
};
