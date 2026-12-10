/// Phase E codes (database text values) and the shape rules that the schema
/// restore checks and the investment repository both reuse (D-055 c).
/// Pure Dart: no Flutter, Drift or I/O.
library;

import 'dart:collection';

import '../../../core/dates/local_date.dart';

/// Broad asset class of an instrument category.
enum AssetClass {
  equity('equity'),
  debt('debt'),
  hybrid('hybrid'),
  gold('gold'),
  realEstate('realEstate'),
  cash('cash'),
  other('other');

  const AssetClass(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static AssetClass fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown asset class.');
}

/// How a holding is valued.
enum ValuationMethod {
  nav('nav'),
  price('price'),
  manual('manual'),
  fdAccrual('fd_accrual'),
  principal('principal');

  const ValuationMethod(this.wire);

  /// Database text.
  final String wire;

  /// Units and prices are recorded only for these methods.
  bool get usesUnits => this == nav || this == price;

  /// Parses database text; throws [ArgumentError] when unknown.
  static ValuationMethod fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown valuation method.');
}

/// What a transaction type does to the unit balance.
enum UnitEffect { add, remove, none }

/// What a transaction type does to the user's cash.
enum CashEffect { outflow, inflow, none, optionalOutflow }

/// Investment transaction type with its unit and cash effects.
enum InvestmentTxnType {
  buy('buy', UnitEffect.add, CashEffect.outflow),
  sip('sip', UnitEffect.add, CashEffect.outflow),
  sell('sell', UnitEffect.remove, CashEffect.inflow),
  switchIn('switch_in', UnitEffect.add, CashEffect.outflow),
  switchOut('switch_out', UnitEffect.remove, CashEffect.inflow),
  dividendReinvest('dividend_reinvest', UnitEffect.add, CashEffect.none),
  dividendPayout('dividend_payout', UnitEffect.none, CashEffect.inflow),
  interest('interest', UnitEffect.none, CashEffect.inflow),
  maturity('maturity', UnitEffect.remove, CashEffect.inflow),
  charge('charge', UnitEffect.none, CashEffect.outflow),
  opening('opening', UnitEffect.add, CashEffect.optionalOutflow),
  adjustAdd('adjust_add', UnitEffect.add, CashEffect.none),
  adjustRemove('adjust_remove', UnitEffect.remove, CashEffect.none);

  const InvestmentTxnType(this.wire, this.units, this.cash);

  /// Database text.
  final String wire;

  /// Effect on the unit balance.
  final UnitEffect units;

  /// Effect on the user's cash.
  final CashEffect cash;

  /// +1, -1 or 0 from [units].
  int get unitSign => switch (units) {
    UnitEffect.add => 1,
    UnitEffect.remove => -1,
    UnitEffect.none => 0,
  };

  /// Parses database text; throws [ArgumentError] when unknown.
  static InvestmentTxnType fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown transaction type.');
}

/// Where an investment transaction came from.
enum TxnSource {
  manual('manual'),
  cas('cas');

  const TxnSource(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static TxnSource fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown transaction source.');
}

/// Fixed-deposit interest compounding.
enum Compounding {
  quarterly('quarterly'),
  none('none');

  const Compounding(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static Compounding fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown compounding.');
}

/// Whether fixed-deposit interest is kept (cumulative) or paid out.
enum FdPayout {
  cumulative('cumulative'),
  payout('payout');

  const FdPayout(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static FdPayout fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown payout.');
}

/// Kind of consolidated account statement.
enum CasType {
  rta('rta'),
  depository('depository');

  const CasType(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static CasType fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown CAS type.');
}

/// State of a CAS import batch.
enum CasBatchStatus {
  committed('committed'),
  undone('undone');

  const CasBatchStatus(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static CasBatchStatus fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown CAS batch status.');
}

/// Where a downloaded price came from (no `manual`, D-055 c).
enum PriceSource {
  amfi('amfi'),
  bse('bse'),
  nse('nse'),
  cas('cas');

  const PriceSource(this.wire);

  /// Database text.
  final String wire;

  /// Parses database text; throws [ArgumentError] when unknown.
  static PriceSource fromWire(String wire) =>
      _fromWire(values, wire, (v) => v.wire, 'Unknown price source.');
}

// The message is fixed: the input is never echoed (AGENTS.md §5).
T _fromWire<T>(
  List<T> values,
  String wire,
  String Function(T) wireOf,
  String message,
) {
  for (final value in values) {
    if (wireOf(value) == wire) return value;
  }
  throw ArgumentError(message);
}

/// Why a transaction may not be stored as given.
enum TxnShapeProblem {
  typeNotAllowed,
  unitsRequired,
  unitsNotAllowed,
  unitsNotPositive,
  priceNotAllowed,
  priceNotPositive,
  amountRequired,
  amountNotAllowed,
  amountNegative,
}

const Set<InvestmentTxnType> _unitOnlyTypes = {
  InvestmentTxnType.switchIn,
  InvestmentTxnType.switchOut,
  InvestmentTxnType.dividendReinvest,
  InvestmentTxnType.adjustAdd,
  InvestmentTxnType.adjustRemove,
};

/// Null when a transaction of [type] with these fields may be stored on a
/// holding valued by [method]; else the FIRST problem in the order below.
TxnShapeProblem? txnShapeProblem({
  required ValuationMethod method,
  required InvestmentTxnType type,
  int? unitsMicro,
  int? priceMicro,
  int? amountPaise,
}) {
  // 1. Unit-only types need a unit-valued holding.
  if (!method.usesUnits && _unitOnlyTypes.contains(type)) {
    return TxnShapeProblem.typeNotAllowed;
  }

  // 2. Units.
  if (method.usesUnits) {
    if (type.units != UnitEffect.none && unitsMicro == null) {
      return TxnShapeProblem.unitsRequired;
    }
    if (type.units == UnitEffect.none && unitsMicro != null) {
      return TxnShapeProblem.unitsNotAllowed;
    }
  } else if (unitsMicro != null) {
    return TxnShapeProblem.unitsNotAllowed;
  }
  if (unitsMicro != null && unitsMicro <= 0) {
    return TxnShapeProblem.unitsNotPositive;
  }

  // 3. Price: optional, but only next to units.
  if (priceMicro != null && unitsMicro == null) {
    return TxnShapeProblem.priceNotAllowed;
  }
  if (priceMicro != null && priceMicro <= 0) {
    return TxnShapeProblem.priceNotPositive;
  }

  // 4. Amount.
  switch (type.cash) {
    case CashEffect.outflow || CashEffect.inflow:
      if (amountPaise == null) return TxnShapeProblem.amountRequired;
    case CashEffect.none:
      if (amountPaise != null) return TxnShapeProblem.amountNotAllowed;
    case CashEffect.optionalOutflow:
      break;
  }
  if (amountPaise != null && amountPaise < 0) {
    return TxnShapeProblem.amountNegative;
  }
  return null;
}

/// Why fixed-deposit terms do not fit a holding.
enum HoldingTermsProblem {
  partialTerms,
  rateOutOfRange,
  termsRequired,
  cumulativeRequired,
  maturityRequired,
  payoutRequired,
  termsNotAllowed,
}

/// Null when these FD terms fit a holding valued by [method].
HoldingTermsProblem? holdingTermsProblem({
  required ValuationMethod method,
  int? rateBp,
  Compounding? compounding,
  FdPayout? payout,
  LocalDate? maturityDate,
}) {
  final anyTerms = rateBp != null || compounding != null || payout != null;
  final allTerms = rateBp != null && compounding != null && payout != null;
  if (anyTerms && !allTerms) return HoldingTermsProblem.partialTerms;
  if (rateBp != null && (rateBp < 1 || rateBp > 10000)) {
    return HoldingTermsProblem.rateOutOfRange;
  }
  switch (method) {
    case ValuationMethod.fdAccrual:
      if (!allTerms) return HoldingTermsProblem.termsRequired;
      if (payout != FdPayout.cumulative) {
        return HoldingTermsProblem.cumulativeRequired;
      }
      if (maturityDate == null) return HoldingTermsProblem.maturityRequired;
    case ValuationMethod.principal:
      if (allTerms && payout != FdPayout.payout) {
        return HoldingTermsProblem.payoutRequired;
      }
    case ValuationMethod.nav || ValuationMethod.price || ValuationMethod.manual:
      if (allTerms) return HoldingTermsProblem.termsNotAllowed;
  }
  return null;
}

/// One transaction's effect on units, for [firstNegativeUnitsDate].
typedef UnitMovement = ({
  LocalDate date,
  InvestmentTxnType type,
  int? unitsMicro,
});

/// The first date at whose END the running units of these movements are
/// below zero, or null. Input order does not matter; all movements on one
/// date apply together ("units on date d" = everything dated <= d).
LocalDate? firstNegativeUnitsDate(Iterable<UnitMovement> movements) {
  // Net change per date, summed exactly (BigInt never overflows).
  final byDate = SplayTreeMap<LocalDate, BigInt>();
  for (final m in movements) {
    final delta = BigInt.from(m.type.unitSign) * BigInt.from(m.unitsMicro ?? 0);
    byDate[m.date] = (byDate[m.date] ?? BigInt.zero) + delta;
  }
  var running = BigInt.zero;
  for (final entry in byDate.entries) {
    running += entry.value;
    if (running.isNegative) return entry.key;
  }
  return null;
}
