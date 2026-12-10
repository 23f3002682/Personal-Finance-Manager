/// Derived position of one holding (design §4.2): units, dated cash flows,
/// net invested and cost completeness. All integer; pure Dart.
library;

import 'dart:collection';

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import 'investment_codes.dart';
import 'models.dart';

/// Units held at the end of [date]: Σ unitSign × units of [txns] dated ≤ [date]
/// (missing units count as 0). May be negative only for invalid data.
Units unitsOn(Iterable<InvestmentTxn> txns, LocalDate date) =>
    txns.where((t) => !t.date.isAfter(date)).map(_unitDelta).total;

Units _unitDelta(InvestmentTxn t) {
  final units = t.units ?? Units.zero;
  return switch (t.type.units) {
    UnitEffect.add => units,
    UnitEffect.remove => -units,
    UnitEffect.none => Units.zero,
  };
}

/// One net cash flow on a date, investor view: money paid in is negative, money received positive.
final class CashFlow {
  const CashFlow(this.date, this.amount);

  final LocalDate date;
  final Money amount;

  @override
  bool operator ==(Object other) =>
      other is CashFlow && other.date == date && other.amount == amount;

  @override
  int get hashCode => Object.hash(date, amount);

  // Test diagnostics only; no names or references.
  @override
  String toString() => 'CashFlow($date, ${amount.paise})';
}

/// Net cash flow per date, ascending, for [txns] dated ≤ [onOrBefore] (all when null).
///
/// outflow types: −amount; inflow types: +amount; optionalOutflow (`opening`):
/// −amount when the amount is set, nothing when NULL; `none` types: nothing.
/// Same-date flows are summed; a date whose sum is exactly zero is omitted.
/// An outflow/inflow type with a NULL amount throws
/// StateError('Transaction without amount.').
List<CashFlow> cashFlows(
  Iterable<InvestmentTxn> txns, {
  LocalDate? onOrBefore,
}) {
  final byDate = SplayTreeMap<LocalDate, List<Money>>();
  for (final t in txns) {
    if (onOrBefore != null && t.date.isAfter(onOrBefore)) continue;
    final flow = _flowOf(t);
    if (flow == null) continue;
    (byDate[t.date] ??= []).add(flow);
  }
  return [
    for (final entry in byDate.entries)
      if (entry.value.total case final sum when !sum.isZero)
        CashFlow(entry.key, sum),
  ];
}

/// The signed flow of one transaction, or null when it moves no cash.
Money? _flowOf(InvestmentTxn t) {
  final amount = t.amount;
  switch (t.type.cash) {
    case CashEffect.outflow:
      return -_required(amount);
    case CashEffect.inflow:
      return _required(amount);
    case CashEffect.optionalOutflow:
      // NULL is "unknown", not zero: no flow (isCostComplete reports it).
      return amount == null ? null : -amount;
    case CashEffect.none:
      return null;
  }
}

Money _required(Money? amount) {
  if (amount == null) throw StateError('Transaction without amount.');
  return amount;
}

/// Σ money paid in − Σ money received (= −Σ cashFlows). Positive when more went in.
/// Callers must check [isCostComplete] before presenting it as "invested".
Money netInvested(Iterable<InvestmentTxn> txns, {LocalDate? onOrBefore}) =>
    -cashFlows(txns, onOrBefore: onOrBefore).map((f) => f.amount).total;

/// False when any transaction is an `opening` with a NULL amount or an `adjust_add` (design §4.2).
/// An empty list is complete.
bool isCostComplete(Iterable<InvestmentTxn> txns) => !txns.any(
  (t) =>
      (t.type == InvestmentTxnType.opening && t.amount == null) ||
      t.type == InvestmentTxnType.adjustAdd,
);
