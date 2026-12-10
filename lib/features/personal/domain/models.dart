import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';

enum AccountType { bank, cash, wallet, creditCard, loan }

enum AccountTracking { statement, manual }

enum TransactionKind {
  expense,
  income,
  transfer,
  cardPayment,
  refund,
  reimbursement,
  adjustment,
  investment,
  unclassified,
}

enum EntryDirection { debit, credit }

/// An account's opening balance is effective at the start of [openingDate].
/// Credit-card and loan debt is represented by a negative balance.
final class Account {
  Account({
    required this.id,
    required this.name,
    required this.type,
    this.openingBalance = Money.zero,
    required this.openingDate,
    this.archived = false,
    this.numberLast4,
    this.tracking = AccountTracking.manual,
  }) {
    _requireNonblank(id, 'id');
    _requireNonblank(name, 'name');
    validateLast4(numberLast4);
  }

  static final _last4Pattern = RegExp(r'^[0-9]{4}$');

  /// Throws [ArgumentError] unless [value] is null or exactly four ASCII digits.
  static void validateLast4(String? value) {
    if (value != null &&
        (value.length != 4 || !_last4Pattern.hasMatch(value))) {
      throw ArgumentError('Last 4 digits must be exactly four digits.');
    }
  }

  final String id;
  final String name;
  final AccountType type;
  final Money openingBalance;
  final LocalDate openingDate;
  final bool archived;
  final String? numberLast4;
  final AccountTracking tracking;
}

/// Whether a category is used for spending or for money received.
enum CategoryType { expense, income }

final class Category {
  Category({
    required this.id,
    required this.name,
    this.archived = false,
    this.type = CategoryType.expense,
    this.parentId,
  }) {
    _requireNonblank(id, 'id');
    _requireNonblank(name, 'name');
    if (parentId != null) {
      _requireNonblank(parentId!, 'parentId');
      if (parentId == id) {
        throw ArgumentError.value(
          parentId,
          'parentId',
          'A category cannot be its own parent',
        );
      }
    }
  }

  final String id;
  final String name;
  final bool archived;
  final CategoryType type;
  final String? parentId;
}

/// One positive-amount ledger leg. Linked legs are separate transactions.
///
/// Link fields may be absent while imported evidence is awaiting review. Pair
/// completeness and referential integrity belong to the repository, not a leg.
/// Audit timestamps are normalized to UTC without consulting the system clock.
final class LedgerTransaction {
  LedgerTransaction({
    required this.id,
    required this.accountId,
    required this.date,
    required this.amount,
    required this.direction,
    required this.kind,
    this.categoryId,
    this.linkGroupId,
    this.originalTransactionId,
    this.importBatchId,
    this.narration = '',
    this.source = 'manual',
    this.merchant,
    this.note = '',
    this.reviewed = false,
    this.ruleId,
    this.incomeSourceId,
    required DateTime createdAt,
    required DateTime updatedAt,
  }) : createdAt = createdAt.toUtc(),
       updatedAt = updatedAt.toUtc() {
    _requireNonblank(id, 'id');
    _requireNonblank(accountId, 'accountId');
    _requireNonblank(source, 'source');
    for (final field in {
      'categoryId': categoryId,
      'linkGroupId': linkGroupId,
      'originalTransactionId': originalTransactionId,
      'importBatchId': importBatchId,
      'merchant': merchant,
      'ruleId': ruleId,
      'incomeSourceId': incomeSourceId,
    }.entries) {
      if (field.value != null) _requireNonblank(field.value!, field.key);
    }
    if (!amount.isPositive) {
      throw ArgumentError.value(amount.paise, 'amount', 'Must be positive');
    }
    final requiredDirection = switch (kind) {
      TransactionKind.expense => EntryDirection.debit,
      TransactionKind.income ||
      TransactionKind.refund ||
      TransactionKind.reimbursement => EntryDirection.credit,
      TransactionKind.transfer ||
      TransactionKind.cardPayment ||
      TransactionKind.adjustment ||
      TransactionKind.investment ||
      TransactionKind.unclassified => null,
    };
    if (requiredDirection != null && direction != requiredDirection) {
      throw ArgumentError(
        'Invalid direction for transaction kind ${kind.name}',
      );
    }
  }

  final String id;
  final String accountId;
  final LocalDate date;
  final Money amount;
  final EntryDirection direction;
  final TransactionKind kind;
  final String? categoryId;
  final String? linkGroupId;
  final String? originalTransactionId;
  final String? importBatchId;
  final String narration;
  final String source;
  final String? merchant;
  final String note;
  final bool reviewed;

  /// The rule that classified this imported entry, if any (provenance only).
  final String? ruleId;

  /// The income source an income entry belongs to, if any.
  final String? incomeSourceId;
  final DateTime createdAt;
  final DateTime updatedAt;
}

void _requireNonblank(String value, String name) {
  if (value.trim().isEmpty) {
    throw ArgumentError.value(value, name, 'Must not be blank');
  }
}
