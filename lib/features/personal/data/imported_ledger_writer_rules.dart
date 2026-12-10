part of 'imported_ledger_writer.dart';

/// Rule write path of [ImportedLedgerWriter], kept in its own part so the
/// writer file stays small.
extension ImportedLedgerWriterRules on ImportedLedgerWriter {
  /// Applies a rule's result to an unreviewed imported entry; refuses entries the user owns.
  Future<void> applyRuleClassification(
    String id, {
    required String ruleId,
    required TransactionKind kind,
    String? categoryId,
    String? merchant,
    String? incomeSourceId,
  }) => db.transaction(() async {
    if (!_ruleKinds.contains(kind)) {
      throw ArgumentError(
        'A rule may only set expense, income, investment or unclassified.',
      );
    }
    final old = await _validator.requireEntry(id);
    if (!await _isOpenToRules(old)) {
      throw StateError('Entry is not open to rules.');
    }
    if (kind != TransactionKind.expense &&
        await _validator.hasInboundReturns([id])) {
      throw StateError('An entry with linked returns must remain an expense.');
    }
    final now = clock.nowUtc();
    final updated = ledgerEntryFromRow(
      old,
      kind: kind,
      categoryId: Value(categoryId),
      merchant: Value(normalizeMerchant(merchant)),
      ruleId: Value(ruleId),
      incomeSourceId: Value(incomeSourceId),
      updatedAt: now,
    );
    await _validator.validate(updated);
    await _auditAndPatch(
      old,
      'rule',
      LedgerEntriesCompanion(
        kind: Value(updated.kind.name),
        categoryId: Value(updated.categoryId),
        merchant: Value(updated.merchant),
        ruleId: Value(updated.ruleId),
        incomeSourceId: Value(updated.incomeSourceId),
        updatedAt: Value(now.toIso8601String()),
      ),
    );
  });

  static const _ruleKinds = {
    TransactionKind.expense,
    TransactionKind.income,
    TransactionKind.investment,
    TransactionKind.unclassified,
  };

  /// Eligibility for rules (TASK-047 decision 3), checked on the stored row.
  Future<bool> _isOpenToRules(LedgerRow row) async {
    if (row.source != 'import' ||
        row.reviewed ||
        row.linkGroupId != null ||
        (row.kind != TransactionKind.unclassified.name && row.ruleId == null)) {
      return false;
    }
    final batchId = row.importBatchId;
    if (batchId == null) return false;
    // A rule never touches an entry linked to investments (TASK-086).
    if (await _validator.hasInvestmentLinks([row.id])) return false;
    final account = await _validator.requireAccount(row.accountId);
    if (account.archived) return false;
    final batch = await (db.select(
      db.importBatches,
    )..where((t) => t.id.equals(batchId))).getSingleOrNull();
    return batch != null && batch.status == 'committed';
  }
}
