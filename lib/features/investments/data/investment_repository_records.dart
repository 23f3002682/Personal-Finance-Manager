part of 'investment_repository.dart';

// Bodies of the transaction and valuation methods and their shared helpers.
// Every write function here runs inside the `database.transaction` that the
// public method on [InvestmentRepository] opens.

/// A holding's transactions by date, then id; only those on or before
/// [onOrBefore] when given (the boundary day is included).
Future<List<InvestmentTxn>> _txnsOf(
  AppDatabase db,
  String holdingId, {
  LocalDate? onOrBefore,
}) async {
  final rows =
      await (db.select(db.investmentTxns)
            ..where(
              (t) =>
                  t.holdingId.equals(holdingId) &
                  (onOrBefore == null
                      ? const Constant(true)
                      : t.date.isSmallerOrEqualValue(onOrBefore.toIso())),
            )
            ..orderBy([
              (t) => OrderingTerm.asc(t.date),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();
  return rows.map(txnFromRow).toList();
}

/// A holding's valuations by date, then id.
Future<List<Valuation>> _valuationsOf(AppDatabase db, String holdingId) async {
  final rows =
      await (db.select(db.valuations)
            ..where((t) => t.holdingId.equals(holdingId))
            ..orderBy([
              (t) => OrderingTerm.asc(t.date),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();
  return rows.map(valuationFromRow).toList();
}

/// Runs the record rules on the holding's complete set after the change.
Future<void> _checkSet(
  AppDatabase db,
  Holding holding, {
  required Iterable<InvestmentTxn> txns,
  required Iterable<Valuation> valuations,
}) async {
  final instrumentRow = await (db.select(
    db.instruments,
  )..where((t) => t.id.equals(holding.instrumentId))).getSingleOrNull();
  if (instrumentRow == null) throw _refuse(InvestmentProblem.notFound);
  checkHoldingRecords(
    instrument: instrumentFromRow(instrumentRow),
    holding: holding,
    txns: txns,
    valuations: valuations,
  );
}

/// Appends one audit row in the caller's transaction.
Future<void> _audit(
  InvestmentRepository repo,
  String entityType,
  String entityId,
  String action,
  Map<String, dynamic> previous,
) => writeChangeLog(
  repo.database,
  clock: repo.clock,
  ids: repo.ids,
  entityType: entityType,
  entityId: entityId,
  action: action,
  previous: previous,
);

/// The stored transaction row, which must exist.
Future<InvestmentTxnRow> _requireTxnRow(AppDatabase db, String id) async {
  final row = await (db.select(
    db.investmentTxns,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  if (row == null) throw _refuse(InvestmentProblem.notFound);
  return row;
}

Future<ValuationRow> _requireValuationRow(AppDatabase db, String id) async {
  final row = await (db.select(
    db.valuations,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  if (row == null) throw _refuse(InvestmentProblem.notFound);
  return row;
}

Future<InvestmentTxn> _addTransaction(
  InvestmentRepository repo, {
  required String holdingId,
  required LocalDate date,
  required InvestmentTxnType type,
  Units? units,
  UnitPrice? price,
  Money? amount,
  String note = '',
}) async {
  final db = repo.database;
  final txn = InvestmentTxn(
    id: repo.ids.newId(),
    holdingId: holdingId,
    date: date,
    type: type,
    units: units,
    price: price,
    amount: amount,
    source: TxnSource.manual,
    note: note,
  );
  final holding = holdingFromRow(await repo._requireHoldingRow(holdingId));
  await _checkSet(
    db,
    holding,
    txns: [...await _txnsOf(db, holdingId), txn],
    valuations: await _valuationsOf(db, holdingId),
  );
  final now = repo._now();
  await db
      .into(db.investmentTxns)
      .insert(
        InvestmentTxnsCompanion.insert(
          id: txn.id,
          holdingId: txn.holdingId,
          date: txn.date.toIso(),
          type: txn.type.wire,
          unitsMicro: Value(txn.units?.micro),
          priceMicro: Value(txn.price?.micro),
          amountPaise: Value(txn.amount?.paise),
          source: txn.source.wire,
          evidenceJson: const Value('{}'),
          note: Value(txn.note),
          createdAt: now,
          updatedAt: now,
        ),
      );
  return txn;
}

Future<InvestmentTxn> _updateTransaction(
  InvestmentRepository repo,
  InvestmentTxn txn,
) async {
  final db = repo.database;
  final stored = await _requireTxnRow(db, txn.id);
  final holding = holdingFromRow(
    await repo._requireHoldingRow(stored.holdingId),
  );
  if (stored.source != TxnSource.manual.wire) {
    throw _refuse(InvestmentProblem.casRowReadOnly);
  }
  if (stored.holdingId != txn.holdingId ||
      stored.source != txn.source.wire ||
      stored.casBatchId != txn.casBatchId ||
      stored.ledgerEntryId != txn.ledgerEntryId) {
    throw _refuse(InvestmentProblem.immutableField);
  }
  // A linked transaction keeps the facts the link rule checked (TASK-086).
  if (stored.ledgerEntryId != null &&
      (stored.date != txn.date.toIso() ||
          stored.type != txn.type.wire ||
          stored.amountPaise != txn.amount?.paise)) {
    throw _refuse(InvestmentProblem.txnLinked);
  }
  final others = (await _txnsOf(
    db,
    stored.holdingId,
  )).where((t) => t.id != txn.id);
  await _checkSet(
    db,
    holding,
    txns: [...others, txn],
    valuations: await _valuationsOf(db, stored.holdingId),
  );
  await _audit(repo, 'investment_txn', txn.id, 'edit', stored.toJson());
  await (db.update(db.investmentTxns)..where((t) => t.id.equals(txn.id))).write(
    InvestmentTxnsCompanion(
      date: Value(txn.date.toIso()),
      type: Value(txn.type.wire),
      unitsMicro: Value(txn.units?.micro),
      priceMicro: Value(txn.price?.micro),
      amountPaise: Value(txn.amount?.paise),
      note: Value(txn.note),
      updatedAt: Value(repo._now()),
    ),
  );
  return txn;
}

Future<void> _deleteTransaction(InvestmentRepository repo, String id) async {
  final db = repo.database;
  final stored = await _requireTxnRow(db, id);
  final holding = holdingFromRow(
    await repo._requireHoldingRow(stored.holdingId),
  );
  if (stored.ledgerEntryId != null) throw _refuse(InvestmentProblem.txnLinked);
  if (stored.source != TxnSource.manual.wire) {
    throw _refuse(InvestmentProblem.casRowReadOnly);
  }
  final others = (await _txnsOf(db, stored.holdingId)).where((t) => t.id != id);
  await _checkSet(
    db,
    holding,
    txns: others,
    valuations: await _valuationsOf(db, stored.holdingId),
  );
  await _audit(repo, 'investment_txn', id, 'delete', stored.toJson());
  await (db.delete(db.investmentTxns)..where((t) => t.id.equals(id))).go();
}

Future<Valuation> _addValuation(
  InvestmentRepository repo, {
  required String holdingId,
  required LocalDate date,
  required Money value,
  String note = '',
}) async {
  final db = repo.database;
  final valuation = Valuation(
    id: repo.ids.newId(),
    holdingId: holdingId,
    date: date,
    value: value,
    note: note,
  );
  final holding = holdingFromRow(await repo._requireHoldingRow(holdingId));
  await _checkSet(
    db,
    holding,
    txns: await _txnsOf(db, holdingId),
    valuations: [...await _valuationsOf(db, holdingId), valuation],
  );
  await db
      .into(db.valuations)
      .insert(
        ValuationsCompanion.insert(
          id: valuation.id,
          holdingId: valuation.holdingId,
          date: valuation.date.toIso(),
          valuePaise: valuation.value.paise,
          note: Value(valuation.note),
        ),
      );
  return valuation;
}

Future<Valuation> _updateValuation(
  InvestmentRepository repo,
  Valuation valuation,
) async {
  final db = repo.database;
  final stored = await _requireValuationRow(db, valuation.id);
  final holding = holdingFromRow(
    await repo._requireHoldingRow(stored.holdingId),
  );
  if (stored.holdingId != valuation.holdingId) {
    throw _refuse(InvestmentProblem.immutableField);
  }
  final others = (await _valuationsOf(
    db,
    stored.holdingId,
  )).where((v) => v.id != valuation.id);
  await _checkSet(
    db,
    holding,
    txns: await _txnsOf(db, stored.holdingId),
    valuations: [...others, valuation],
  );
  await _audit(repo, 'valuation', valuation.id, 'edit', stored.toJson());
  await (db.update(
    db.valuations,
  )..where((t) => t.id.equals(valuation.id))).write(
    ValuationsCompanion(
      date: Value(valuation.date.toIso()),
      valuePaise: Value(valuation.value.paise),
      note: Value(valuation.note),
    ),
  );
  return valuation;
}

Future<void> _deleteValuation(InvestmentRepository repo, String id) async {
  final db = repo.database;
  final stored = await _requireValuationRow(db, id);
  await repo._requireHoldingRow(stored.holdingId);
  await _audit(repo, 'valuation', id, 'delete', stored.toJson());
  await (db.delete(db.valuations)..where((t) => t.id.equals(id))).go();
}
