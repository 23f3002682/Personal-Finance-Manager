/// CAS import issues, Gate 1 (inside the file), occurrence-counted
/// fingerprints and manual-match suggestions (TASK-083 §2, §3, §3b; design
/// §9.3, §9.5). Pure Dart: no Flutter, Drift or I/O.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import 'cas_models.dart';
import 'investment_codes.dart';
import 'investment_errors.dart';
import 'models.dart';

/// Why a CAS scheme is blocked.
enum CasIssueCode {
  // Gate 1 (inside the file)
  parserIssue,
  negativeBalance,
  typeNotAllowed,
  rowShape,
  dateOutsidePeriod,
  amountMismatch,
  runningBalanceMismatch,
  unitsDoNotReconcile,
  valuationIncomplete,
  invalidNav,
  navDateAfterPeriod,
  valuationMismatch,
  // Mapping
  missingIsin,
  invalidIsin,
  invalidFolio,
  blankSchemeName,
  duplicateScheme,
  instrumentNotNav,
  instrumentArchived,
  blankFolioHoldingExists,
  // Gate 2 (continuity with stored records)
  continuityGap,
  laterStatementExists,
  laterOpeningExists,
  closingMismatch,
  recordRule,
  // Gate 2 order (D-060 a): a committed batch on the holding ends later
  periodEndBeforeCommittedBatch,
}

/// Why a scheme is blocked. Figures are for the review screen only; toString prints codes only.
final class CasIssue {
  const CasIssue(
    this.code, {
    this.parseProblem,
    this.shape,
    this.recordProblem,
    this.sourceLine,
    this.date,
    this.expectedUnits,
    this.foundUnits,
    this.expectedAmount,
    this.foundAmount,
  });

  final CasIssueCode code;
  final CasParseProblem? parseProblem;
  final TxnShapeProblem? shape;
  final InvestmentProblem? recordProblem;
  final int? sourceLine;
  final LocalDate? date;
  final Units? expectedUnits;
  final Units? foundUnits;
  final Money? expectedAmount;
  final Money? foundAmount;

  @override
  bool operator ==(Object other) =>
      other is CasIssue &&
      other.code == code &&
      other.parseProblem == parseProblem &&
      other.shape == shape &&
      other.recordProblem == recordProblem &&
      other.sourceLine == sourceLine &&
      other.date == date &&
      other.expectedUnits == expectedUnits &&
      other.foundUnits == foundUnits &&
      other.expectedAmount == expectedAmount &&
      other.foundAmount == foundAmount;

  @override
  int get hashCode => Object.hash(
    code,
    parseProblem,
    shape,
    recordProblem,
    sourceLine,
    date,
    expectedUnits,
    foundUnits,
    expectedAmount,
    foundAmount,
  );

  // Codes only: never figures, lines or dates (D-055 h).
  @override
  String toString() {
    final sub = parseProblem?.name ?? shape?.name ?? recordProblem?.name;
    return sub == null
        ? 'CasIssue(${code.name})'
        : 'CasIssue(${code.name}, $sub)';
  }
}

/// Types a CAS file row may carry (opening / adjust / interest / maturity never come from the file).
const Set<InvestmentTxnType> casFileTxnTypes = {
  InvestmentTxnType.buy,
  InvestmentTxnType.sip,
  InvestmentTxnType.sell,
  InvestmentTxnType.switchIn,
  InvestmentTxnType.switchOut,
  InvestmentTxnType.dividendReinvest,
  InvestmentTxnType.dividendPayout,
  InvestmentTxnType.charge,
};

final BigInt _minimum = -(BigInt.one << 63);
final BigInt _maximum = (BigInt.one << 63) - BigInt.one;

/// [value] as [Units], or null when it does not fit 64 bits.
Units? _unitsOrNull(BigInt value) =>
    value >= _minimum && value <= _maximum ? Units(value.toInt()) : null;

BigInt _signedMicro(InvestmentTxnType type, Units? units) =>
    BigInt.from(type.unitSign) * BigInt.from(units?.micro ?? 0);

// Registrar rounding: units are printed to 3 places (0.0005 units = 500 micro).
const Units _halfThousandthUnit = Units(500);
const Money _onePaisa = Money(1);
const Money _valuationTolerance = Money(100);

/// Gate 1 (design §9.3): every problem of [scheme] inside [cas], in the
/// TASK-083 §3 order. Empty = passes. Never throws for bad content.
List<CasIssue> checkSchemeInFile(ParsedCas cas, ParsedCasScheme scheme) {
  final issues = <CasIssue>[];

  // 1. Parser findings.
  for (final p in scheme.issues) {
    issues.add(
      CasIssue(
        CasIssueCode.parserIssue,
        parseProblem: p.problem,
        sourceLine: p.sourceLine,
      ),
    );
  }

  // 2. Opening and closing balances.
  for (final balance in [scheme.openingUnits, scheme.closingUnits]) {
    if (balance.isNegative) {
      issues.add(CasIssue(CasIssueCode.negativeBalance, foundUnits: balance));
    }
  }

  // 3. Each row.
  for (final row in scheme.txns) {
    _checkRow(cas, row, issues);
  }

  // 4. Running balance: only the first mismatching printed balance.
  var running = BigInt.from(scheme.openingUnits.micro);
  var runningReported = false;
  for (final row in scheme.txns) {
    running += _signedMicro(row.type, row.units);
    final printed = row.balanceAfter;
    if (!runningReported &&
        printed != null &&
        BigInt.from(printed.micro) != running) {
      issues.add(
        CasIssue(
          CasIssueCode.runningBalanceMismatch,
          sourceLine: row.sourceLine,
          expectedUnits: printed,
          foundUnits: _unitsOrNull(running),
        ),
      );
      runningReported = true;
    }
  }

  // 5. Opening + Σ signed units = closing, exact.
  if (running != BigInt.from(scheme.closingUnits.micro)) {
    issues.add(
      CasIssue(
        CasIssueCode.unitsDoNotReconcile,
        expectedUnits: scheme.closingUnits,
        foundUnits: _unitsOrNull(running),
      ),
    );
  }

  // 6. NAV and valuation.
  _checkValuation(cas, scheme, issues);
  return issues;
}

void _checkRow(ParsedCas cas, ParsedCasTxn row, List<CasIssue> issues) {
  if (!casFileTxnTypes.contains(row.type)) {
    issues.add(
      CasIssue(CasIssueCode.typeNotAllowed, sourceLine: row.sourceLine),
    );
    return;
  }
  final shape = txnShapeProblem(
    method: ValuationMethod.nav,
    type: row.type,
    unitsMicro: row.units?.micro,
    priceMicro: row.price?.micro,
    amountPaise: row.amount?.paise,
  );
  if (shape != null) {
    issues.add(
      CasIssue(CasIssueCode.rowShape, shape: shape, sourceLine: row.sourceLine),
    );
  }
  if (row.date.isBefore(cas.periodStart) || row.date.isAfter(cas.periodEnd)) {
    issues.add(
      CasIssue(CasIssueCode.dateOutsidePeriod, sourceLine: row.sourceLine),
    );
  }
  final units = row.units;
  final price = row.price;
  final amount = row.amount;
  if (shape != null || units == null || price == null || amount == null) {
    return;
  }
  final Money computed;
  final Money tolerance;
  try {
    computed = valueOf(units, price);
    tolerance = valueOf(_halfThousandthUnit, price) + _onePaisa;
  } on RangeError {
    issues.add(
      CasIssue(
        CasIssueCode.amountMismatch,
        sourceLine: row.sourceLine,
        foundAmount: amount,
      ),
    );
    return;
  }
  if (_absDifference(amount, computed) > BigInt.from(tolerance.paise)) {
    issues.add(
      CasIssue(
        CasIssueCode.amountMismatch,
        sourceLine: row.sourceLine,
        expectedAmount: computed,
        foundAmount: amount,
      ),
    );
  }
}

void _checkValuation(
  ParsedCas cas,
  ParsedCasScheme scheme,
  List<CasIssue> issues,
) {
  final nav = scheme.nav;
  final navDate = scheme.navDate;
  final valuation = scheme.valuation;
  if ((nav == null) != (navDate == null) ||
      (valuation != null && nav == null)) {
    issues.add(const CasIssue(CasIssueCode.valuationIncomplete));
    return;
  }
  if (nav == null) return;
  if (nav.micro <= 0) {
    issues.add(const CasIssue(CasIssueCode.invalidNav));
    return;
  }
  if (navDate != null && navDate.isAfter(cas.periodEnd)) {
    issues.add(const CasIssue(CasIssueCode.navDateAfterPeriod));
  }
  if (valuation == null) return;
  final Money computed;
  try {
    computed = valueOf(scheme.closingUnits, nav);
  } on RangeError {
    issues.add(
      CasIssue(CasIssueCode.valuationMismatch, foundAmount: valuation),
    );
    return;
  }
  if (_absDifference(valuation, computed) >
      BigInt.from(_valuationTolerance.paise)) {
    issues.add(
      CasIssue(
        CasIssueCode.valuationMismatch,
        expectedAmount: computed,
        foundAmount: valuation,
      ),
    );
  }
}

BigInt _absDifference(Money a, Money b) =>
    (BigInt.from(a.paise) - BigInt.from(b.paise)).abs();

/// A row the plan will create. [sourceLine]/[rawText] are null exactly for the derived opening row.
final class PlannedCasTxn {
  const PlannedCasTxn({
    required this.date,
    required this.type,
    this.units,
    this.price,
    this.amount,
    this.sourceLine,
    this.rawText,
  });

  /// Copies every field of [row] except `balanceAfter`.
  factory PlannedCasTxn.fromParsed(ParsedCasTxn row) => PlannedCasTxn(
    date: row.date,
    type: row.type,
    units: row.units,
    price: row.price,
    amount: row.amount,
    sourceLine: row.sourceLine,
    rawText: row.rawText,
  );

  final LocalDate date;
  final InvestmentTxnType type;
  final Units? units;
  final UnitPrice? price;
  final Money? amount;
  final int? sourceLine;

  /// Sensitive evidence text; never in toString.
  final String? rawText;

  /// True for the `opening` row the plan derives from the file's opening units.
  bool get isDerivedOpening => sourceLine == null;
}

typedef _Fingerprint = (LocalDate, InvestmentTxnType, int?, int?, int?);

_Fingerprint _fingerprintOfPlanned(PlannedCasTxn r) =>
    (r.date, r.type, r.units?.micro, r.price?.micro, r.amount?.paise);

_Fingerprint _fingerprintOfStored(InvestmentTxn t) =>
    (t.date, t.type, t.units?.micro, t.price?.micro, t.amount?.paise);

/// Design §9.5. Drops the file rows already stored as `cas` rows of the same holding.
///
/// Occurrence-counted: for a tuple stored d times, the first d file
/// occurrences (file order) are skipped; the rest keep file order.
({List<PlannedCasTxn> fresh, int skipped}) skipStoredCasRows(
  List<PlannedCasTxn> rows,
  Iterable<InvestmentTxn> stored,
) {
  final storedCount = <_Fingerprint, int>{};
  for (final t in stored) {
    if (t.source != TxnSource.cas) continue;
    final key = _fingerprintOfStored(t);
    storedCount[key] = (storedCount[key] ?? 0) + 1;
  }
  final fresh = <PlannedCasTxn>[];
  var skipped = 0;
  for (final row in rows) {
    final key = _fingerprintOfPlanned(row);
    final remaining = storedCount[key] ?? 0;
    if (remaining > 0) {
      storedCount[key] = remaining - 1;
      skipped++;
    } else {
      fresh.add(row);
    }
  }
  return (fresh: fresh, skipped: skipped);
}

typedef _MatchKey = (LocalDate, InvestmentTxnType, int?);

/// Design §9.5 last sentence: manual rows that look like a CAS row. Suggestions only.
///
/// Key = (date, type, amount). Per key, file rows (file order) pair one-to-one
/// with manual rows sorted by id; the paired ids come back in file-row order.
List<String> manualMatchIds(
  List<PlannedCasTxn> rows,
  Iterable<InvestmentTxn> stored,
) {
  final manualByKey = <_MatchKey, List<String>>{};
  for (final t in stored) {
    if (t.source != TxnSource.manual) continue;
    (manualByKey[(t.date, t.type, t.amount?.paise)] ??= []).add(t.id);
  }
  // Ids are unique per table, so sorting by id alone is a total order.
  for (final ids in manualByKey.values) {
    ids.sort();
  }
  final used = <_MatchKey, int>{};
  final matched = <String>[];
  for (final row in rows) {
    if (row.isDerivedOpening) continue;
    final key = (row.date, row.type, row.amount?.paise);
    final ids = manualByKey[key];
    if (ids == null) continue;
    final next = used[key] ?? 0;
    if (next < ids.length) {
      matched.add(ids[next]);
      used[key] = next + 1;
    }
  }
  return matched;
}
