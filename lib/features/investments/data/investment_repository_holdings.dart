part of 'investment_repository.dart';

// Bodies of the holding write methods and the pre-checks shared by the
// instrument and holding writes. Every function here runs inside the
// `database.transaction` that the public method on [InvestmentRepository] opens.

Future<void> _requireUsableCategory(
  InvestmentRepository repo,
  String categoryId,
) async {
  final row = await repo._categoryRow(categoryId);
  if (row == null) throw _refuse(InvestmentProblem.notFound);
  if (row.archived) throw _refuse(InvestmentProblem.archivedCategory);
}

Future<void> _requireUniqueCodes(
  InvestmentRepository repo,
  Instrument instrument,
) async {
  final db = repo.database;
  final isin = instrument.isin;
  if (isin != null) {
    final clash =
        await (db.select(db.instruments)..where(
              (t) => t.isin.equals(isin) & t.id.equals(instrument.id).not(),
            ))
            .get();
    if (clash.isNotEmpty) throw _refuse(InvestmentProblem.duplicateIsin);
  }
  final amfiCode = instrument.amfiCode;
  if (amfiCode != null) {
    final clash =
        await (db.select(db.instruments)..where(
              (t) =>
                  t.amfiCode.equals(amfiCode) &
                  t.id.equals(instrument.id).not(),
            ))
            .get();
    if (clash.isNotEmpty) throw _refuse(InvestmentProblem.duplicateAmfiCode);
  }
}

Future<bool> _fillAmfiCode(
  InvestmentRepository repo,
  String instrumentId,
  String amfiCode,
) async {
  final db = repo.database;
  final row = await repo._instrumentRow(instrumentId);
  if (row == null) throw _refuse(InvestmentProblem.notFound);
  // The Instrument constructor applies the code shape (invalidAmfiCode).
  final filled = Instrument(
    id: row.id,
    categoryId: row.categoryId,
    name: row.name,
    isin: row.isin,
    amfiCode: amfiCode,
    symbol: row.symbol,
    valuationMethod: ValuationMethod.fromWire(row.valuationMethod),
    archived: row.archived,
  );
  if (row.amfiCode != null) return false;
  final clash =
      await (db.select(db.instruments)
            ..where((t) => t.amfiCode.equals(amfiCode))
            ..limit(1))
          .get();
  if (clash.isNotEmpty) return false;
  await (db.update(db.instruments)..where((t) => t.id.equals(instrumentId)))
      .write(InstrumentsCompanion(amfiCode: Value(filled.amfiCode)));
  return true;
}

Future<bool> _instrumentHasHolding(AppDatabase db, String instrumentId) async {
  final rows =
      await (db.select(db.holdings)
            ..where((t) => t.instrumentId.equals(instrumentId))
            ..limit(1))
          .get();
  return rows.isNotEmpty;
}

Future<void> _requireUniqueHolding(AppDatabase db, Holding holding) async {
  final clash =
      await (db.select(db.holdings)..where(
            (t) =>
                t.ownerId.equals(defaultProfileId) &
                t.instrumentId.equals(holding.instrumentId) &
                t.accountRef.equals(holding.accountRef) &
                t.id.equals(holding.id).not(),
          ))
          .get();
  if (clash.isNotEmpty) throw _refuse(InvestmentProblem.duplicateHolding);
}

Future<Holding> _createHolding(
  InvestmentRepository repo, {
  required String instrumentId,
  required String accountRef,
  required LocalDate openedOn,
  LocalDate? closedOn,
  int? rateBp,
  Compounding? compounding,
  FdPayout? payout,
  LocalDate? maturityDate,
}) async {
  final db = repo.database;
  final holding = Holding(
    id: repo.ids.newId(),
    instrumentId: instrumentId,
    accountRef: accountRef.trim(),
    openedOn: openedOn,
    closedOn: closedOn,
    rateBp: rateBp,
    compounding: compounding,
    payout: payout,
    maturityDate: maturityDate,
  );
  final instrumentRow = await repo._instrumentRow(instrumentId);
  if (instrumentRow == null) throw _refuse(InvestmentProblem.notFound);
  if (instrumentRow.archived) {
    throw _refuse(InvestmentProblem.archivedInstrument);
  }
  await _requireUniqueHolding(db, holding);
  checkHoldingRecords(
    instrument: instrumentFromRow(instrumentRow),
    holding: holding,
    txns: const [],
    valuations: const [],
  );
  await db
      .into(db.holdings)
      .insert(
        HoldingsCompanion.insert(
          id: holding.id,
          ownerId: const Value(defaultProfileId),
          instrumentId: holding.instrumentId,
          accountRef: holding.accountRef,
          openedOn: holding.openedOn.toIso(),
          closedOn: Value(holding.closedOn?.toIso()),
          rateBp: Value(holding.rateBp),
          maturityDate: Value(holding.maturityDate?.toIso()),
          compounding: Value(holding.compounding?.wire),
          payout: Value(holding.payout?.wire),
        ),
      );
  return holding;
}

Future<Holding> _updateHolding(
  InvestmentRepository repo,
  Holding holding,
) async {
  final db = repo.database;
  final stored = await repo._requireHoldingRow(holding.id);
  if (stored.instrumentId != holding.instrumentId) {
    throw _refuse(InvestmentProblem.immutableField);
  }
  await _requireUniqueHolding(db, holding);
  await _checkSet(
    db,
    holding,
    txns: await _txnsOf(db, holding.id),
    valuations: await _valuationsOf(db, holding.id),
  );
  await _audit(repo, 'holding', holding.id, 'edit', stored.toJson());
  await (db.update(db.holdings)..where((t) => t.id.equals(holding.id))).write(
    HoldingsCompanion(
      accountRef: Value(holding.accountRef),
      openedOn: Value(holding.openedOn.toIso()),
      closedOn: Value(holding.closedOn?.toIso()),
      rateBp: Value(holding.rateBp),
      maturityDate: Value(holding.maturityDate?.toIso()),
      compounding: Value(holding.compounding?.wire),
      payout: Value(holding.payout?.wire),
    ),
  );
  return holding;
}

Future<void> _deleteHolding(InvestmentRepository repo, String id) async {
  final db = repo.database;
  final stored = await repo._requireHoldingRow(id);
  final txns =
      await (db.select(db.investmentTxns)
            ..where((t) => t.holdingId.equals(id))
            ..limit(1))
          .get();
  final valuations =
      await (db.select(db.valuations)
            ..where((t) => t.holdingId.equals(id))
            ..limit(1))
          .get();
  if (txns.isNotEmpty || valuations.isNotEmpty) {
    throw _refuse(InvestmentProblem.holdingHasRecords);
  }
  await _audit(repo, 'holding', id, 'delete', stored.toJson());
  await (db.delete(db.holdings)..where((t) => t.id.equals(id))).go();
}
