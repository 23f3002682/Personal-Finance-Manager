import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import 'models.dart';

enum LedgerView { cashOutlay, purchases }

/// A category key that cannot collide with repository category IDs.
///
/// Ordinary category names are resolved by ID by the caller. The two built-in
/// buckets have [label]s and no category ID.
final class ReportCategory {
  factory ReportCategory({required String categoryId}) {
    if (categoryId.trim().isEmpty) {
      throw ArgumentError.value(categoryId, 'categoryId', 'Must not be blank');
    }
    return ReportCategory._(categoryId: categoryId);
  }

  const ReportCategory._({this.categoryId, this.isCreditCardPayment = false});

  static const uncategorized = ReportCategory._();
  static const creditCardPayments = ReportCategory._(isCreditCardPayment: true);

  final String? categoryId;
  final bool isCreditCardPayment;

  String? get label => isCreditCardPayment
      ? 'Credit-card payments'
      : categoryId == null
      ? 'Uncategorized'
      : null;

  @override
  bool operator ==(Object other) =>
      other is ReportCategory &&
      other.categoryId == categoryId &&
      other.isCreditCardPayment == isCreditCardPayment;

  @override
  int get hashCode => Object.hash(categoryId, isCreditCardPayment);
}

/// Balances immediately before a range's entries and at its inclusive end.
///
/// With no range start, [openingBalance] is the configured opening balance
/// (zero if the account has not opened by the range end). With a start, it
/// includes all earlier entries. A not-yet-open account has a zero balance.
final class AccountBalance {
  const AccountBalance._({
    required this.accountId,
    required this.openingBalance,
    required this.closingBalance,
  });

  final String accountId;
  final Money openingBalance;
  final Money closingBalance;

  /// Can throw if this delta, unlike its endpoints, exceeds signed 64-bit paise.
  Money get netChange => closingBalance - openingBalance;
}

/// Net spend and completeness for one period. Refund-only totals may be negative.
final class LedgerSummary {
  LedgerSummary._({
    required this.total,
    required Map<ReportCategory, Money> byCategory,
    required this.unclassifiedCount,
  }) : byCategory = Map.unmodifiable(byCategory);

  final Money total;
  final Map<ReportCategory, Money> byCategory;
  final int unclassifiedCount;

  bool get isProvisional => unclassifiedCount != 0;
}

/// An immutable report; month and calendar-year maps are chronological and
/// sparse (only periods with ledger rows are present, including nonspend rows).
final class LedgerReport {
  LedgerReport._({
    required this.view,
    required this.from,
    required this.to,
    required this.summary,
    required Map<YearMonth, LedgerSummary> byMonth,
    required Map<int, LedgerSummary> byYear,
  }) : byMonth = Map.unmodifiable(byMonth),
       byYear = Map.unmodifiable(byYear);

  final LedgerView view;
  final LocalDate? from;
  final LocalDate? to;
  final LedgerSummary summary;
  final Map<YearMonth, LedgerSummary> byMonth;
  final Map<int, LedgerSummary> byYear;

  Money get total => summary.total;
  Map<ReportCategory, Money> get byCategory => summary.byCategory;
  int get unclassifiedCount => summary.unclassifiedCount;
  bool get isProvisional => summary.isProvisional;
}

/// Pure calculations over complete ledger snapshots, with inclusive date bounds.
///
/// Archived accounts still participate. All supplied rows are validated, even
/// outside the requested range: unknown/duplicate IDs, pre-opening entries and
/// invalid card-payment legs fail rather than silently understating totals.
/// Linked-leg completeness is a repository responsibility; no leg is inferred.
/// Every returned monetary total must fit signed 64-bit paise, but intermediate
/// accumulation is unbounded and independent of row order.
final class LedgerCalculator {
  const LedgerCalculator();

  Map<String, AccountBalance> accountBalances({
    required Iterable<Account> accounts,
    required Iterable<LedgerTransaction> transactions,
    LocalDate? from,
    LocalDate? to,
  }) {
    _validateRange(from, to);
    final ledger = _LedgerInput(accounts: accounts, transactions: transactions);
    final opening = <String, _ExactSum>{};
    final closing = <String, _ExactSum>{};
    for (final account in ledger.accounts.values) {
      final openedByEnd = to == null || !account.openingDate.isAfter(to);
      opening[account.id] = _ExactSum();
      closing[account.id] = _ExactSum();
      if (openedByEnd) {
        closing[account.id]!.add(account.openingBalance);
        if (from == null || !account.openingDate.isAfter(from)) {
          opening[account.id]!.add(account.openingBalance);
        }
      }
    }
    for (final transaction in ledger.transactions) {
      if (to != null && transaction.date.isAfter(to)) continue;
      final isDebit = transaction.direction == EntryDirection.debit;
      closing[transaction.accountId]!.add(
        transaction.amount,
        negative: isDebit,
      );
      if (from != null && transaction.date.isBefore(from)) {
        opening[transaction.accountId]!.add(
          transaction.amount,
          negative: isDebit,
        );
      }
    }
    return Map.unmodifiable({
      for (final id in ledger.accounts.keys)
        id: AccountBalance._(
          accountId: id,
          openingBalance: opening[id]!.money,
          closingBalance: closing[id]!.money,
        ),
    });
  }

  /// Expenses qualify in both views, except card expenses in cash outlay.
  /// Cash-side card payments get their own bucket regardless of user category.
  /// Refunds reduce both views on their own date; reimbursements reduce only
  /// cash outlay on cash-like accounts. Links never move a credit to an earlier
  /// period or infer a category: categorize each refund/reimbursement leg.
  /// Income, adjustments, transfers, investments and unclassified rows never count as spend.
  LedgerReport report({
    required Iterable<Account> accounts,
    required Iterable<LedgerTransaction> transactions,
    LedgerView view = LedgerView.cashOutlay,
    LocalDate? from,
    LocalDate? to,
  }) {
    _validateRange(from, to);
    final ledger = _LedgerInput(accounts: accounts, transactions: transactions);
    final summary = _SummaryBuilder();
    final months = <YearMonth, _SummaryBuilder>{};
    final years = <int, _SummaryBuilder>{};
    for (final transaction in ledger.transactions) {
      if (from != null && transaction.date.isBefore(from)) continue;
      if (to != null && transaction.date.isAfter(to)) continue;
      final account = ledger.accounts[transaction.accountId]!;
      final contribution = _contribution(transaction, account, view);
      summary.add(transaction, contribution);
      months
          .putIfAbsent(transaction.date.yearMonth, _SummaryBuilder.new)
          .add(transaction, contribution);
      years
          .putIfAbsent(transaction.date.year, _SummaryBuilder.new)
          .add(transaction, contribution);
    }
    final orderedMonths = months.keys.toList()..sort();
    final orderedYears = years.keys.toList()..sort();
    return LedgerReport._(
      view: view,
      from: from,
      to: to,
      summary: summary.build(),
      byMonth: {
        for (final month in orderedMonths) month: months[month]!.build(),
      },
      byYear: {for (final year in orderedYears) year: years[year]!.build()},
    );
  }
}

void _validateRange(LocalDate? from, LocalDate? to) {
  if (from != null && to != null && from.isAfter(to)) {
    throw ArgumentError('Range start must not be after range end');
  }
}

final class _LedgerInput {
  _LedgerInput({
    required Iterable<Account> accounts,
    required Iterable<LedgerTransaction> transactions,
  }) : accounts = {},
       transactions = List.of(transactions) {
    for (final account in accounts) {
      if (this.accounts.containsKey(account.id)) {
        throw ArgumentError('Duplicate account ID');
      }
      this.accounts[account.id] = account;
    }
    final transactionIds = <String>{};
    for (final transaction in this.transactions) {
      final account = this.accounts[transaction.accountId];
      if (account == null) {
        throw ArgumentError('Transaction references an unknown account');
      }
      if (!transactionIds.add(transaction.id)) {
        throw ArgumentError('Duplicate transaction ID');
      }
      if (transaction.date.isBefore(account.openingDate)) {
        throw ArgumentError('Transaction predates its account opening date');
      }
      if (transaction.kind == TransactionKind.cardPayment) {
        final requiredDirection = account.type == AccountType.creditCard
            ? EntryDirection.credit
            : EntryDirection.debit;
        if (transaction.direction != requiredDirection) {
          throw ArgumentError('Invalid account/direction for card-payment leg');
        }
      }
    }
  }

  final Map<String, Account> accounts;
  final List<LedgerTransaction> transactions;
}

/// Null means the row does not qualify; bool is the contribution's sign.
bool? _contribution(
  LedgerTransaction transaction,
  Account account,
  LedgerView view,
) {
  // Loans are cash-like: interest charged to a loan is a real cost in both views, while principal repayments are transfers and never count.
  final cashLike = account.type != AccountType.creditCard;
  return switch (transaction.kind) {
    TransactionKind.expense =>
      view == LedgerView.purchases || cashLike ? false : null,
    TransactionKind.cardPayment =>
      view == LedgerView.cashOutlay &&
              cashLike &&
              transaction.direction == EntryDirection.debit
          ? false
          : null,
    TransactionKind.refund =>
      view == LedgerView.purchases || cashLike ? true : null,
    TransactionKind.reimbursement =>
      view == LedgerView.cashOutlay && cashLike ? true : null,
    TransactionKind.income ||
    TransactionKind.transfer ||
    TransactionKind.adjustment ||
    TransactionKind.investment ||
    TransactionKind.unclassified => null,
  };
}

final class _SummaryBuilder {
  final _total = _ExactSum();
  final _categories = <ReportCategory, _ExactSum>{};
  int _unclassifiedCount = 0;

  void add(LedgerTransaction transaction, bool? negative) {
    if (transaction.kind == TransactionKind.unclassified) _unclassifiedCount++;
    if (negative == null) return;
    final category = transaction.kind == TransactionKind.cardPayment
        ? ReportCategory.creditCardPayments
        : transaction.categoryId == null
        ? ReportCategory.uncategorized
        : ReportCategory(categoryId: transaction.categoryId!);
    _total.add(transaction.amount, negative: negative);
    _categories
        .putIfAbsent(category, _ExactSum.new)
        .add(transaction.amount, negative: negative);
  }

  LedgerSummary build() => LedgerSummary._(
    total: _total.money,
    byCategory: {
      for (final entry in _categories.entries) entry.key: entry.value.money,
    },
    unclassifiedCount: _unclassifiedCount,
  );
}

final class _ExactSum {
  static final _minimum = -(BigInt.one << 63);
  static final _maximum = (BigInt.one << 63) - BigInt.one;
  BigInt _paise = BigInt.zero;

  void add(Money amount, {bool negative = false}) {
    final value = BigInt.from(amount.paise);
    _paise += negative ? -value : value;
  }

  Money get money {
    if (_paise < _minimum || _paise > _maximum) {
      throw RangeError('Ledger total exceeds the signed SQLite 64-bit range');
    }
    return Money(_paise.toInt());
  }
}
