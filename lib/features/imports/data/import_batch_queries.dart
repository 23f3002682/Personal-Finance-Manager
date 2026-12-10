part of 'import_repository.dart';

Future<void> _validateRowDecision(
  AppDatabase db,
  LedgerValidator validator,
  RecurringRepository recurring, {
  required ImportBatche batch,
  required int ordinal,
  required RowDecision decision,
  required ParsedRow effectiveRow,
  Set<String>? claimedMatchedIds,
  Set<String>? claimedPairIds,
  Set<String>? claimedScheduleMonths,
}) async {
  if (decision.action == RowAction.skipDuplicate ||
      decision.action == RowAction.adoptExisting) {
    final matchedId = decision.matchedEntryId!;
    final entry = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(matchedId))).getSingleOrNull();
    if (entry == null) throw StateError('Matched entry not found.');
    if (entry.accountId != batch.accountId) {
      throw ArgumentError('Matched entry belongs to a different account.');
    }
    if (entry.importBatchId != null) {
      final sourceBatch = await _requireBatch(db, entry.importBatchId!);
      if (sourceBatch.status == 'undone') {
        throw StateError('Matched entry belongs to an undone batch.');
      }
    }
    if (claimedMatchedIds != null) {
      if (!claimedMatchedIds.add(matchedId)) {
        throw StateError(
          'Matched entry is already claimed by another row in this batch.',
        );
      }
    } else {
      final conflict =
          await (db.select(db.importRows)
                ..where(
                  (t) =>
                      t.batchId.equals(batch.id) &
                      t.matchedEntryId.equals(matchedId) &
                      t.ordinal.equals(ordinal).not(),
                )
                ..limit(1))
              .get();
      if (conflict.isNotEmpty) {
        throw StateError(
          'Matched entry is already claimed by another row in this batch.',
        );
      }
    }
    if (effectiveRow.amount == null || effectiveRow.direction == null) {
      throw StateError('Row has no amount to match.');
    }
    if (entry.amountPaise != effectiveRow.amount!.paise ||
        entry.direction != effectiveRow.direction!.name) {
      throw StateError('Matched entry differs in amount or direction.');
    }
    if (decision.action == RowAction.skipDuplicate) {
      if (entry.source != 'import') {
        throw StateError('A duplicate must be an imported entry.');
      }
      if (effectiveRow.date == null ||
          entry.date != effectiveRow.date!.toIso()) {
        throw StateError('Matched entry differs in date.');
      }
    } else {
      if (entry.source != 'manual' && entry.source != 'derived') {
        throw StateError('Only a manual or derived entry can be adopted.');
      }
      if (batch.periodStart != null && batch.periodEnd != null) {
        final entryDate = LocalDate.parse(entry.date);
        final periodStart = LocalDate.parse(batch.periodStart!);
        final periodEnd = LocalDate.parse(batch.periodEnd!);
        if (entryDate.isBefore(periodStart) || entryDate.isAfter(periodEnd)) {
          throw StateError(
            'Matched entry is dated outside the statement period. Correct its date first.',
          );
        }
      }
    }
  }

  final movement = decision.movement;
  if (movement != null) {
    if (movement.counterAccountId == batch.accountId) {
      throw ArgumentError('Counter account must differ from batch account.');
    }
    final counter = await validator.requireAccount(movement.counterAccountId);
    if (counter.archived) throw StateError('Account is archived.');
    LedgerRow? pair;
    if (movement.pairEntryId != null) {
      pair = await (db.select(
        db.ledgerEntries,
      )..where((t) => t.id.equals(movement.pairEntryId!))).getSingleOrNull();
      if (pair == null) throw StateError('Pair entry not found.');
      if (pair.source != 'import') {
        throw StateError('Pair entry must be an imported entry.');
      }
      final pairBatchId = pair.importBatchId;
      if (pairBatchId == null) {
        throw StateError('Only imported entries can be linked here.');
      }
      final pairBatch = await (db.select(
        db.importBatches,
      )..where((t) => t.id.equals(pairBatchId))).getSingleOrNull();
      if (pairBatch == null || pairBatch.status == 'undone') {
        throw StateError('Entries from an undone batch cannot be paired.');
      }
      if (pair.linkGroupId != null) {
        throw StateError('Pair entry is already linked.');
      }
      if (pair.kind != TransactionKind.unclassified.name) {
        throw StateError('Pair entry must be unclassified.');
      }
      if (pair.accountId != movement.counterAccountId) {
        throw ArgumentError('Pair entry belongs to a different account.');
      }
    }
    await _validateMovementLink(
      db,
      validator,
      batch: batch,
      ordinal: ordinal,
      movement: movement,
      counter: counter,
      pair: pair,
      effectiveRow: effectiveRow,
      claimedPairIds: claimedPairIds,
    );
  }

  final scheduleId = decision.scheduleId;
  if (scheduleId != null) {
    final schedule = await recurring.byId(scheduleId);
    if (schedule == null ||
        !schedule.coversMonth(decision.scheduleMonth!) ||
        schedule.accountId != batch.accountId ||
        effectiveRow.direction != schedule.direction) {
      throw ArgumentError('This row does not fit that schedule.');
    }
    if (decision.action == RowAction.create) {
      await _claimScheduleMonth(
        db,
        batch: batch,
        ordinal: ordinal,
        scheduleId: scheduleId,
        scheduleMonth: decision.scheduleMonth!,
        claimedScheduleMonths: claimedScheduleMonths,
      );
    }
  }
}

/// One row per expected item (schedule + month) in a batch (CD-2): refuses a
/// second `create` row that claims the same one.
Future<void> _claimScheduleMonth(
  AppDatabase db, {
  required ImportBatche batch,
  required int ordinal,
  required String scheduleId,
  required YearMonth scheduleMonth,
  required Set<String>? claimedScheduleMonths,
}) async {
  const claimed =
      'This expected item is already matched by another row in this batch.';
  if (claimedScheduleMonths != null) {
    if (!claimedScheduleMonths.add('$scheduleId|$scheduleMonth')) {
      throw StateError(claimed);
    }
    return;
  }
  final others =
      await (db.select(db.importRows)..where(
            (t) => t.batchId.equals(batch.id) & t.ordinal.equals(ordinal).not(),
          ))
          .get();
  for (final other in others) {
    final decision = _decodeRowDecision(other.decisionJson);
    if (decision.action == RowAction.create &&
        decision.scheduleId == scheduleId &&
        decision.scheduleMonth == scheduleMonth) {
      throw StateError(claimed);
    }
  }
}

/// The writer's own `linkPair` / `addDerivedCounterLeg` checks, run when a
/// movement decision is set so commit never fails halfway (P2-4), plus one
/// claim per pair entry within the batch.
Future<void> _validateMovementLink(
  AppDatabase db,
  LedgerValidator validator, {
  required ImportBatche batch,
  required int ordinal,
  required RowMovement movement,
  required AccountRow counter,
  required LedgerRow? pair,
  required ParsedRow effectiveRow,
  required Set<String>? claimedPairIds,
}) async {
  LedgerValidator.checkKindMovement(movement.kind, movement: true);
  final amount = effectiveRow.amount;
  final direction = effectiveRow.direction;
  if (amount == null || direction == null) {
    throw StateError('Row has no amount to link.');
  }
  final rowIsDebit = direction == EntryDirection.debit;
  await validator.requireMovementAccounts(
    rowIsDebit ? batch.accountId : movement.counterAccountId,
    rowIsDebit ? movement.counterAccountId : batch.accountId,
    movement.kind,
  );
  if (pair == null) {
    if (counter.tracking != 'manual') {
      throw StateError('Derived legs are only for manually tracked accounts.');
    }
    return;
  }
  if (pair.amountPaise != amount.paise) {
    throw ArgumentError('Paired entries must have equal amounts.');
  }
  if (pair.direction == direction.name) {
    throw ArgumentError('Pair requires one debit entry and one credit entry.');
  }
  final rowDate = effectiveRow.date;
  if (rowDate == null) throw StateError('Row has no date to link.');
  if (LocalDate.parse(pair.date).differenceInDays(rowDate).abs() > 7) {
    throw ArgumentError('Paired entries must be at most 7 days apart.');
  }
  if (await validator.hasInboundReturns([pair.id])) {
    throw StateError('Entries with linked returns cannot be paired.');
  }

  const claimed = 'Pair entry is already claimed by another row in this batch.';
  if (claimedPairIds != null) {
    if (!claimedPairIds.add(pair.id)) throw StateError(claimed);
    return;
  }
  // decision_json is NOT NULL (every staged row stores its default).
  final others =
      await (db.select(db.importRows)..where(
            (t) => t.batchId.equals(batch.id) & t.ordinal.equals(ordinal).not(),
          ))
          .get();
  for (final other in others) {
    if (_decodeRowDecision(other.decisionJson).movement?.pairEntryId ==
        pair.id) {
      throw StateError(claimed);
    }
  }
}

Future<List<ImportBatchSummary>> _listBatches(
  AppDatabase db,
  String accountId,
) async {
  final batchRows =
      await (db.select(db.importBatches)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([
              (t) => OrderingTerm.desc(t.createdAt),
              (t) => OrderingTerm.desc(t.id),
            ]))
          .get();
  if (batchRows.isEmpty) return const [];

  final countsByBatch = <String, _MutableCounts>{
    for (final b in batchRows) b.id: _MutableCounts(),
  };
  final batchIds = [for (final b in batchRows) b.id];
  for (var i = 0; i < batchIds.length; i += 500) {
    final chunk = batchIds.sublist(i, (i + 500).clamp(0, batchIds.length));
    final rows = await (db.select(
      db.importRows,
    )..where((t) => t.batchId.isIn(chunk))).get();
    for (final r in rows) {
      final decision = _decodeRowDecision(r.decisionJson);
      countsByBatch[r.batchId]!.add(decision.action);
    }
  }

  return [
    for (final b in batchRows)
      ImportBatchSummary(
        id: b.id,
        accountId: b.accountId,
        status: b.status,
        reconcileStatus: b.reconcileStatus,
        period: b.periodStart != null && b.periodEnd != null
            ? (
                start: LocalDate.parse(b.periodStart!),
                end: LocalDate.parse(b.periodEnd!),
              )
            : null,
        sourceName: b.sourceName,
        statementType: StatementType.values.byName(b.statementType),
        openingBalance: b.openingPaise == null ? null : Money(b.openingPaise!),
        closingBalance: b.closingPaise == null ? null : Money(b.closingPaise!),
        counts: countsByBatch[b.id]!.build(),
        createdAt: DateTime.parse(b.createdAt).toUtc(),
        committedAt: b.committedAt == null
            ? null
            : DateTime.parse(b.committedAt!).toUtc(),
        undoneAt: b.undoneAt == null
            ? null
            : DateTime.parse(b.undoneAt!).toUtc(),
      ),
  ];
}

final class _MutableCounts {
  int create = 0;
  int skipDuplicate = 0;
  int adoptExisting = 0;
  int skipUser = 0;

  void add(RowAction action) {
    switch (action) {
      case RowAction.create:
        create++;
      case RowAction.skipDuplicate:
        skipDuplicate++;
      case RowAction.adoptExisting:
        adoptExisting++;
      case RowAction.skipUser:
        skipUser++;
    }
  }

  ImportRowCounts build() => ImportRowCounts(
    create: create,
    skipDuplicate: skipDuplicate,
    adoptExisting: adoptExisting,
    skipUser: skipUser,
  );
}

Future<CoverageGrid> _coverageGrid(
  AppDatabase db, {
  required LocalDate firstMonth,
  required LocalDate lastMonth,
}) async {
  final accountRows =
      await (db.select(db.accounts)
            ..where(
              (t) =>
                  t.ownerId.equals(defaultProfileId) &
                  t.archived.equals(false) &
                  t.tracking.equals('statement'),
            )
            ..orderBy([
              (t) => OrderingTerm.asc(t.name),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();
  final accountIds = [for (final row in accountRows) row.id];
  if (accountIds.isEmpty) {
    return coverage(
      committedBatches: const [],
      accountIds: const [],
      firstMonth: firstMonth,
      lastMonth: lastMonth,
    );
  }

  // Batches just outside the grid can still bridge into its edge months.
  final earliest = LocalDate(1, 1, 1);
  final latest = LocalDate(9999, 12, 31);
  final windowStart = firstMonth.differenceInDays(earliest) >= 62
      ? firstMonth.addDays(-62)
      : earliest;
  final windowEnd = latest.differenceInDays(lastMonth) >= 62
      ? lastMonth.addDays(62)
      : latest;
  final batchRows =
      await (db.select(db.importBatches)..where(
            (t) =>
                t.accountId.isIn(accountIds) &
                t.status.equals('committed') &
                t.periodStart.isNotNull() &
                t.periodEnd.isNotNull() &
                t.periodEnd.isBiggerOrEqualValue(windowStart.toIso()) &
                t.periodStart.isSmallerOrEqualValue(windowEnd.toIso()),
          ))
          .get();

  final batches = [
    for (final row in batchRows)
      (
        accountId: row.accountId,
        start: LocalDate.parse(row.periodStart!),
        end: LocalDate.parse(row.periodEnd!),
        reconcileStatus: row.reconcileStatus,
        openingPaise: row.openingPaise,
        closingPaise: row.closingPaise,
      ),
  ];

  return coverage(
    committedBatches: batches,
    accountIds: accountIds,
    firstMonth: firstMonth,
    lastMonth: lastMonth,
  );
}
