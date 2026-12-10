/// The pure CAS import plan (TASK-083 §4, §5; design §9.4, §9.5): per
/// scheme, blocked (with issues), nothing to do, or ready with the exact
/// rows to create. Pure Dart: no Flutter, Drift or I/O. TASK-084 loads the
/// snapshot, shows the plan and commits it.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import 'cas_gates.dart';
import 'cas_models.dart';
import 'holding_position.dart';
import 'holding_rules.dart';
import 'investment_codes.dart';
import 'investment_errors.dart';
import 'models.dart';

/// One stored holding with all its records (any source).
final class CasHoldingRecords {
  const CasHoldingRecords({
    required this.holding,
    required this.txns,
    required this.valuations,
  });

  final Holding holding;
  final List<InvestmentTxn> txns;
  final List<Valuation> valuations;
}

/// What the app stores now (default profile): every instrument (archived included) and every holding.
final class CasStoredState {
  const CasStoredState({
    required this.instruments,
    required this.holdings,
    required this.committedCasPeriodEnds,
  });

  final List<Instrument> instruments;
  final List<CasHoldingRecords> holdings;

  /// periodEnd of every committed CAS batch of the profile, by batch id. A batch id that is absent is not a committed batch and sets no bound.
  final Map<String, LocalDate> committedCasPeriodEnds;
}

/// Outcome of one scheme in a [CasPlan].
enum CasSchemeStatus { ready, nothingToDo, blocked }

/// A price the commit may cache with source `cas` (never replacing an existing row; TASK-084).
final class CasPricePoint {
  const CasPricePoint(this.date, this.price);

  final LocalDate date;
  final UnitPrice price;

  @override
  bool operator ==(Object other) =>
      other is CasPricePoint && other.date == date && other.price == price;

  @override
  int get hashCode => Object.hash(date, price);
}

/// The plan for one parsed scheme.
final class CasSchemePlan {
  CasSchemePlan({
    required this.folioIndex,
    required this.schemeIndex,
    required this.status,
    required List<CasIssue> issues,
    required this.folio,
    required this.isin,
    required this.schemeName,
    required this.openingUnits,
    required this.closingUnits,
    required this.instrumentId,
    required this.holdingId,
    required this.newHoldingOpenedOn,
    required List<PlannedCasTxn> toCreate,
    required this.duplicatesSkipped,
    required List<String> manualMatchIds,
    required List<CasPricePoint> prices,
  }) : issues = List.unmodifiable(issues),
       toCreate = List.unmodifiable(toCreate),
       manualMatchIds = List.unmodifiable(manualMatchIds),
       prices = List.unmodifiable(prices);

  /// Position in `ParsedCas.folios`.
  final int folioIndex;

  /// Position in `folio.schemes`.
  final int schemeIndex;
  final CasSchemeStatus status;

  /// Non-empty exactly when blocked.
  final List<CasIssue> issues;

  /// Trimmed folio text. Sensitive.
  final String folio;

  /// Trimmed, as validated (null when missing).
  final String? isin;

  /// Trimmed.
  final String schemeName;
  final Units openingUnits;
  final Units closingUnits;

  /// Stored instrument; null = none yet.
  final String? instrumentId;

  /// Stored holding; null = none yet.
  final String? holdingId;

  /// Set exactly when status == ready and holdingId == null.
  final LocalDate? newHoldingOpenedOn;

  /// Empty unless ready; derived opening first, then file order.
  final List<PlannedCasTxn> toCreate;
  final int duplicatesSkipped;

  /// Suggestions only (may be set on a blocked scheme).
  final List<String> manualMatchIds;

  /// Empty when blocked.
  final List<CasPricePoint> prices;

  // Status only: no folio, ISIN, name or figures (D-055 h).
  @override
  String toString() => 'CasSchemePlan(${status.name})';
}

/// The plan for a whole parsed CAS.
final class CasPlan {
  CasPlan({
    required this.periodStart,
    required this.periodEnd,
    required List<CasSchemePlan> schemes,
  }) : schemes = List.unmodifiable(schemes);

  final LocalDate periodStart;
  final LocalDate periodEnd;

  /// Folio order, then scheme order; one entry per parsed scheme.
  final List<CasSchemePlan> schemes;

  int get readyCount => _count(CasSchemeStatus.ready);
  int get nothingToDoCount => _count(CasSchemeStatus.nothingToDo);
  int get blockedCount => _count(CasSchemeStatus.blocked);

  int _count(CasSchemeStatus status) =>
      schemes.where((s) => s.status == status).length;

  /// Distinct ISINs of ready schemes with instrumentId == null, sorted ascending (each needs a category, TASK-084).
  List<String> get newInstrumentIsins {
    final isins = <String>{
      for (final s in schemes)
        if (s.status == CasSchemeStatus.ready && s.instrumentId == null)
          ?s.isin,
    }.toList();
    // Distinct strings: natural order is total.
    isins.sort();
    return isins;
  }

  /// Deterministic text used by TASK-084 to detect a stale review (ids and codes only, no names/folios/figures).
  String get signature => schemes
      .map(
        (s) => [
          s.folioIndex,
          s.schemeIndex,
          s.status.name,
          s.instrumentId ?? '-',
          s.holdingId ?? '-',
          s.toCreate.length,
          s.duplicatesSkipped,
          s.issues.map((i) => i.code.name).join(','),
        ].join(':'),
      )
      .join('|');
}

// Same shape as Instrument's ISIN check in models.dart (copied, not shared).
final RegExp _isinShape = RegExp(r'^[A-Z]{2}[A-Z0-9]{9}[0-9]$');

// Longest holding account reference, in runes (models.dart, TASK-069 §2).
const int _maxFolioRunes = 40;

const String _placeholderInstrumentId = 'cas-plan-instrument';
const String _placeholderCategoryId = 'cas-plan-category';
const String _placeholderHoldingId = 'cas-plan-holding';
const String _placeholderBatchId = 'cas-plan';

final LocalDate _earliestDate = LocalDate(1, 1, 1);

/// Plans the import of [cas] against [stored]. Pure; never throws for bad file content (that becomes issues).
CasPlan planCasImport(ParsedCas cas, CasStoredState stored) {
  // (folio, isin) occurrences across the whole file, for duplicateScheme.
  final keyCounts = <(String, String?), int>{};
  for (final f in cas.folios) {
    for (final s in f.schemes) {
      final key = (f.folio.trim(), s.isin?.trim());
      keyCounts[key] = (keyCounts[key] ?? 0) + 1;
    }
  }
  final plans = <CasSchemePlan>[];
  for (var fi = 0; fi < cas.folios.length; fi++) {
    final folio = cas.folios[fi];
    for (var si = 0; si < folio.schemes.length; si++) {
      plans.add(
        _SchemePlanner(
          cas: cas,
          stored: stored,
          folioIndex: fi,
          schemeIndex: si,
          folio: folio.folio.trim(),
          scheme: folio.schemes[si],
          keyCounts: keyCounts,
        ).plan(),
      );
    }
  }
  return CasPlan(
    periodStart: cas.periodStart,
    periodEnd: cas.periodEnd,
    schemes: plans,
  );
}

/// Plans one scheme, TASK-083 §5 steps 1–7; the first failing step blocks.
final class _SchemePlanner {
  _SchemePlanner({
    required this.cas,
    required this.stored,
    required this.folioIndex,
    required this.schemeIndex,
    required this.folio,
    required this.scheme,
    required this.keyCounts,
  }) : isin = scheme.isin?.trim(),
       name = scheme.name.trim();

  final ParsedCas cas;
  final CasStoredState stored;
  final int folioIndex;
  final int schemeIndex;
  final String folio;
  final ParsedCasScheme scheme;
  final Map<(String, String?), int> keyCounts;
  final String? isin;
  final String name;

  Instrument? _instrument;
  CasHoldingRecords? _records;
  List<String> _manualMatches = const [];

  CasSchemePlan plan() {
    // 1. Gate 1.
    final gate1 = checkSchemeInFile(cas, scheme);
    if (gate1.isNotEmpty) return _blocked(gate1);

    // 2. Mapping.
    final mapping = _map();
    if (mapping != null) return _blocked([mapping]);

    // 3. Rows.
    final fileRows = scheme.txns.map(PlannedCasTxn.fromParsed).toList();
    final storedTxns = _records?.txns ?? const <InvestmentTxn>[];
    final storedValuations = _records?.valuations ?? const <Valuation>[];
    final List<PlannedCasTxn> toCreate;
    var skipped = 0;
    LocalDate? newOpenedOn;
    // The file's opening balance is the balance at the END of this day.
    // At 0001-01-01 there is no earlier LocalDate (prior stored units are 0).
    final dayBefore = cas.periodStart == _earliestDate
        ? null
        : cas.periodStart.addDays(-1);
    if (_records == null) {
      if (scheme.openingUnits.isPositive) {
        if (dayBefore == null) {
          return _blocked([
            CasIssue(
              CasIssueCode.continuityGap,
              expectedUnits: scheme.openingUnits,
              foundUnits: Units.zero,
            ),
          ]);
        }
        // Dated periodStart − 1 (Lead ruling, Option A): unitsOn(dayBefore)
        // then equals the opening, so a re-import passes continuity.
        toCreate = [
          PlannedCasTxn(
            date: dayBefore,
            type: InvestmentTxnType.opening,
            units: scheme.openingUnits,
          ),
          ...fileRows,
        ];
        newOpenedOn = dayBefore;
      } else {
        toCreate = fileRows;
        newOpenedOn = fileRows
            .map((r) => r.date)
            .fold<LocalDate?>(
              null,
              (min, d) => min == null || d.isBefore(min) ? d : min,
            );
      }
    } else {
      final stored = dayBefore == null
          ? Units.zero
          : unitsOn(storedTxns, dayBefore);
      if (stored != scheme.openingUnits) {
        return _blocked([
          CasIssue(
            CasIssueCode.continuityGap,
            expectedUnits: scheme.openingUnits,
            foundUnits: stored,
          ),
        ]);
      }
      final split = skipStoredCasRows(fileRows, storedTxns);
      toCreate = split.fresh;
      skipped = split.skipped;
      _manualMatches = manualMatchIds(toCreate, storedTxns);
      final movesUnits = toCreate.any((r) => r.type.unitSign != 0);
      bool laterStored(bool Function(InvestmentTxn) test) =>
          movesUnits &&
          storedTxns.any((t) => t.date.isAfter(cas.periodEnd) && test(t));
      if (laterStored((t) => t.source == TxnSource.cas)) {
        return _blocked([const CasIssue(CasIssueCode.laterStatementExists)]);
      }
      if (laterStored((t) => t.type == InvestmentTxnType.opening)) {
        return _blocked([const CasIssue(CasIssueCode.laterOpeningExists)]);
      }
    }

    // 4. Closing.
    var projected = BigInt.from(unitsOn(storedTxns, cas.periodEnd).micro);
    for (final r in toCreate) {
      projected += BigInt.from(r.type.unitSign * (r.units?.micro ?? 0));
    }
    if (projected != BigInt.from(scheme.closingUnits.micro)) {
      return _blocked([
        CasIssue(
          CasIssueCode.closingMismatch,
          expectedUnits: scheme.closingUnits,
          foundUnits: _unitsOrNull(projected),
        ),
      ]);
    }

    // 5. Record rules on the projected set.
    final ruleIssue = _recordRuleIssue(
      toCreate,
      storedTxns,
      storedValuations,
      newOpenedOn ?? cas.periodStart,
    );
    if (ruleIssue != null) return _blocked([ruleIssue]);

    // 5b. Order (D-060 a): never commit under a later committed batch.
    if (_records != null &&
        toCreate.isNotEmpty &&
        _endsBeforeCommittedBatch(storedTxns)) {
      return _blocked([
        const CasIssue(CasIssueCode.periodEndBeforeCommittedBatch),
      ]);
    }

    // 6. Status; 7. prices.
    final ready = toCreate.isNotEmpty;
    return _result(
      ready ? CasSchemeStatus.ready : CasSchemeStatus.nothingToDo,
      opened: ready && _records == null ? newOpenedOn : null,
      toCreate: toCreate,
      skipped: skipped,
      prices: _prices(),
    );
  }

  /// Step 5b: a committed batch with a cas row on the holding ends after the file.
  bool _endsBeforeCommittedBatch(List<InvestmentTxn> storedTxns) {
    LocalDate? latest;
    for (final t in storedTxns) {
      if (t.source != TxnSource.cas) continue;
      final end = stored.committedCasPeriodEnds[t.casBatchId];
      if (end != null && (latest == null || end.isAfter(latest))) latest = end;
    }
    return latest != null && latest.isAfter(cas.periodEnd);
  }

  /// Step 2: the first mapping problem, or null. Sets [_instrument]/[_records].
  CasIssue? _map() {
    final isin = this.isin;
    if (isin == null || isin.isEmpty) {
      return const CasIssue(CasIssueCode.missingIsin);
    }
    if (!_isinShape.hasMatch(isin)) {
      return const CasIssue(CasIssueCode.invalidIsin);
    }
    if (folio.isEmpty || folio.runes.length > _maxFolioRunes) {
      return const CasIssue(CasIssueCode.invalidFolio);
    }
    if (name.isEmpty) return const CasIssue(CasIssueCode.blankSchemeName);
    if ((keyCounts[(folio, isin)] ?? 0) > 1) {
      return const CasIssue(CasIssueCode.duplicateScheme);
    }
    // ISIN first; never by name or by folio alone.
    final instrument = stored.instruments
        .where((i) => i.isin == isin)
        .firstOrNull;
    if (instrument == null) return null;
    _instrument = instrument;
    if (instrument.valuationMethod != ValuationMethod.nav) {
      return const CasIssue(CasIssueCode.instrumentNotNav);
    }
    final ofInstrument = stored.holdings
        .where((r) => r.holding.instrumentId == instrument.id)
        .toList();
    _records = ofInstrument
        .where((r) => r.holding.accountRef == folio)
        .firstOrNull;
    if (_records != null) return null;
    if (instrument.archived) {
      return const CasIssue(CasIssueCode.instrumentArchived);
    }
    if (ofInstrument.any((r) => r.holding.accountRef.isEmpty)) {
      return const CasIssue(CasIssueCode.blankFolioHoldingExists);
    }
    return null;
  }

  /// Step 5: checkHoldingRecords on stored + planned rows, as one issue or null.
  CasIssue? _recordRuleIssue(
    List<PlannedCasTxn> toCreate,
    List<InvestmentTxn> storedTxns,
    List<Valuation> storedValuations,
    LocalDate placeholderOpenedOn,
  ) {
    try {
      final instrument =
          _instrument ??
          Instrument(
            id: _placeholderInstrumentId,
            categoryId: _placeholderCategoryId,
            name: name,
            isin: isin,
            valuationMethod: ValuationMethod.nav,
          );
      final holding =
          _records?.holding ??
          Holding(
            id: _placeholderHoldingId,
            instrumentId: instrument.id,
            accountRef: folio,
            openedOn: placeholderOpenedOn,
          );
      final planned = [
        for (var i = 0; i < toCreate.length; i++)
          InvestmentTxn(
            id: 'cas-plan-$i',
            holdingId: holding.id,
            date: toCreate[i].date,
            type: toCreate[i].type,
            units: toCreate[i].units,
            price: toCreate[i].price,
            amount: toCreate[i].amount,
            source: TxnSource.cas,
            casBatchId: _placeholderBatchId,
          ),
      ];
      checkHoldingRecords(
        instrument: instrument,
        holding: holding,
        txns: [...storedTxns, ...planned],
        valuations: storedValuations,
      );
      return null;
    } on InvestmentException catch (e) {
      return CasIssue(
        CasIssueCode.recordRule,
        recordProblem: e.problem,
        shape: e.shape,
        date: e.date,
      );
    } on RangeError {
      // Units beyond 64 bits inside the record rules: block, never throw.
      return const CasIssue(CasIssueCode.recordRule);
    }
  }

  /// Step 7: (navDate, nav) first, then each file row's price; one per date.
  List<CasPricePoint> _prices() {
    final prices = <CasPricePoint>[];
    final dates = <LocalDate>{};
    final navDate = scheme.navDate;
    final nav = scheme.nav;
    if (navDate != null && nav != null) {
      prices.add(CasPricePoint(navDate, nav));
      dates.add(navDate);
    }
    for (final row in scheme.txns) {
      final price = row.price;
      if (price != null && dates.add(row.date)) {
        prices.add(CasPricePoint(row.date, price));
      }
    }
    return prices;
  }

  CasSchemePlan _blocked(List<CasIssue> issues) =>
      _result(CasSchemeStatus.blocked, issues: issues);

  CasSchemePlan _result(
    CasSchemeStatus status, {
    List<CasIssue> issues = const [],
    LocalDate? opened,
    List<PlannedCasTxn> toCreate = const [],
    int skipped = 0,
    List<CasPricePoint> prices = const [],
  }) => CasSchemePlan(
    folioIndex: folioIndex,
    schemeIndex: schemeIndex,
    status: status,
    issues: issues,
    folio: folio,
    isin: (isin?.isEmpty ?? true) ? null : isin,
    schemeName: name,
    openingUnits: scheme.openingUnits,
    closingUnits: scheme.closingUnits,
    instrumentId: _instrument?.id,
    holdingId: _records?.holding.id,
    newHoldingOpenedOn: opened,
    toCreate: toCreate,
    duplicatesSkipped: skipped,
    manualMatchIds: _manualMatches,
    prices: prices,
  );
}

final BigInt _minimum = -(BigInt.one << 63);
final BigInt _maximum = (BigInt.one << 63) - BigInt.one;

Units? _unitsOrNull(BigInt value) =>
    value >= _minimum && value <= _maximum ? Units(value.toInt()) : null;
