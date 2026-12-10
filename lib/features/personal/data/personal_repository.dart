import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../domain/models.dart';
import 'change_log_writer.dart';
import 'ledger_validator.dart';

part 'personal_repository_schedule.dart';

/// One local ledger boundary. Multi-record changes and audit history are atomic.
/// Imported evidence is deliberately not editable through these manual methods.
final class PersonalRepository {
  PersonalRepository({
    required this.database,
    required this.clock,
    required this.ids,
  }) : _validator = LedgerValidator(database);

  final AppDatabase database;
  final Clock clock;
  final IdGenerator ids;
  final LedgerValidator _validator;

  Future<List<Account>> accounts({bool includeArchived = true}) async {
    final query = database.select(database.accounts)
      ..orderBy([
        (t) => OrderingTerm.asc(t.name),
        (t) => OrderingTerm.asc(t.id),
      ]);
    if (!includeArchived) query.where((t) => t.archived.equals(false));
    return (await query.get()).map(_account).toList();
  }

  Future<Account> account(String id) async =>
      _account(await _validator.requireAccount(id));

  Future<Account> createAccount({
    required String name,
    required AccountType type,
    required LocalDate openingDate,
    Money openingBalance = Money.zero,
    String? numberLast4,
    AccountTracking tracking = AccountTracking.manual,
  }) async {
    final value = Account(
      id: ids.newId(),
      name: name.trim(),
      type: type,
      openingDate: openingDate,
      openingBalance: openingBalance,
      numberLast4: numberLast4,
      tracking: tracking,
    );
    await database
        .into(database.accounts)
        .insert(
          AccountsCompanion.insert(
            id: value.id,
            name: value.name,
            type: value.type.name,
            openingDate: value.openingDate.toIso(),
            openingPaise: Value(value.openingBalance.paise),
            numberLast4: Value(value.numberLast4),
            tracking: Value(value.tracking.name),
          ),
        );
    return value;
  }

  /// Account type is immutable: changing bank/card semantics would rewrite the
  /// meaning of historical reports. Create another account instead.
  Future<void> editAccount({
    required String id,
    required String name,
    required LocalDate openingDate,
    required Money openingBalance,
    required bool archived,
    ({String? numberLast4, AccountTracking tracking})? importDetails,
  }) => database.transaction(() async {
    final old = await _validator.requireAccount(id);
    if (name.trim().isEmpty) throw ArgumentError('Account name is required.');
    if (importDetails != null) {
      Account.validateLast4(importDetails.numberLast4);
      final oldTracking = AccountTracking.values.byName(old.tracking);
      if (oldTracking == AccountTracking.statement &&
          importDetails.tracking == AccountTracking.manual) {
        final blockingBatch =
            await (database.select(database.importBatches)
                  ..where(
                    (t) =>
                        t.accountId.equals(id) &
                        t.status.isIn(const ['staged', 'committed']),
                  )
                  ..limit(1))
                .get();
        if (blockingBatch.isNotEmpty) {
          throw StateError(
            'This account has imported statements; it stays statement-tracked.',
          );
        }
      }
    }
    final earlier =
        await (database.select(database.ledgerEntries)
              ..where(
                (t) =>
                    t.accountId.equals(id) &
                    t.date.isSmallerThanValue(openingDate.toIso()),
              )
              ..limit(1))
            .get();
    if (earlier.isNotEmpty) {
      throw StateError('Opening date cannot exclude existing entries.');
    }
    await _audit('account', id, 'edit', old.toJson());
    await (database.update(
      database.accounts,
    )..where((t) => t.id.equals(id))).write(
      AccountsCompanion(
        name: Value(name.trim()),
        openingDate: Value(openingDate.toIso()),
        openingPaise: Value(openingBalance.paise),
        archived: Value(archived),
        numberLast4: importDetails == null
            ? const Value.absent()
            : Value(importDetails.numberLast4),
        tracking: importDetails == null
            ? const Value.absent()
            : Value(importDetails.tracking.name),
      ),
    );
  });

  Future<LedgerTransaction> entry(String id) async =>
      ledgerEntryFromRow(await _validator.requireEntry(id));

  Future<List<LedgerTransaction>> transactions({
    LocalDate? from,
    LocalDate? to,
    String? accountId,
    String? categoryId,
    TransactionKind? kind,
    String? search,
    int limit = 100,
    int offset = 0,
  }) async {
    RangeError.checkValueInInterval(limit, 1, 500, 'limit');
    if (offset < 0) throw RangeError.value(offset, 'offset');
    if (from != null && to != null && from.isAfter(to)) {
      throw ArgumentError('Start date must not follow end date.');
    }
    final query = database.select(database.ledgerEntries);
    if (from != null) {
      query.where((t) => t.date.isBiggerOrEqualValue(from.toIso()));
    }
    if (to != null) {
      query.where((t) => t.date.isSmallerOrEqualValue(to.toIso()));
    }
    if (accountId != null) query.where((t) => t.accountId.equals(accountId));
    if (categoryId != null) query.where((t) => t.categoryId.equals(categoryId));
    if (kind != null) query.where((t) => t.kind.equals(kind.name));
    if (search != null && search.trim().isNotEmpty) {
      // contains() binds the search, so SQL syntax in narration is harmless.
      query.where((t) => t.narration.contains(search.trim()));
    }
    query
      ..orderBy([
        (t) => OrderingTerm.desc(t.date),
        (t) => OrderingTerm.desc(t.id),
      ])
      ..limit(limit, offset: offset);
    return (await query.get()).map(ledgerEntryFromRow).toList();
  }

  Future<LedgerTransaction> addManual({
    required String accountId,
    required LocalDate date,
    required Money amount,
    required EntryDirection direction,
    required TransactionKind kind,
    String? categoryId,
    String? originalTransactionId,
    String narration = '',
    String? merchant,
    String note = '',
    String? incomeSourceId,
  }) => database.transaction(() async {
    _requireSingleKind(kind);
    final now = clock.nowUtc();
    final value = LedgerTransaction(
      id: ids.newId(),
      accountId: accountId,
      date: date,
      amount: amount,
      direction: direction,
      kind: kind,
      categoryId: categoryId,
      originalTransactionId: originalTransactionId,
      narration: narration,
      merchant: normalizeMerchant(merchant),
      note: note,
      reviewed: true,
      incomeSourceId: incomeSourceId,
      createdAt: now,
      updatedAt: now,
    );
    await _validator.validate(value);
    await _insert(value);
    return value;
  });

  Future<void> editManual({
    required String id,
    required String accountId,
    required LocalDate date,
    required Money amount,
    required EntryDirection direction,
    required TransactionKind kind,
    String? categoryId,
    String? originalTransactionId,
    String narration = '',
    required String? merchant,
    required String note,
    String? incomeSourceId,
  }) => database.transaction(() async {
    _requireSingleKind(kind);
    final old = await _validator.requireEntry(id);
    _requireManualSingle(old);
    await _requireUnmatchedIfMoved(old, accountId, direction);
    await _requireUnlinkedIfLinkFactsChange(
      old,
      accountId: accountId,
      date: date,
      amount: amount,
      direction: direction,
      kind: kind,
    );
    final value = LedgerTransaction(
      id: id,
      accountId: accountId,
      date: date,
      amount: amount,
      direction: direction,
      kind: kind,
      categoryId: categoryId,
      originalTransactionId: originalTransactionId,
      narration: narration,
      merchant: normalizeMerchant(merchant),
      note: note,
      reviewed: true,
      incomeSourceId: incomeSourceId,
      createdAt: DateTime.parse(old.createdAt),
      updatedAt: clock.nowUtc(),
    );
    await _validator.validate(value);
    // A linked refund/reimbursement cannot be made inconsistent by editing its
    // original entry. Check inbound references before writing the replacement.
    final children = await (database.select(
      database.ledgerEntries,
    )..where((t) => t.originalTransactionId.equals(id))).get();
    if (children.isNotEmpty) {
      if (kind != TransactionKind.expense) {
        throw StateError(
          'An entry with linked returns must remain an expense.',
        );
      }
      for (final child in children) {
        if (date.isAfter(LocalDate.parse(child.date))) {
          throw StateError('An expense cannot follow its linked return.');
        }
      }
      LedgerValidator.checkRefundTotal(children, amount);
    }
    await _audit('transaction', id, 'edit', old.toJson());
    await (database.update(
      database.ledgerEntries,
    )..where((t) => t.id.equals(id))).write(ledgerEntryCompanion(value));
  });

  /// Deletes a single manual entry. Original expenses with linked returns are
  /// protected by foreign keys; deleting either movement leg deletes its pair.
  Future<void> deleteManual(String id) => database.transaction(() async {
    final old = await _validator.requireEntry(id);
    if (old.source != 'manual' || old.importBatchId != null) {
      throw StateError('Use import undo for imported entries.');
    }
    final rows = old.linkGroupId == null
        ? [old]
        : await (database.select(
            database.ledgerEntries,
          )..where((t) => t.linkGroupId.equals(old.linkGroupId!))).get();
    // An EMI outcome points at a transfer leg, so every leg is checked. Refuse
    // here, before any write, rather than surface a raw foreign-key error.
    final outcomes =
        await (database.select(database.expectedEntries)
              ..where((t) => t.ledgerEntryId.isIn(rows.map((r) => r.id)))
              ..limit(1))
            .get();
    if (outcomes.isNotEmpty) {
      throw StateError(
        'This entry is matched to a recurring schedule. Unmatch it first.',
      );
    }
    if (await _validator.hasInvestmentLinks([for (final r in rows) r.id])) {
      throw StateError(
        'This entry is linked to an investment transaction. Unlink it first.',
      );
    }
    for (final row in rows) {
      await _audit('transaction', row.id, 'delete', row.toJson());
      await (database.delete(
        database.ledgerEntries,
      )..where((t) => t.id.equals(row.id))).go();
    }
    if (old.linkGroupId != null) {
      await (database.delete(
        database.movementLinks,
      )..where((t) => t.id.equals(old.linkGroupId!))).go();
    }
  });

  /// A fault-injection hook is passed per call, never persisted. Production
  /// callers omit it; tests throw after leg one to prove rollback.
  Future<List<LedgerTransaction>> move({
    required String fromAccountId,
    required String toAccountId,
    required LocalDate date,
    required Money amount,
    TransactionKind kind = TransactionKind.transfer,
    String narration = '',
    Future<void> Function()? afterFirstLeg,
  }) => database.transaction(() async {
    if (kind != TransactionKind.transfer &&
        kind != TransactionKind.cardPayment) {
      throw ArgumentError('A movement must be a transfer or card payment.');
    }
    if (fromAccountId == toAccountId) {
      throw ArgumentError('Choose different accounts.');
    }
    final from = await account(fromAccountId);
    final to = await account(toAccountId);
    LedgerValidator.checkMovementAccounts(from.type, to.type, kind);
    final link = ids.newId();
    final now = clock.nowUtc();
    final legs = [
      LedgerTransaction(
        id: ids.newId(),
        accountId: fromAccountId,
        date: date,
        amount: amount,
        direction: EntryDirection.debit,
        kind: kind,
        linkGroupId: link,
        narration: narration,
        merchant: null,
        note: '',
        reviewed: true,
        createdAt: now,
        updatedAt: now,
      ),
      LedgerTransaction(
        id: ids.newId(),
        accountId: toAccountId,
        date: date,
        amount: amount,
        direction: EntryDirection.credit,
        kind: kind,
        linkGroupId: link,
        narration: narration,
        merchant: null,
        note: '',
        reviewed: true,
        createdAt: now,
        updatedAt: now,
      ),
    ];
    for (final value in legs) {
      await _validator.validate(value);
    }
    await database
        .into(database.movementLinks)
        .insert(MovementLinksCompanion.insert(id: link, kind: kind.name));
    await _insert(legs.first);
    await afterFirstLeg?.call();
    await _insert(legs.last);
    return legs;
  });

  Future<void> _insert(LedgerTransaction value) async =>
      database.into(database.ledgerEntries).insert(ledgerEntryCompanion(value));

  Future<void> _audit(
    String type,
    String id,
    String action,
    Map<String, dynamic> previous,
  ) => writeChangeLog(
    database,
    clock: clock,
    ids: ids,
    entityType: type,
    entityId: id,
    action: action,
    previous: previous,
  );

  static void _requireSingleKind(TransactionKind kind) {
    if (kind == TransactionKind.transfer ||
        kind == TransactionKind.cardPayment) {
      throw ArgumentError('Use move() to create both legs atomically.');
    }
  }

  static void _requireManualSingle(LedgerRow row) {
    if (row.source != 'manual' ||
        row.importBatchId != null ||
        row.linkGroupId != null) {
      throw StateError(
        'This entry requires its import or linked-movement workflow.',
      );
    }
  }
}

Account _account(AccountRow r) => Account(
  id: r.id,
  name: r.name,
  type: AccountType.values.byName(r.type),
  openingBalance: Money(r.openingPaise),
  openingDate: LocalDate.parse(r.openingDate),
  archived: r.archived,
  numberLast4: r.numberLast4,
  tracking: AccountTracking.values.byName(r.tracking),
);
