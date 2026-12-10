import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../domain/models.dart';

/// Shared ledger invariants enforced for both manual and imported writes.
final class LedgerValidator {
  /// Creates a validator backed by [db].
  LedgerValidator(this.db);

  /// Database queried for accounts, categories, and linked return originals.
  final AppDatabase db;

  /// Validates account, date, investment, category, return, rule and income
  /// source rules for [value].
  Future<void> validate(LedgerTransaction value) async {
    final accRow = await requireAccount(value.accountId);
    if (accRow.archived) throw StateError('Account is archived.');
    final accType = AccountType.values.byName(accRow.type);
    if (value.date.isBefore(LocalDate.parse(accRow.openingDate))) {
      throw ArgumentError('Entry predates account opening.');
    }
    if (value.kind == TransactionKind.investment) {
      if (accType == AccountType.creditCard || accType == AccountType.loan) {
        throw ArgumentError(
          'Investments move money from a bank, cash or wallet account.',
        );
      }
      if (value.categoryId != null) {
        throw ArgumentError('Investment entries have no category.');
      }
    }
    if (value.categoryId != null) {
      final category = await (db.select(
        db.categories,
      )..where((t) => t.id.equals(value.categoryId!))).getSingleOrNull();
      if (category == null || category.archived) {
        throw StateError('Category is unavailable.');
      }
      final required = switch (value.kind) {
        TransactionKind.expense ||
        TransactionKind.refund ||
        TransactionKind.reimbursement => CategoryType.expense,
        TransactionKind.income => CategoryType.income,
        _ => null,
      };
      if (required != null && category.type != required.name) {
        throw ArgumentError(
          'Category type does not match the transaction kind.',
        );
      }
    }
    if (value.originalTransactionId != null) {
      if (value.originalTransactionId == value.id ||
          (value.kind != TransactionKind.refund &&
              value.kind != TransactionKind.reimbursement)) {
        throw ArgumentError('Only returns can link to an original expense.');
      }
      final original = await requireEntry(value.originalTransactionId!);
      if (original.kind != TransactionKind.expense.name ||
          original.direction != 'debit') {
        throw ArgumentError('The original entry must be an expense.');
      }
      if (value.date.isBefore(LocalDate.parse(original.date))) {
        throw ArgumentError('A return cannot predate its expense.');
      }
      final refunds =
          await (db.select(db.ledgerEntries)..where(
                (t) =>
                    t.originalTransactionId.equals(original.id) &
                    t.id.equals(value.id).not(),
              ))
              .get();
      checkRefundTotal([
        ...refunds,
        _rowForValidation(value),
      ], Money(original.amountPaise));
    }
    await _validateProvenance(value);
  }

  /// Mirrors the SQL checks on `rule_id` and `income_source_id`, plus the
  /// existence and archive rules that SQL cannot express.
  Future<void> _validateProvenance(LedgerTransaction value) async {
    if (value.ruleId != null) {
      if (value.source != 'import') {
        throw ArgumentError('Only imported entries can carry a rule.');
      }
      final rule = await (db.select(
        db.rules,
      )..where((t) => t.id.equals(value.ruleId!))).getSingleOrNull();
      if (rule == null) throw StateError('Rule not found.');
    }
    if (value.incomeSourceId != null) {
      if (value.kind != TransactionKind.income) {
        throw ArgumentError('Only income entries can have an income source.');
      }
      final source = await (db.select(
        db.incomeSources,
      )..where((t) => t.id.equals(value.incomeSourceId!))).getSingleOrNull();
      if (source == null) throw StateError('Income source not found.');
      // An entry that already uses an archived source may still be edited in
      // other fields; only a new or changed assignment must be unarchived.
      final existing = await (db.select(
        db.ledgerEntries,
      )..where((t) => t.id.equals(value.id))).getSingleOrNull();
      final unchanged =
          existing != null && existing.incomeSourceId == value.incomeSourceId;
      if (source.archived && !unchanged) {
        throw StateError('Income source is archived.');
      }
    }
  }

  /// Enforces whether [kind] must ([movement] = `true`) or must not
  /// ([movement] = `false`) be a movement kind (`transfer` or `cardPayment`).
  static void checkKindMovement(
    TransactionKind kind, {
    required bool movement,
  }) {
    final isMove =
        kind == TransactionKind.transfer || kind == TransactionKind.cardPayment;
    if (isMove == movement) return;
    throw ArgumentError(
      movement
          ? 'A movement must be a transfer or card payment.'
          : 'Use linkPair or a derived leg for movements.',
    );
  }

  /// Validates account types for a transfer or card payment movement.
  ///
  /// Callers must verify that the debit and credit accounts differ.
  static void checkMovementAccounts(
    AccountType from,
    AccountType to,
    TransactionKind kind,
  ) {
    checkKindMovement(kind, movement: true);
    if (kind == TransactionKind.cardPayment &&
        (!{
              AccountType.bank,
              AccountType.cash,
              AccountType.wallet,
            }.contains(from) ||
            to != AccountType.creditCard)) {
      throw ArgumentError(
        'A card payment must move cash-like funds to a credit card.',
      );
    }
    if (kind == TransactionKind.transfer &&
        (from == AccountType.creditCard || to == AccountType.creditCard)) {
      throw ArgumentError('Use card payment for credit-card movements.');
    }
  }

  /// Verifies that linked refunds do not exceed [originalAmount].
  static void checkRefundTotal(List<LedgerRow> rows, Money originalAmount) {
    final total = rows
        .where((r) => r.kind == 'refund')
        .map((r) => Money(r.amountPaise))
        .total;
    if (total > originalAmount) {
      throw ArgumentError('Linked refunds exceed the original expense.');
    }
  }

  /// Loads both movement accounts by ID, enforces [checkMovementAccounts],
  /// and returns `(fromAccount, toAccount)`.
  Future<(AccountRow, AccountRow)> requireMovementAccounts(
    String fromAccountId,
    String toAccountId,
    TransactionKind kind,
  ) async {
    final from = await requireAccount(fromAccountId);
    final to = await requireAccount(toAccountId);
    checkMovementAccounts(
      AccountType.values.byName(from.type),
      AccountType.values.byName(to.type),
      kind,
    );
    return (from, to);
  }

  /// Returns `true` if any row references one of [entryIds] as its original
  /// expense.
  Future<bool> hasInboundReturns(List<String> entryIds) async =>
      (await (db.select(db.ledgerEntries)
                ..where((t) => t.originalTransactionId.isIn(entryIds))
                ..limit(1))
              .get())
          .isNotEmpty;

  /// True when any investment transaction is linked to one of [entryIds] (TASK-086).
  Future<bool> hasInvestmentLinks(List<String> entryIds) async {
    if (entryIds.isEmpty) return false;
    return (await (db.select(db.investmentTxns)
              ..where((t) => t.ledgerEntryId.isIn(entryIds))
              ..limit(1))
            .get())
        .isNotEmpty;
  }

  /// Loads the account row for [id], throwing [StateError] when absent.
  Future<AccountRow> requireAccount(String id) async {
    final row = await (db.select(
      db.accounts,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw StateError('Account not found.');
    return row;
  }

  /// Loads the ledger row for [id], throwing [StateError] when absent.
  Future<LedgerRow> requireEntry(String id) async {
    final row = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw StateError('Transaction not found.');
    return row;
  }

  LedgerRow _rowForValidation(LedgerTransaction t) => LedgerRow(
    id: t.id,
    accountId: t.accountId,
    date: t.date.toIso(),
    amountPaise: t.amount.paise,
    direction: t.direction.name,
    kind: t.kind.name,
    narration: t.narration,
    source: t.source,
    merchant: t.merchant,
    note: t.note,
    reviewed: t.reviewed,
    ownerId: defaultProfileId,
    ruleId: t.ruleId,
    incomeSourceId: t.incomeSourceId,
    createdAt: t.createdAt.toIso8601String(),
    updatedAt: t.updatedAt.toIso8601String(),
  );
}

/// Normalizes optional merchant names by trimming and collapsing blank strings
/// to `null`.
String? normalizeMerchant(String? merchant) {
  final trimmed = merchant?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// Maps a persisted [LedgerRow] to a domain [LedgerTransaction], applying any
/// supplied field overrides.
LedgerTransaction ledgerEntryFromRow(
  LedgerRow r, {
  TransactionKind? kind,
  Value<String?> categoryId = const Value.absent(),
  Value<String?> linkGroupId = const Value.absent(),
  Value<String?> merchant = const Value.absent(),
  Value<String?> ruleId = const Value.absent(),
  Value<String?> incomeSourceId = const Value.absent(),
  String? note,
  bool? reviewed,
  DateTime? updatedAt,
}) => LedgerTransaction(
  id: r.id,
  accountId: r.accountId,
  date: LocalDate.parse(r.date),
  amount: Money(r.amountPaise),
  direction: EntryDirection.values.byName(r.direction),
  kind: kind ?? TransactionKind.values.byName(r.kind),
  categoryId: categoryId.present ? categoryId.value : r.categoryId,
  linkGroupId: linkGroupId.present ? linkGroupId.value : r.linkGroupId,
  originalTransactionId: r.originalTransactionId,
  importBatchId: r.importBatchId,
  narration: r.narration,
  source: r.source,
  merchant: merchant.present ? merchant.value : r.merchant,
  note: note ?? r.note,
  reviewed: reviewed ?? r.reviewed,
  ruleId: ruleId.present ? ruleId.value : r.ruleId,
  incomeSourceId: incomeSourceId.present
      ? incomeSourceId.value
      : r.incomeSourceId,
  createdAt: DateTime.parse(r.createdAt),
  updatedAt: updatedAt ?? DateTime.parse(r.updatedAt),
);

/// Converts a domain [LedgerTransaction] into a Drift insert/update companion.
LedgerEntriesCompanion ledgerEntryCompanion(LedgerTransaction t) =>
    LedgerEntriesCompanion.insert(
      id: t.id,
      accountId: t.accountId,
      date: t.date.toIso(),
      amountPaise: t.amount.paise,
      direction: t.direction.name,
      kind: t.kind.name,
      categoryId: Value(t.categoryId),
      linkGroupId: Value(t.linkGroupId),
      originalTransactionId: Value(t.originalTransactionId),
      importBatchId: Value(t.importBatchId),
      narration: Value(t.narration),
      source: Value(t.source),
      merchant: Value(t.merchant),
      note: Value(t.note),
      reviewed: Value(t.reviewed),
      ruleId: Value(t.ruleId),
      incomeSourceId: Value(t.incomeSourceId),
      createdAt: t.createdAt.toIso8601String(),
      updatedAt: t.updatedAt.toIso8601String(),
    );
