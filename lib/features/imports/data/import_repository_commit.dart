part of 'import_repository.dart';

Future<void> _commitBatch(
  AppDatabase db, {
  required Clock clock,
  required IdGenerator ids,
  required ImportedLedgerWriter writer,
  required LedgerValidator validator,
  required String batchId,
  required bool setOpeningFromStatement,
  required bool acceptIncomplete,
  Future<void> Function(String step)? faultHook,
}) async {
  // Step 1 ('gate'): verify staged status, re-evaluate gates, and revalidate
  // every row decision against the live DB inside this transaction.
  final batch = await _requireBatch(db, batchId, expectedStatus: 'staged');
  final loaded = await _loadDraft(db, batch);
  final outcome = await _evaluateInDb(
    db,
    validator,
    batch,
    setOpeningFromStatement: setOpeningFromStatement,
    acceptIncomplete: acceptIncomplete,
  );
  if (!outcome.canCommit) {
    final codes = <String>{
      for (final i in outcome.gate1.issues)
        if (i.blocking) i.code,
      for (final i in outcome.issues)
        if (i.blocking) i.code,
    };
    throw StateError('Import cannot be committed: ${codes.join(', ')}');
  }

  final effective = effectiveStatement(loaded.evidence, loaded.decisions);
  final recurring = RecurringRepository(db, clock: clock, ids: ids);
  final claimedMatchedIds = <String>{};
  final claimedPairIds = <String>{};
  final claimedScheduleMonths = <String>{};
  for (final row in effective.rows) {
    final decision = loaded.decisions[row.ordinal]!;
    await _validateRowDecision(
      db,
      validator,
      recurring,
      batch: batch,
      ordinal: row.ordinal,
      decision: decision,
      effectiveRow: row,
      claimedMatchedIds: claimedMatchedIds,
      claimedPairIds: claimedPairIds,
      claimedScheduleMonths: claimedScheduleMonths,
    );
    if (decision.action == RowAction.create &&
        (row.date == null ||
            row.amount == null ||
            !row.amount!.isPositive ||
            row.direction == null)) {
      throw StateError('Import cannot be committed: incomplete_create_row');
    }
  }
  await faultHook?.call('gate');

  // Step 2 ('opening'): switch manual account to statement-tracked (first,
  // before any opening change) and apply opening-date/balance changes before
  // inserting entries because LedgerValidator enforces `entry.date >= account.openingDate`.
  var account = await validator.requireAccount(batch.accountId);
  if (account.tracking != AccountTracking.statement.name) {
    await writeChangeLog(
      db,
      clock: clock,
      ids: ids,
      entityType: 'account',
      entityId: account.id,
      action: 'tracking_from_import',
      previous: account.toJson(),
    );
    await (db.update(db.accounts)..where((t) => t.id.equals(account.id))).write(
      AccountsCompanion(tracking: Value(AccountTracking.statement.name)),
    );
    account = await validator.requireAccount(batch.accountId);
  }

  _OpeningPoint? previousOpening;
  _OpeningPoint? appliedOpening;
  if (outcome.openingChange) {
    previousOpening = _OpeningPoint(
      date: LocalDate.parse(account.openingDate),
      paise: account.openingPaise,
    );
    // A late-posted row dated before the period (D-051b) must not predate
    // the opening, or the validator refuses it at the entries step.
    var openingDate = effective.metadata.periodStart!;
    for (final row in effective.rows) {
      if (loaded.decisions[row.ordinal]!.action != RowAction.create) continue;
      final rowDate = row.date!;
      if (rowDate.isBefore(openingDate)) openingDate = rowDate;
    }
    final opening = effective.metadata.openingBalance!;
    final isCard = account.type == AccountType.creditCard.name;
    final ledgerOpening = isCard ? -opening : opening;
    appliedOpening = _OpeningPoint(
      date: openingDate,
      paise: ledgerOpening.paise,
    );

    await writeChangeLog(
      db,
      clock: clock,
      ids: ids,
      entityType: 'account',
      entityId: account.id,
      action: 'opening_from_import',
      previous: account.toJson(),
    );
    await (db.update(db.accounts)..where((t) => t.id.equals(account.id))).write(
      AccountsCompanion(
        openingDate: Value(openingDate.toIso()),
        openingPaise: Value(ledgerOpening.paise),
      ),
    );
  }
  await faultHook?.call('opening');

  // Step 3 ('entries'): insert each `create` row via ImportedLedgerWriter and
  // record its schedule match, if any.
  final createdByOrdinal = <int, LedgerTransaction>{};
  final counts = _MutableCounts();
  for (var i = 0; i < effective.rows.length; i++) {
    final effRow = effective.rows[i];
    final rawRow = loaded.evidence.rows[i];
    final decision = loaded.decisions[effRow.ordinal]!;
    counts.add(decision.action);
    if (decision.action != RowAction.create) continue;

    // A rule deleted since staging loses only its provenance; the
    // classification stays.
    final decisionRuleId = decision.ruleId;
    var ruleStillExists = false;
    if (decisionRuleId != null) {
      final rule = await (db.select(
        db.rules,
      )..where((t) => t.id.equals(decisionRuleId))).getSingleOrNull();
      ruleStillExists = rule != null;
    }
    final created = await writer.insertImported(
      batchId: batchId,
      accountId: batch.accountId,
      date: effRow.date!,
      amount: effRow.amount!,
      direction: effRow.direction!,
      narration: rawRow.narration,
      kind: decision.kind,
      categoryId: decision.categoryId,
      merchant: decision.merchant,
      note: decision.note,
      // A rule default is never "reviewed", even if its rule is gone now.
      reviewed:
          decision.kind != TransactionKind.unclassified &&
          decision.ruleId == null,
      ruleId: ruleStillExists ? decisionRuleId : null,
      incomeSourceId: decision.incomeSourceId,
    );
    // The entry keeps the decision's classification (the user's authority);
    // the schedule's effect is not applied again. A month that got an outcome
    // since staging throws a StateError, which fails the whole commit.
    final scheduleId = decision.scheduleId;
    if (scheduleId != null) {
      await recurring.recordMatch(
        scheduleId,
        decision.scheduleMonth!,
        created.id,
      );
    }
    createdByOrdinal[effRow.ordinal] = created;
    await (db.update(db.importRows)..where(
          (t) => t.batchId.equals(batchId) & t.ordinal.equals(effRow.ordinal),
        ))
        .write(ImportRowsCompanion(ledgerEntryId: Value(created.id)));
  }
  await faultHook?.call('entries');

  // Step 4 ('movements'): pair cross-batch legs or derive manual counter-legs.
  for (final effRow in effective.rows) {
    final decision = loaded.decisions[effRow.ordinal]!;
    if (decision.action != RowAction.create || decision.movement == null) {
      continue;
    }
    final movement = decision.movement!;
    final created = createdByOrdinal[effRow.ordinal]!;
    final pairId = movement.pairEntryId;
    if (pairId != null) {
      final pairRow = await validator.requireEntry(pairId);
      final createdIsDebit = created.direction == EntryDirection.debit;
      await writer.linkPair(
        debitEntryId: createdIsDebit ? created.id : pairRow.id,
        creditEntryId: createdIsDebit ? pairRow.id : created.id,
        kind: movement.kind,
      );
    } else {
      await writer.addDerivedCounterLeg(
        importedEntryId: created.id,
        counterAccountId: movement.counterAccountId,
        kind: movement.kind,
      );
    }
  }
  await faultHook?.call('movements');

  // Step 5 ('batch'): finalize batch state, store commit summary, and audit.
  final summary = <String, Object?>{
    'counts': {
      'create': counts.create,
      'skipDuplicate': counts.skipDuplicate,
      'adoptExisting': counts.adoptExisting,
      'skipUser': counts.skipUser,
    },
    'continuityDifference': outcome.continuityDifference?.paise,
    'closingDifference': outcome.closingDifference?.paise,
    'ledgerOnlyCount': outcome.ledgerOnlyEntryIds.length,
    'openingChange': outcome.openingChange,
    if (outcome.openingChangeKind != null)
      'openingChangeKind': outcome.openingChangeKind!.name,
    if (previousOpening != null)
      'previousOpening': {
        'date': previousOpening.date.toIso(),
        'paise': previousOpening.paise,
      },
    if (appliedOpening != null)
      'appliedOpening': {
        'date': appliedOpening.date.toIso(),
        'paise': appliedOpening.paise,
      },
    'profileId': batch.profileId,
  };
  final updatedEvidenceJson = _encodeBatchEvidence(
    loaded.evidence,
    summary: summary,
    ai: loaded.ai,
  );
  final committedAtIso = clock.nowUtc().toIso8601String();
  await writeChangeLog(
    db,
    clock: clock,
    ids: ids,
    entityType: 'import_batch',
    entityId: batchId,
    action: 'commit',
    previous: batch.toJson(),
  );
  await (db.update(db.importBatches)..where((t) => t.id.equals(batchId))).write(
    ImportBatchesCompanion(
      status: const Value('committed'),
      reconcileStatus: Value(outcome.label!),
      openingPaise: Value(loaded.evidence.metadata.openingBalance?.paise),
      closingPaise: Value(loaded.evidence.metadata.closingBalance?.paise),
      committedAt: Value(committedAtIso),
      evidenceJson: Value(updatedEvidenceJson),
    ),
  );
  await faultHook?.call('batch');

  // Post-condition inside the same transaction: verify B(periodEnd) == s(closing).
  if (outcome.label == 'reconciled') {
    final account = await validator.requireAccount(batch.accountId);
    final periodEnd = loaded.evidence.metadata.periodEnd!;
    final closing = loaded.evidence.metadata.closingBalance!;
    final isCard = account.type == AccountType.creditCard.name;
    final expectedClosing = isCard ? -closing : closing;
    final actualClosing = await _computeBalanceAt(db, account, periodEnd);
    if (actualClosing != expectedClosing) {
      throw StateError('Post-commit balance check failed.');
    }
  }
}
