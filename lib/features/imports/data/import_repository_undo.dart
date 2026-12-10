part of 'import_repository.dart';

Future<void> _undoBatch(
  AppDatabase db, {
  required Clock clock,
  required IdGenerator ids,
  required ImportedLedgerWriter writer,
  required LedgerValidator validator,
  required String batchId,
  required bool confirmLoss,
}) async {
  final batch = await _requireBatch(db, batchId, expectedStatus: 'committed');

  // Refuse before loss-confirmation if any external record depends on an entry
  // created by this batch (another batch's matched_entry_id or a refund).
  final matchedRef = await db
      .customSelect(
        'SELECT 1 FROM import_rows r '
        'JOIN ledger_entries e ON e.id = r.matched_entry_id '
        'WHERE e.import_batch_id = ? AND r.batch_id != ? '
        'LIMIT 1',
        variables: [Variable(batchId), Variable(batchId)],
      )
      .get();
  if (matchedRef.isNotEmpty) {
    throw StateError(
      'Cannot undo import batch while another import batch references its entries.',
    );
  }
  final refundRef = await db
      .customSelect(
        'SELECT 1 FROM ledger_entries r '
        'JOIN ledger_entries orig ON orig.id = r.original_transaction_id '
        'WHERE orig.import_batch_id = ? '
        'AND (r.import_batch_id IS NULL OR r.import_batch_id != ?) '
        'LIMIT 1',
        variables: [Variable(batchId), Variable(batchId)],
      )
      .get();
  if (refundRef.isNotEmpty) {
    throw StateError(
      'Cannot undo import batch while a refund references its entries.',
    );
  }
  // An investment link depends on its entry (TASK-086, D-035): no clearing.
  final investmentRef = await db
      .customSelect(
        'SELECT 1 FROM investment_txns t '
        'JOIN ledger_entries e ON e.id = t.ledger_entry_id '
        'WHERE e.import_batch_id = ? '
        'LIMIT 1',
        variables: [Variable(batchId)],
      )
      .get();
  if (investmentRef.isNotEmpty) {
    throw StateError(
      'An investment transaction is linked to an entry of this import. '
      'Unlink it first.',
    );
  }

  final attRow = await db
      .customSelect(
        'SELECT COUNT(DISTINCT al.ledger_entry_id) AS n '
        'FROM attachment_links al '
        'JOIN ledger_entries e ON e.id = al.ledger_entry_id '
        'WHERE e.import_batch_id = ?',
        variables: [Variable(batchId)],
      )
      .getSingle();
  final attachments = attRow.read<int>('n');

  // Tags are user work (D-040); the cascade removes the links on delete.
  final tagRow = await db
      .customSelect(
        'SELECT COUNT(DISTINCT et.entry_id) AS n FROM entry_tags et '
        'JOIN ledger_entries e ON e.id = et.entry_id '
        'WHERE e.import_batch_id = ?',
        variables: [Variable(batchId)],
      )
      .getSingle();
  final tagged = tagRow.read<int>('n');

  final classRow = await db
      .customSelect(
        'SELECT COUNT(*) AS n FROM ledger_entries '
        // Rule-classified, unreviewed entries are re-derived on re-import.
        'WHERE import_batch_id = ? AND (reviewed = 1 OR '
        "(kind != 'unclassified' AND rule_id IS NULL))",
        variables: [Variable(batchId)],
      )
      .getSingle();
  final classified = classRow.read<int>('n');

  const batchOutcomes =
      'FROM expected_entries WHERE ledger_entry_id IN '
      '(SELECT id FROM ledger_entries WHERE import_batch_id = ?)';
  final matchRow = await db
      .customSelect(
        'SELECT COUNT(*) AS n $batchOutcomes',
        variables: [Variable(batchId)],
      )
      .getSingle();
  final scheduleMatches = matchRow.read<int>('n');

  if ((attachments > 0 ||
          classified > 0 ||
          scheduleMatches > 0 ||
          tagged > 0) &&
      !confirmLoss) {
    throw UndoNeedsConfirmation(
      attachments: attachments,
      classified: classified,
      scheduleMatches: scheduleMatches,
      tagged: tagged,
    );
  }

  // A matched outcome must point at an existing entry (no FK delete action),
  // so the batch's matches go first; their months become pending again.
  await db.customUpdate(
    'DELETE $batchOutcomes',
    variables: [Variable(batchId)],
    updates: {db.expectedEntries},
    updateKind: UpdateKind.delete,
  );
  await writer.deleteImportedByBatch(batchId);
  await (db.update(db.importRows)..where((t) => t.batchId.equals(batchId)))
      .write(const ImportRowsCompanion(matchedEntryId: Value(null)));

  final decodedEvidence = _decodeBatchEvidence(batch.evidenceJson);
  final summary = decodedEvidence.summary;
  if (summary != null &&
      summary.openingChange &&
      summary.previousOpening != null) {
    final prev = await _walkBackOpening(
      db,
      batch: batch,
      start: summary.previousOpening!,
    );
    final kind = summary.openingChangeKind ?? OpeningChangeKind.first;
    AccountRow? accountToRestore;
    switch (kind) {
      case OpeningChangeKind.first:
        final remaining =
            await (db.select(db.ledgerEntries)
                  ..where((t) => t.accountId.equals(batch.accountId))
                  ..limit(1))
                .get();
        if (remaining.isEmpty) {
          accountToRestore = await validator.requireAccount(batch.accountId);
        }
      case OpeningChangeKind.backfill:
        final applied = summary.appliedOpening;
        if (applied != null) {
          final account = await validator.requireAccount(batch.accountId);
          if (account.openingDate == applied.date.toIso() &&
              account.openingPaise == applied.paise) {
            final earlier =
                await (db.select(db.ledgerEntries)
                      ..where(
                        (t) =>
                            t.accountId.equals(batch.accountId) &
                            t.date.isSmallerThanValue(prev.date.toIso()),
                      )
                      ..limit(1))
                    .get();
            if (earlier.isEmpty) {
              accountToRestore = account;
            }
          }
        }
    }
    if (accountToRestore != null) {
      await writeChangeLog(
        db,
        clock: clock,
        ids: ids,
        entityType: 'account',
        entityId: accountToRestore.id,
        action: 'opening_reverted_from_undo',
        previous: accountToRestore.toJson(),
      );
      await (db.update(
        db.accounts,
      )..where((t) => t.id.equals(accountToRestore!.id))).write(
        AccountsCompanion(
          openingDate: Value(prev.date.toIso()),
          openingPaise: Value(prev.paise),
        ),
      );
    }
  }

  await writeChangeLog(
    db,
    clock: clock,
    ids: ids,
    entityType: 'import_batch',
    entityId: batchId,
    action: 'undo',
    previous: batch.toJson(),
  );
  await (db.update(db.importBatches)..where((t) => t.id.equals(batchId))).write(
    ImportBatchesCompanion(
      status: const Value('undone'),
      undoneAt: Value(clock.nowUtc().toIso8601String()),
    ),
  );
}

/// An earlier opening-changing batch of the same account, committed or
/// undone, as `_walkBackOpening` sees it.
typedef _OpeningBatch = ({
  String id,
  DateTime committedAt,
  _OpeningPoint applied,
  _OpeningPoint previous,
  OpeningChangeKind kind,
  bool committed,
});

/// The opening an undo restores (D-051a): while [start] equals the opening
/// that an earlier, now undone, opening-changing batch of the same account
/// applied, that batch's previous opening replaces it, so an opening set by
/// an undone batch never comes back. The walk stops at a batch whose own undo
/// could not have reverted the opening against the ledger as it is now, so
/// the result does not depend on the undo order (P2-1), and at a still
/// committed batch that applied the opening, which relies on it (CD-6,
/// D-058 c).
Future<_OpeningPoint> _walkBackOpening(
  AppDatabase db, {
  required ImportBatche batch,
  required _OpeningPoint start,
}) async {
  final committedAtRaw = batch.committedAt;
  if (committedAtRaw == null) return start;
  final committedAt = DateTime.parse(committedAtRaw);
  final earlierRows =
      await (db.select(db.importBatches)..where(
            (t) =>
                t.accountId.equals(batch.accountId) &
                t.status.isIn(const ['committed', 'undone']) &
                t.committedAt.isNotNull() &
                t.id.equals(batch.id).not(),
          ))
          .get();
  final candidates = <_OpeningBatch>[];
  for (final row in earlierRows) {
    // Compared as instants, not ISO text (fractional seconds vary in length).
    final rowCommittedAt = DateTime.parse(row.committedAt!);
    if (!rowCommittedAt.isBefore(committedAt)) continue;
    // An undecodable summary throws, exactly as this batch's own does.
    final summary = _decodeBatchEvidence(row.evidenceJson).summary;
    if (summary == null || !summary.openingChange) continue;
    final applied = summary.appliedOpening;
    final previous = summary.previousOpening;
    if (applied == null || previous == null) continue;
    candidates.add((
      id: row.id,
      committedAt: rowCommittedAt,
      applied: applied,
      previous: previous,
      kind: summary.openingChangeKind ?? OpeningChangeKind.first,
      committed: row.status == 'committed',
    ));
  }

  var target = start;
  final used = <String>{};
  while (true) {
    // Any still-committed batch that applied this opening relies on it (CD-6).
    if (candidates.any(
      (c) =>
          c.committed &&
          c.applied.date == target.date &&
          c.applied.paise == target.paise,
    )) {
      return target;
    }
    _OpeningBatch? best;
    for (final c in candidates) {
      if (c.applied.date != target.date || c.applied.paise != target.paise) {
        continue;
      }
      if (best == null ||
          c.committedAt.isAfter(best.committedAt) ||
          (c.committedAt == best.committedAt && c.id.compareTo(best.id) > 0)) {
        best = c;
      }
    }
    if (best == null) return target;
    if (!used.add(best.id)) return target;
    if (!await _couldRevertOpening(db, batch.accountId, best)) return target;
    target = best.previous;
  }
}

/// The same `first` / `backfill` preconditions `_undoBatch` applies to its own
/// opening, checked for the earlier undone batch [undone] against the ledger
/// as it is now.
Future<bool> _couldRevertOpening(
  AppDatabase db,
  String accountId,
  _OpeningBatch undone,
) async {
  final query = db.select(db.ledgerEntries)..limit(1);
  switch (undone.kind) {
    case OpeningChangeKind.first:
      query.where((t) => t.accountId.equals(accountId));
    case OpeningChangeKind.backfill:
      query.where(
        (t) =>
            t.accountId.equals(accountId) &
            t.date.isSmallerThanValue(undone.previous.date.toIso()),
      );
  }
  return (await query.get()).isEmpty;
}
