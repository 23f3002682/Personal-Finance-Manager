part of 'cas_import_service.dart';

// Body of CasImportService.undo (TASK-084 §7). Runs inside the one
// `database.transaction` that [CasImportService.undo] opens.

Future<void> _undo(CasImportService service, String batchId) async {
  final investments = service._investments;
  final batches = service._batches;

  // 1.
  final batch = await batches.batch(batchId);
  if (batch == null) {
    throw const CasImportException(CasImportProblem.notFound);
  }
  if (batch.status == CasBatchStatus.undone) {
    throw const CasImportException(CasImportProblem.alreadyUndone);
  }

  // 2. Distinct holdings, sorted by id (ids are unique: a total order).
  final txns = await batches.txnsOfBatch(batchId);
  final holdingIds = {for (final t in txns) t.holdingId}.toList()..sort();

  // 3. "Undo the later import first" (design §9.6, CAS-1).
  if (await batches.hasDependentLaterBatch(
    holdingIds: holdingIds.toSet(),
    batch: batch,
  )) {
    throw const CasImportException(CasImportProblem.laterBatchDepends);
  }

  // 4. What stays must still pass the record rules.
  for (final holdingId in holdingIds) {
    await _requireValidWithout(investments, holdingId, batchId);
  }

  // 5. The ledger entries stay as they are (design §11).
  await batches.clearLedgerLinks(batchId);
  await batches.deleteBatchTxns(batchId);

  // 6. Never delete anything that can't be proven to be this batch's.
  final evidence = CasBatchEvidence.tryParse(batch.evidenceJson);
  if (evidence != null) {
    // 7. Created holdings the user has not added records to.
    for (final id in evidence.createdHoldingIds) {
      if (await investments.holding(id) == null) continue;
      if ((await investments.transactions(id)).isNotEmpty ||
          (await investments.valuations(id)).isNotEmpty) {
        continue;
      }
      await investments.deleteHolding(id);
    }
    // 8. Created instruments no holding uses (their prices go by cascade).
    for (final id in evidence.createdInstrumentIds) {
      if (await investments.instrument(id) == null) continue;
      if (await investments.instrumentHasAnyHolding(id)) continue;
      await investments.deleteInstrument(id);
    }
    // 9. Inserted prices that are still `cas`.
    for (final price in evidence.insertedPrices) {
      await service._prices.deleteCasPrice(price.instrumentId, price.date);
    }
  }

  // 10.
  await batches.markUndone(batchId);
}

/// The holding's records without [batchId]'s rows pass the record rules, else undoBreaksRecords.
Future<void> _requireValidWithout(
  InvestmentRepository investments,
  String holdingId,
  String batchId,
) async {
  final holding = await investments.holding(holdingId);
  final instrument = holding == null
      ? null
      : await investments.instrument(holding.instrumentId);
  // Unreachable: investment_txns.holding_id and holdings.instrument_id are foreign keys.
  if (holding == null || instrument == null) {
    throw StateError('CAS batch holding not found.');
  }
  final remaining = (await investments.transactions(holdingId))
      .where((t) => t.casBatchId != batchId);
  try {
    checkHoldingRecords(
      instrument: instrument,
      holding: holding,
      txns: remaining,
      valuations: await investments.valuations(holdingId),
    );
  } on InvestmentException catch (e) {
    throw CasImportException(
      CasImportProblem.undoBreaksRecords,
      recordProblem: e.problem,
    );
  }
}
