/// Value of one holding on one date, per valuation method (design §6,
/// D-055 a/c/i/j). Unknown is null, never zero. Pure Dart, integer only.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import 'fd_accrual.dart';
import 'holding_position.dart';
import 'investment_codes.dart';
import 'investment_constants.dart';
import 'models.dart';

/// How a [HoldingValue] was obtained.
enum ValueBasis {
  nav,
  price,
  manual,
  accrual,
  principal,
  lastTransaction,
  unknown,
  notHeld,
}

/// The value of one holding on one date (design §6). [value] null means unknown: never zero by default.
final class HoldingValue {
  const HoldingValue({
    required this.value,
    required this.asOf,
    required this.basis,
    this.stale = false,
    this.estimate = false,
    this.pastMaturity = false,
  });

  final Money? value;
  final LocalDate? asOf;
  final ValueBasis basis;
  final bool stale;
  final bool estimate;

  /// Maturity date passed and no `maturity` transaction yet ("record the payout" / "agreement renews").
  final bool pastMaturity;
}

/// A stored price: instrument, date, price.
final class PricePoint {
  const PricePoint({
    required this.instrumentId,
    required this.date,
    required this.price,
  });

  final String instrumentId;
  final LocalDate date;
  final UnitPrice price;
}

const HoldingValue _unknown = HoldingValue(
  value: null,
  asOf: null,
  basis: ValueBasis.unknown,
);

/// Pure valuation of [holding] (of [instrument]) at the end of [date].
/// [price] is the latest stored price of the instrument on or before [date] (null when none).
HoldingValue valueOn({
  required LocalDate date,
  required Instrument instrument,
  required Holding holding,
  required Iterable<InvestmentTxn> txns,
  required Iterable<Valuation> valuations,
  PricePoint? price,
}) {
  if (price != null && price.instrumentId != instrument.id) {
    throw ArgumentError('Price is for another instrument.');
  }
  if (price != null && price.date.isAfter(date)) {
    throw ArgumentError('Price is after the valuation date.');
  }
  if (holding.instrumentId != instrument.id) {
    throw ArgumentError('Holding is for another instrument.');
  }

  // Rule 1: not held.
  final closedOn = holding.closedOn;
  if (date.isBefore(holding.openedOn) ||
      (closedOn != null && !closedOn.isAfter(date))) {
    return const HoldingValue(
      value: Money.zero,
      asOf: null,
      basis: ValueBasis.notHeld,
    );
  }

  // Only records dated on or before [date], in (date, id) order.
  final used = txns.where((t) => !t.date.isAfter(date)).toList()
    ..sort((a, b) => _byDateThenId(a.date, a.id, b.date, b.id));
  final usedValuations = valuations.where((v) => !v.date.isAfter(date)).toList()
    ..sort((a, b) => _byDateThenId(a.date, a.id, b.date, b.id));

  final result = switch (instrument.valuationMethod) {
    ValuationMethod.nav => _unitValue(ValueBasis.nav, used, date, price),
    ValuationMethod.price => _unitValue(ValueBasis.price, used, date, price),
    ValuationMethod.manual => _manualValue(used, usedValuations, date),
    ValuationMethod.principal => _principalValue(used, date),
    ValuationMethod.fdAccrual => _accrualValue(holding, used, date),
  };

  // Rule 6: past maturity without a maturity transaction.
  final maturityDate = holding.maturityDate;
  final pastMaturity =
      maturityDate != null &&
      date.isAfter(maturityDate) &&
      !used.any((t) => t.type == InvestmentTxnType.maturity);
  if (!pastMaturity) return result;
  return HoldingValue(
    value: result.value,
    asOf: result.asOf,
    basis: result.basis,
    stale: result.stale,
    estimate: result.estimate,
    pastMaturity: true,
  );
}

/// Mon–Fri dates x with from < x <= to (0 when to <= from). No holiday calendar.
int businessDaysAfter(LocalDate from, LocalDate to) {
  final days = to.differenceInDays(from);
  if (days <= 0) return 0;
  var count = days ~/ 7 * 5;
  var weekday = from.weekday;
  for (var i = 0; i < days % 7; i++) {
    weekday = weekday % 7 + 1;
    if (weekday <= 5) count++; // ISO: Monday 1 … Friday 5.
  }
  return count;
}

int _byDateThenId(LocalDate aDate, String aId, LocalDate bDate, String bId) {
  final byDate = aDate.compareTo(bDate);
  return byDate != 0 ? byDate : aId.compareTo(bId);
}

/// Rule 2: units × price, else the latest priced transaction, else unknown.
HoldingValue _unitValue(
  ValueBasis basis,
  List<InvestmentTxn> used,
  LocalDate date,
  PricePoint? price,
) {
  final units = unitsOn(used, date);
  if (units.isNegative) throw StateError('Negative units.');
  if (units.isZero) {
    return HoldingValue(value: Money.zero, asOf: price?.date, basis: basis);
  }
  if (price != null) {
    return HoldingValue(
      value: valueOf(units, price.price),
      asOf: price.date,
      basis: basis,
      stale: businessDaysAfter(price.date, date) > staleBusinessDays,
    );
  }
  for (final t in used.reversed) {
    final txnPrice = t.price;
    if (txnPrice == null) continue;
    return HoldingValue(
      value: valueOf(units, txnPrice),
      asOf: t.date,
      basis: ValueBasis.lastTransaction,
      stale: true,
    );
  }
  return _unknown;
}

/// Rule 3: latest valuation carried forward by later contributions and withdrawals.
HoldingValue _manualValue(
  List<InvestmentTxn> used,
  List<Valuation> usedValuations,
  LocalDate date,
) {
  final last = usedValuations.isEmpty ? null : usedValuations.last;
  if (used.any(
    (t) =>
        _isOpeningWithoutAmount(t) &&
        (last == null || t.date.isAfter(last.date)),
  )) {
    return _unknown;
  }
  if (last != null) {
    final after = used.where((t) => t.date.isAfter(last.date));
    return HoldingValue(
      value: _notBelowZero(last.value + _net(after)),
      asOf: last.date,
      basis: ValueBasis.manual,
      stale: date.differenceInDays(last.date) > manualStaleDays,
    );
  }
  final counted = used
      .where((t) => _isContribution(t) || _isWithdrawal(t))
      .toList();
  if (counted.isEmpty) return _unknown;
  return HoldingValue(
    value: _notBelowZero(_net(counted)),
    asOf: counted.last.date,
    basis: ValueBasis.lastTransaction,
    stale: true,
  );
}

/// Rule 4: money put in minus money taken out (loans given, payout FDs).
HoldingValue _principalValue(List<InvestmentTxn> used, LocalDate date) {
  if (used.any(_isOpeningWithoutAmount)) return _unknown;
  return HoldingValue(
    value: _notBelowZero(_net(used)),
    asOf: date,
    basis: ValueBasis.principal,
  );
}

/// Rule 5: one cumulative deposit accrued to min(date, maturity).
HoldingValue _accrualValue(
  Holding holding,
  List<InvestmentTxn> used,
  LocalDate date,
) {
  for (final t in used) {
    if (t.type == InvestmentTxnType.maturity) {
      return HoldingValue(
        value: Money.zero,
        asOf: t.date,
        basis: ValueBasis.notHeld,
      );
    }
  }
  if (used.any(
    (t) =>
        _isOpeningWithoutAmount(t) ||
        t.type == InvestmentTxnType.sell ||
        (_isContribution(t) && t.date.isAfter(holding.openedOn)),
  )) {
    return _unknown;
  }
  final deposits = used.where(_isContribution).toList();
  if (deposits.isEmpty) {
    return HoldingValue(
      value: Money.zero,
      asOf: date,
      basis: ValueBasis.accrual,
    );
  }
  final rateBp = holding.rateBp;
  final compounding = holding.compounding;
  final maturityDate = holding.maturityDate;
  if (rateBp == null ||
      compounding == null ||
      maturityDate == null ||
      holding.payout != FdPayout.cumulative) {
    throw StateError('Deposit terms missing.');
  }
  final end = date.isAfter(maturityDate) ? maturityDate : date;
  return HoldingValue(
    value: accrueCumulative(
      principal: deposits.map(_amountOf).total,
      rateBp: rateBp,
      compounding: compounding,
      start: holding.openedOn,
      end: end,
    ),
    asOf: end,
    basis: ValueBasis.accrual,
    estimate: true,
  );
}

bool _isOpeningWithoutAmount(InvestmentTxn t) =>
    t.type == InvestmentTxnType.opening && t.amount == null;

/// `buy`, `sip`, and `opening` with an amount.
bool _isContribution(InvestmentTxn t) => switch (t.type) {
  InvestmentTxnType.buy || InvestmentTxnType.sip => true,
  InvestmentTxnType.opening => t.amount != null,
  _ => false,
};

/// `sell` and `maturity`.
bool _isWithdrawal(InvestmentTxn t) =>
    t.type == InvestmentTxnType.sell || t.type == InvestmentTxnType.maturity;

/// Contributions − withdrawals; other types count nothing.
Money _net(Iterable<InvestmentTxn> txns) => [
  for (final t in txns)
    if (_isContribution(t))
      _amountOf(t)
    else if (_isWithdrawal(t))
      -_amountOf(t),
].total;

Money _amountOf(InvestmentTxn t) {
  final amount = t.amount;
  // The shape rules require these amounts; a missing one is invalid data.
  if (amount == null) throw StateError('Transaction without amount.');
  return amount;
}

Money _notBelowZero(Money value) => Money.max(Money.zero, value);
