import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../domain/models.dart';
import 'change_log_writer.dart';
import 'ledger_validator.dart';

part 'imported_ledger_writer_links.dart';
part 'imported_ledger_writer_rules.dart';

/// Validated write path for imported entries, classifications, pairs & legs.
final class ImportedLedgerWriter {
  /// Creates a writer backed by [db] with deterministic [clock] and [ids].
  ImportedLedgerWriter(this.db, {required this.clock, required this.ids})
    : _validator = LedgerValidator(db);

  /// Database containing accounts, categories, batches, and ledger rows.
  final AppDatabase db;

  /// Clock used for entry and change-log timestamps.
  final Clock clock;

  /// Generator for entry, movement-link, and change-log IDs.
  final IdGenerator ids;

  final LedgerValidator _validator;

  /// Inserts one imported ledger entry for a staged [batchId].
  Future<LedgerTransaction> insertImported({
    required String batchId,
    required String accountId,
    required LocalDate date,
    required Money amount,
    required EntryDirection direction,
    required String narration,
    TransactionKind kind = TransactionKind.unclassified,
    String? categoryId,
    String? merchant,
    String note = '',
    bool reviewed = false,
    String? ruleId,
    String? incomeSourceId,
  }) => db.transaction(() async {
    LedgerValidator.checkKindMovement(kind, movement: false);
    if (!amount.isPositive) throw ArgumentError('Amount must be positive.');
    await _batchRow(batchId, staged: true, accountId: accountId);
    final now = clock.nowUtc();
    final value = LedgerTransaction(
      id: ids.newId(),
      accountId: accountId,
      date: date,
      amount: amount,
      direction: direction,
      kind: kind,
      categoryId: categoryId,
      importBatchId: batchId,
      narration: narration,
      source: 'import',
      merchant: normalizeMerchant(merchant),
      note: note,
      reviewed: reviewed,
      ruleId: ruleId,
      incomeSourceId: incomeSourceId,
      createdAt: now,
      updatedAt: now,
    );
    await _validator.validate(value);
    await db.into(db.ledgerEntries).insert(ledgerEntryCompanion(value));
    return value;
  });

  /// Adds a linked derived counter-leg on manual [counterAccountId].
  Future<List<LedgerTransaction>> addDerivedCounterLeg({
    required String importedEntryId,
    required String counterAccountId,
    required TransactionKind kind,
  }) => db.transaction(() async {
    LedgerValidator.checkKindMovement(kind, movement: true);
    final old = await _requireLinkableImport(importedEntryId, staged: true);
    if (counterAccountId == old.accountId) {
      throw ArgumentError('Choose different accounts.');
    }
    final entryIsDebit = old.direction == EntryDirection.debit.name;
    final (from, to) = await _validator.requireMovementAccounts(
      entryIsDebit ? old.accountId : counterAccountId,
      entryIsDebit ? counterAccountId : old.accountId,
      kind,
    );
    if (from.archived || to.archived) throw StateError('Account is archived.');
    final counter = entryIsDebit ? to : from;
    if (counter.tracking != 'manual') {
      throw StateError('Derived legs are only for manually tracked accounts.');
    }

    final linkId = ids.newId();
    final now = clock.nowUtc();
    final derivedLeg = LedgerTransaction(
      id: ids.newId(),
      accountId: counterAccountId,
      date: LocalDate.parse(old.date),
      amount: Money(old.amountPaise),
      direction: entryIsDebit ? EntryDirection.credit : EntryDirection.debit,
      kind: kind,
      linkGroupId: linkId,
      importBatchId: old.importBatchId,
      narration: old.narration,
      source: 'derived',
      reviewed: old.reviewed,
      createdAt: now,
      updatedAt: now,
    );
    await _validator.validate(derivedLeg);

    final updatedImported = ledgerEntryFromRow(
      old,
      kind: kind,
      categoryId: const Value(null),
      linkGroupId: Value(linkId),
      updatedAt: now,
    );
    await _insertLink(linkId, kind);
    await _setLink(old, kind, linkId, now);
    await db.into(db.ledgerEntries).insert(ledgerEntryCompanion(derivedLeg));
    return entryIsDebit
        ? [updatedImported, derivedLeg]
        : [derivedLeg, updatedImported];
  });

  /// Updates classification fields on an unlinked imported entry.
  ///
  /// The user's classification is final: when the result (kind, category,
  /// merchant, income source) differs from the stored row, the rule
  /// provenance is cleared; a plain confirmation or note edit keeps it.
  Future<void> classifyImported(
    String id, {
    required TransactionKind kind,
    String? categoryId,
    String? merchant,
    String? incomeSourceId,
    required String note,
    bool reviewed = true,
  }) => db.transaction(() async {
    LedgerValidator.checkKindMovement(kind, movement: false);
    final old = await _validator.requireEntry(id);
    if (old.source == 'derived') {
      throw StateError('Derived entries cannot be classified directly.');
    }
    if (old.source != 'import') {
      throw StateError('Only imported entries can be classified here.');
    }
    if (old.linkGroupId != null) throw StateError('Unlink the pair first.');
    if (await _validator.hasInboundReturns([id]) &&
        kind != TransactionKind.expense) {
      throw StateError('An entry with linked returns must remain an expense.');
    }
    // A linked entry keeps its kind (TASK-086); same-kind edits stay allowed.
    if (old.kind != kind.name && await _validator.hasInvestmentLinks([id])) {
      throw StateError(
        'This entry is linked to an investment transaction. Unlink it first.',
      );
    }
    final now = clock.nowUtc();
    final normalizedMerchant = normalizeMerchant(merchant);
    final sameResult =
        old.kind == kind.name &&
        old.categoryId == categoryId &&
        old.merchant == normalizedMerchant &&
        old.incomeSourceId == incomeSourceId;
    final updated = ledgerEntryFromRow(
      old,
      kind: kind,
      categoryId: Value(categoryId),
      merchant: Value(normalizedMerchant),
      ruleId: Value(sameResult ? old.ruleId : null),
      incomeSourceId: Value(incomeSourceId),
      note: note,
      reviewed: reviewed,
      updatedAt: now,
    );
    await _validator.validate(updated);
    await _auditAndPatch(
      old,
      'classify',
      LedgerEntriesCompanion(
        kind: Value(updated.kind.name),
        categoryId: Value(updated.categoryId),
        merchant: Value(updated.merchant),
        ruleId: Value(updated.ruleId),
        incomeSourceId: Value(updated.incomeSourceId),
        note: Value(updated.note),
        reviewed: Value(updated.reviewed),
        updatedAt: Value(now.toIso8601String()),
      ),
    );
  });

  /// Unlinks an imported pair by [linkGroupId], returning legs to `unclassified`.
  Future<void> unlinkPair(String linkGroupId) => db.transaction(() async {
    final q = db.select(db.movementLinks)
      ..where((t) => t.id.equals(linkGroupId));
    if (await q.getSingleOrNull() == null) {
      throw StateError('Movement link not found.');
    }
    final legs =
        await (db.select(db.ledgerEntries)
              ..where((t) => t.linkGroupId.equals(linkGroupId))
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    if (legs.any((r) => r.source == 'derived')) {
      throw StateError('Derived legs are removed with their batch.');
    }
    if (legs.length != 2 || legs.any((r) => r.source != 'import')) {
      throw StateError('Only imported pairs can be unlinked here.');
    }
    final now = clock.nowUtc();
    for (final leg in legs) {
      await _setLink(leg, TransactionKind.unclassified, null, now);
    }
    await (db.delete(
      db.movementLinks,
    )..where((t) => t.id.equals(linkGroupId))).go();
  });

  /// Deletes [batchId]'s imported/derived entries after unlinking external pairs.
  Future<int> deleteImportedByBatch(String batchId) => db.transaction(() async {
    await _batchRow(batchId);
    await _rejectIfSql(
      'SELECT 1 FROM import_rows r JOIN ledger_entries e '
          'ON e.id = r.matched_entry_id '
          'WHERE r.batch_id != ? AND e.import_batch_id = ? LIMIT 1',
      batchId,
      'A later import depends on this batch. Undo that import first.',
    );
    await _rejectIfSql(
      'SELECT 1 FROM ledger_entries c JOIN ledger_entries p '
          'ON p.id = c.original_transaction_id WHERE p.import_batch_id = ? '
          'AND (c.import_batch_id IS NULL OR c.import_batch_id != ?) LIMIT 1',
      batchId,
      'A refund or reimbursement refers to this batch.',
    );
    await _rejectIfSql(
      'SELECT 1 FROM investment_txns t JOIN ledger_entries e '
          'ON e.id = t.ledger_entry_id WHERE e.import_batch_id = ? LIMIT 1',
      batchId,
      'An investment transaction is linked to an entry of this import. '
          'Unlink it first.',
    );

    final linkIds = await db
        .customSelect(
          'SELECT DISTINCT link_group_id AS id FROM ledger_entries '
          'WHERE import_batch_id = ? AND link_group_id IS NOT NULL',
          variables: [Variable(batchId)],
        )
        .map((r) => r.read<String>('id'))
        .get();

    const partnerSql =
        'SELECT * FROM ledger_entries WHERE link_group_id IN ('
        'SELECT link_group_id FROM ledger_entries '
        'WHERE import_batch_id = ? AND link_group_id IS NOT NULL'
        ') AND (import_batch_id IS NULL OR import_batch_id != ?) ORDER BY id';
    final vars = [Variable(batchId), Variable(batchId)];
    final partners = await db
        .customSelect(
          partnerSql,
          variables: vars,
          readsFrom: {db.ledgerEntries},
        )
        .map((r) => db.ledgerEntries.map(r.data))
        .get();

    final now = clock.nowUtc();
    for (final partner in partners) {
      await _setLink(partner, TransactionKind.unclassified, null, now);
    }
    await (db.update(db.importRows)..where((t) => t.batchId.equals(batchId)))
        .write(const ImportRowsCompanion(ledgerEntryId: Value(null)));

    Future<int> del(Expression<bool> Function($LedgerEntriesTable) extra) =>
        (db.delete(
          db.ledgerEntries,
        )..where((t) => t.importBatchId.equals(batchId) & extra(t))).go();
    final deleted =
        await del((t) => t.originalTransactionId.isNotNull()) +
        await del((_) => const Constant(true));

    for (var i = 0; i < linkIds.length; i += 500) {
      final chunk = linkIds.sublist(i, (i + 500).clamp(0, linkIds.length));
      await (db.delete(db.movementLinks)..where((t) => t.id.isIn(chunk))).go();
    }
    return deleted;
  });

  Future<void> _rejectIfSql(String sql, String batchId, String error) async {
    final vars = List.filled('?'.allMatches(sql).length, Variable(batchId));
    if ((await db.customSelect(sql, variables: vars).get()).isNotEmpty) {
      throw StateError(error);
    }
  }

  Future<LedgerRow> _requireLinkableImport(
    String id, {
    bool staged = false,
  }) async {
    final entry = await _validator.requireEntry(id);
    if (entry.source != 'import' || entry.importBatchId == null) {
      throw StateError('Only imported entries can be linked here.');
    }
    if (entry.linkGroupId != null) throw StateError('Entry is already linked.');
    if (entry.kind != TransactionKind.unclassified.name) {
      throw StateError('Only unclassified entries can be linked.');
    }
    final batch = await _batchRow(entry.importBatchId!, staged: staged);
    if (!staged && batch.status == 'undone') {
      throw StateError('Entries from an undone batch cannot be paired.');
    }
    return entry;
  }

  Future<void> _insertLink(String linkId, TransactionKind kind) => db
      .into(db.movementLinks)
      .insert(MovementLinksCompanion.insert(id: linkId, kind: kind.name));

  Future<void> _setLink(
    LedgerRow row,
    TransactionKind kind,
    String? linkId,
    DateTime now,
  ) => _auditAndPatch(
    row,
    linkId == null ? 'unlink' : 'link',
    LedgerEntriesCompanion(
      kind: Value(kind.name),
      linkGroupId: Value(linkId),
      categoryId: linkId != null ? const Value(null) : const Value.absent(),
      updatedAt: Value(now.toIso8601String()),
    ),
  );

  Future<void> _auditAndPatch(
    LedgerRow row,
    String action,
    LedgerEntriesCompanion patch,
  ) async {
    await writeChangeLog(
      db,
      clock: clock,
      ids: ids,
      entityType: 'transaction',
      entityId: row.id,
      action: action,
      previous: row.toJson(),
    );
    final upd = db.update(db.ledgerEntries)..where((t) => t.id.equals(row.id));
    await upd.write(patch);
  }

  Future<ImportBatche> _batchRow(
    String id, {
    bool staged = false,
    String? accountId,
  }) async {
    final q = db.select(db.importBatches)..where((t) => t.id.equals(id));
    final row = await q.getSingleOrNull();
    if (row == null) throw StateError('Import batch not found.');
    if (staged && row.status != 'staged') {
      throw StateError('Import batch is not staged.');
    }
    if (accountId != null && row.accountId != accountId) {
      throw StateError('Import batch does not belong to this account.');
    }
    return row;
  }
}
