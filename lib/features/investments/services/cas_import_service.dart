import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import '../data/cas_batch_repository.dart';
import '../data/investment_repository.dart';
import '../data/price_repository.dart';
import '../domain/cas_evidence.dart';
import '../domain/cas_import_errors.dart';
import '../domain/cas_models.dart';
import '../domain/cas_plan.dart';
import '../domain/holding_position.dart';
import '../domain/holding_rules.dart';
import '../domain/investment_codes.dart';
import '../domain/investment_errors.dart';

part 'cas_import_service_undo.dart';

/// What the user reviews before a CAS commit: the plan against the stored records (TASK-084 §5).
final class CasReview {
  const CasReview._({
    required this.cas,
    required this.fileHash,
    required this.alreadyImported,
    required this.plan,
  });

  final ParsedCas cas;

  /// 64 lower-case hex characters. Sensitive enough to stay out of logs.
  final String fileHash;

  /// True when a committed batch already has [fileHash].
  final bool alreadyImported;
  final CasPlan plan;
}

/// Counts of one committed CAS batch.
final class CasCommitResult {
  const CasCommitResult({
    required this.batchId,
    required this.schemesCommitted,
    required this.schemesBlocked,
    required this.txnsCreated,
    required this.instrumentsCreated,
    required this.holdingsCreated,
    required this.pricesInserted,
  });

  final String batchId;
  final int schemesCommitted;
  final int schemesBlocked;
  final int txnsCreated;
  final int instrumentsCreated;
  final int holdingsCreated;
  final int pricesInserted;
}

final RegExp _fileHashShape = RegExp(r'^[0-9a-f]{64}$');

/// Reviews, commits and undoes CAMS/KFintech CAS imports (design §9.4–§9.6).
///
/// Every commit and every undo is one `database.transaction`; the repository
/// calls nest inside it, so any failure leaves no partial data.
final class CasImportService {
  /// All three must share one AppDatabase instance, else ArgumentError (constructor stores arguments only).
  CasImportService({
    required InvestmentRepository investments,
    required PriceRepository prices,
    required CasBatchRepository batches,
  }) : _investments = investments,
       _prices = prices,
       _batches = batches {
    if (!identical(prices.database, investments.database) ||
        !identical(batches.database, investments.database)) {
      throw ArgumentError('Repositories must share one database.');
    }
  }

  final InvestmentRepository _investments;
  final PriceRepository _prices;
  final CasBatchRepository _batches;

  AppDatabase get _db => _investments.database;

  /// Plans [cas] against the stored records; writes nothing. [fileHash] must be 64 lower-case hex characters.
  Future<CasReview> review(ParsedCas cas, {required String fileHash}) async {
    if (!_fileHashShape.hasMatch(fileHash)) {
      throw ArgumentError('Invalid file hash.');
    }
    return _db.transaction(() async {
      final plan = planCasImport(cas, await _snapshot());
      return CasReview._(
        cas: cas,
        fileHash: fileHash,
        alreadyImported: await _batches.hasCommitted(fileHash),
        plan: plan,
      );
    });
  }

  /// Commits every ready scheme of [review] in one transaction (TASK-084 §6). Refusals are [CasImportException]s.
  ///
  /// [categoryIdByIsin] must name a category for every ISIN in
  /// `plan.newInstrumentIsins` (the app never guesses an asset class).
  Future<CasCommitResult> commit(
    CasReview review, {
    Map<String, String> categoryIdByIsin = const {},
  }) => _db.transaction(() async {
    // 1–4. Checks before any write.
    if (await _batches.hasCommitted(review.fileHash)) {
      throw const CasImportException(CasImportProblem.alreadyImported);
    }
    final plan = planCasImport(review.cas, await _snapshot());
    if (plan.signature != review.plan.signature) {
      throw const CasImportException(CasImportProblem.reviewStale);
    }
    if (plan.readyCount == 0) {
      throw const CasImportException(CasImportProblem.nothingToCommit);
    }
    if (!plan.newInstrumentIsins.every(categoryIdByIsin.containsKey)) {
      throw const CasImportException(CasImportProblem.categoryRequired);
    }

    // 5. The batch.
    final batchId = await _batches.insertBatch(
      fileHash: review.fileHash,
      casType: CasType.rta,
      periodStart: plan.periodStart,
      periodEnd: plan.periodEnd,
    );

    // 6. Instruments, holdings and rows of every ready scheme.
    final instrumentByIsin = <String, String>{};
    final createdInstrumentIds = <String>[];
    final createdHoldingIds = <String>[];
    final committed = <({String holdingId, Units closing})>[];
    var txnsCreated = 0;
    for (final scheme in plan.schemes) {
      if (scheme.status != CasSchemeStatus.ready) continue;
      // Ready schemes always carry a validated ISIN (TASK-083 mapping).
      final isin = scheme.isin!;
      var instrumentId = scheme.instrumentId ?? instrumentByIsin[isin];
      if (instrumentId == null) {
        final instrument = await _investments.createInstrument(
          categoryId: categoryIdByIsin[isin]!,
          name: scheme.schemeName,
          isin: isin,
          valuationMethod: ValuationMethod.nav,
        );
        instrumentId = instrument.id;
        instrumentByIsin[isin] = instrumentId;
        createdInstrumentIds.add(instrumentId);
      }
      var holdingId = scheme.holdingId;
      if (holdingId == null) {
        final holding = await _investments.createHolding(
          instrumentId: instrumentId,
          accountRef: scheme.folio,
          openedOn: scheme.newHoldingOpenedOn!,
        );
        holdingId = holding.id;
        createdHoldingIds.add(holdingId);
      }
      final ids = await _batches.insertCasTxns(
        batchId: batchId,
        holdingId: holdingId,
        rows: scheme.toCreate,
      );
      txnsCreated += ids.length;
      committed.add((holdingId: holdingId, closing: scheme.closingUnits));
    }

    // 7. CAS prices: never replace a stored row.
    final insertedPrices = <({String instrumentId, LocalDate date})>[];
    for (final scheme in plan.schemes) {
      if (scheme.status == CasSchemeStatus.blocked) continue;
      final isin = scheme.isin;
      final instrumentId =
          scheme.instrumentId ?? (isin == null ? null : instrumentByIsin[isin]);
      if (instrumentId == null) continue;
      for (final point in scheme.prices) {
        final inserted = await _prices.insertCasPriceIfAbsent(
          instrumentId: instrumentId,
          date: point.date,
          price: point.price,
        );
        if (inserted) {
          insertedPrices.add((instrumentId: instrumentId, date: point.date));
        }
      }
    }

    // 8. Post-condition (design §9.6) on what the database now holds.
    for (final c in committed) {
      await _requirePostCondition(c.holdingId, c.closing, plan.periodEnd);
    }

    // 9. Evidence: counts, indexes, codes and internal ids only.
    final cas = review.cas;
    var ignoredLines = cas.ignoredLines;
    for (final folio in cas.folios) {
      for (final scheme in folio.schemes) {
        ignoredLines += scheme.ignoredLines;
      }
    }
    final evidence = CasBatchEvidence(
      parserVersion: cas.parserVersion,
      ready: plan.readyCount,
      nothingToDo: plan.nothingToDoCount,
      blocked: plan.blockedCount,
      blockedSchemes: [
        for (final s in plan.schemes)
          if (s.status == CasSchemeStatus.blocked)
            (
              folio: s.folioIndex,
              scheme: s.schemeIndex,
              issue: s.issues.first.code.name,
            ),
      ],
      txnsCreated: txnsCreated,
      duplicatesSkipped: plan.schemes.fold(
        0,
        (sum, s) => sum + s.duplicatesSkipped,
      ),
      ignoredLines: ignoredLines,
      createdInstrumentIds: createdInstrumentIds,
      createdHoldingIds: createdHoldingIds,
      insertedPrices: insertedPrices,
    );
    await _batches.updateEvidence(batchId, evidence.toJsonString());

    // 10.
    return CasCommitResult(
      batchId: batchId,
      schemesCommitted: plan.readyCount,
      schemesBlocked: plan.blockedCount,
      txnsCreated: txnsCreated,
      instrumentsCreated: createdInstrumentIds.length,
      holdingsCreated: createdHoldingIds.length,
      pricesInserted: insertedPrices.length,
    );
  });

  /// Undoes a committed batch exactly (TASK-084 §7), in one transaction. Refusals are [CasImportException]s.
  Future<void> undo(String batchId) =>
      _db.transaction(() => _undo(this, batchId));

  /// Every instrument (archived included) and every holding with all its records.
  Future<CasStoredState> _snapshot() async {
    final holdings = <CasHoldingRecords>[];
    for (final holding in await _investments.holdings()) {
      holdings.add(
        CasHoldingRecords(
          holding: holding,
          txns: await _investments.transactions(holding.id),
          valuations: await _investments.valuations(holding.id),
        ),
      );
    }
    final batches = await _batches.batches();
    return CasStoredState(
      instruments: await _investments.instruments(),
      holdings: holdings,
      committedCasPeriodEnds: {
        for (final b in batches)
          if (b.status == CasBatchStatus.committed) b.id: b.periodEnd,
      },
    );
  }

  /// Stored units at [periodEnd] equal [closing] and the stored set passes the record rules.
  Future<void> _requirePostCondition(
    String holdingId,
    Units closing,
    LocalDate periodEnd,
  ) async {
    const failed = CasImportException(CasImportProblem.postConditionFailed);
    final holding = await _investments.holding(holdingId);
    if (holding == null) throw failed;
    final instrument = await _investments.instrument(holding.instrumentId);
    if (instrument == null) throw failed;
    final txns = await _investments.transactions(holdingId);
    final valuations = await _investments.valuations(holdingId);
    try {
      if (unitsOn(txns, periodEnd) != closing) throw failed;
      checkHoldingRecords(
        instrument: instrument,
        holding: holding,
        txns: txns,
        valuations: valuations,
      );
    } on InvestmentException {
      throw failed;
    } on RangeError {
      throw failed;
    }
  }
}
