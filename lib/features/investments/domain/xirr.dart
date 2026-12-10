/// XIRR (design §7, D-055 i): annual rate of dated cash flows in integer basis
/// points, using the spreadsheet `XIRR` convention (actual days ÷ 365).
///
/// This is the only file in the app allowed to use `double` for investment
/// returns (`PLAN.md` §4.5). Amounts are merged and summed as integers first;
/// doubles exist only inside the solver, and the result is an `int`.
library;

import 'dart:collection';
import 'dart:math' as math;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import 'holding_position.dart';

/// Why no rate exists for a set of flows.
enum XirrReason {
  noFlows,
  sameSign,
  singleDate,
  costUnknown,
  valueUnknown,
  notConverged,
}

/// Result of [xirr]: a rate or a reason why none exists.
sealed class XirrResult {
  const XirrResult();
}

/// An annual rate in basis points.
final class XirrRate extends XirrResult {
  const XirrRate(this.basisPoints, {required this.shortPeriod});

  /// Annual rate, e.g. 3734 = 37.34%.
  final int basisPoints;

  /// The first flow is less than 365 days before the as-of date: show the absolute return and mark this rate "annualised" (D-055 i).
  final bool shortPeriod;
}

/// No rate exists; never shown as a number.
final class XirrNotAvailable extends XirrResult {
  const XirrNotAvailable(this.reason);

  /// Why no rate exists.
  final XirrReason reason;
}

/// XIRR of [flows] plus [finalValue] received on [asOf] (design §7).
XirrResult xirr({
  required Iterable<CashFlow> flows,
  required Money? finalValue,
  required LocalDate asOf,
  bool costComplete = true,
}) {
  _checkArguments(flows, finalValue, asOf);
  if (!costComplete) return const XirrNotAvailable(XirrReason.costUnknown);
  if (finalValue == null) {
    return const XirrNotAvailable(XirrReason.valueUnknown);
  }

  final merged = _merge(flows, finalValue, asOf);
  if (merged.isEmpty) return const XirrNotAvailable(XirrReason.noFlows);
  if (merged.length == 1) return const XirrNotAvailable(XirrReason.singleDate);
  if (!merged.any((f) => f.amount.isNegative) ||
      !merged.any((f) => f.amount.isPositive)) {
    return const XirrNotAvailable(XirrReason.sameSign);
  }

  final firstDate = merged.first.date;
  final points = [
    for (final f in merged)
      (days: f.date.differenceInDays(firstDate), paise: f.amount.paise),
  ];
  final rate = newtonXirr(points) ?? bisectionXirr(points);
  if (rate == null) return const XirrNotAvailable(XirrReason.notConverged);

  return XirrRate(
    _basisPoints(rate),
    shortPeriod: asOf.differenceInDays(firstDate) < 365,
  );
}

/// (money received + final value − money paid in) ÷ money paid in, in basis points, rounded half away
/// from zero, integer only. Null when [finalValue] is null or nothing was paid in;
/// throws [RangeError] when the result does not fit in 64 bits.
int? absoluteReturnBp({
  required Iterable<CashFlow> flows,
  required Money? finalValue,
  required LocalDate asOf,
}) {
  _checkArguments(flows, finalValue, asOf);
  if (finalValue == null) return null;

  var paidIn = BigInt.zero;
  var gain = BigInt.zero;
  for (final f in _merge(flows, finalValue, asOf)) {
    final paise = BigInt.from(f.amount.paise);
    if (paise.isNegative) paidIn -= paise;
    gain += paise;
  }
  if (paidIn == BigInt.zero) return null;

  // Half away from zero: (2·|n| + d) ~/ (2·d), then restore the sign.
  final numerator = gain * BigInt.from(10000);
  final rounded =
      (numerator.abs() * BigInt.two + paidIn) ~/ (paidIn * BigInt.two);
  final signed = numerator.isNegative ? -rounded : rounded;
  // BigInt.toInt() would silently clamp to the 64-bit limit.
  if (!signed.isValidInt) throw RangeError('absoluteReturnBp overflow');
  return signed.toInt();
}

/// The "money paid in" that [absoluteReturnBp] divides by: the paid-in side of
/// the same date-merged flows (a SIP and a dividend on one day net first), so
/// a screen can show the base of the percentage (Tab S8+ walkthrough INV-1).
/// Null exactly when [absoluteReturnBp] is null.
Money? absoluteReturnPaidIn({
  required Iterable<CashFlow> flows,
  required Money? finalValue,
  required LocalDate asOf,
}) {
  _checkArguments(flows, finalValue, asOf);
  if (finalValue == null) return null;
  final paidIn = -[
    for (final f in _merge(flows, finalValue, asOf))
      if (f.amount.isNegative) f.amount,
  ].total;
  return paidIn.isZero ? null : paidIn;
}

/// Rate → basis points: first to a millionth of a basis point, then half away from zero, integers only (D-060 c).
int _basisPoints(double rate) {
  // Two integer steps, so floating-point text such as
  // 0.10005 × 10⁴ = 1000.4999999999995 never decides a half.
  final micro = (rate * 1e10).round();
  final bp = (micro.abs() + 500000) ~/ 1000000;
  return micro.isNegative ? -bp : bp;
}

/// Day offset from the first flow and amount in paise; exposed for the solver tests only.
typedef XirrPoint = ({int days, int paise});

/// Newton–Raphson from 0.10 (§3); null when it fails. Exposed for tests; use [xirr].
double? newtonXirr(List<XirrPoint> points) {
  final tolerance = _tolerance(points);
  var r = 0.10;
  for (var step = 0; step < 50; step++) {
    final value = _npv(points, r);
    if (value.abs() < tolerance) return r;
    final slope = _npvDerivative(points, r);
    if (slope == 0 || !value.isFinite || !slope.isFinite) return null;
    final next = r - value / slope;
    if (!next.isFinite || next <= -0.9999 || next > 10.0) return null;
    if ((next - r).abs() < 1e-9) return next;
    r = next;
  }
  return null;
}

/// Bisection on [−0.9999, 10.0] (§3); null when it fails. Exposed for tests; use [xirr].
double? bisectionXirr(List<XirrPoint> points) {
  final tolerance = _tolerance(points);
  var lo = -0.9999;
  var hi = 10.0;
  var loValue = _npv(points, lo);
  final hiValue = _npv(points, hi);
  if (!loValue.isFinite || !hiValue.isFinite || loValue * hiValue > 0) {
    return null;
  }
  if (loValue.abs() < tolerance) return lo;
  if (hiValue.abs() < tolerance) return hi;
  for (var step = 0; step < 200; step++) {
    final mid = (lo + hi) / 2;
    final midValue = _npv(points, mid);
    if (midValue.abs() < tolerance || (hi - lo) / 2 < 1e-9) return mid;
    if ((loValue < 0) != (midValue < 0)) {
      hi = mid;
    } else {
      lo = mid;
      loValue = midValue;
    }
  }
  return null;
}

/// min(1 paisa, 1e-9 × the largest absolute flow in paise) (D-060 c).
double _tolerance(List<XirrPoint> points) => math.min(
  1.0,
  1e-9 * points.fold<int>(0, (m, p) => math.max(m, p.paise.abs())),
);

/// NPV(r) = Σ paise / (1 + r)^(days / 365).
double _npv(List<XirrPoint> points, double r) {
  var sum = 0.0;
  for (final p in points) {
    sum += p.paise / math.pow(1 + r, p.days / 365);
  }
  return sum;
}

/// NPV'(r) = Σ −(days / 365) · paise · (1 + r)^(−days / 365 − 1).
double _npvDerivative(List<XirrPoint> points, double r) {
  var sum = 0.0;
  for (final p in points) {
    final t = p.days / 365;
    sum += -t * p.paise * math.pow(1 + r, -t - 1);
  }
  return sum;
}

void _checkArguments(
  Iterable<CashFlow> flows,
  Money? finalValue,
  LocalDate asOf,
) {
  if (flows.any((f) => f.date.isAfter(asOf))) {
    throw ArgumentError('Cash flow after the as-of date.');
  }
  if (finalValue != null && finalValue.isNegative) {
    throw ArgumentError('Final value must not be negative.');
  }
}

/// Net flow per date, ascending: [flows] plus a non-zero [finalValue] on
/// [asOf], summed exactly; dates whose sum is zero are dropped (design §7).
List<CashFlow> _merge(
  Iterable<CashFlow> flows,
  Money finalValue,
  LocalDate asOf,
) {
  final byDate = SplayTreeMap<LocalDate, List<Money>>();
  for (final f in flows) {
    (byDate[f.date] ??= []).add(f.amount);
  }
  // A fully redeemed holding adds nothing.
  if (!finalValue.isZero) (byDate[asOf] ??= []).add(finalValue);
  return [
    for (final entry in byDate.entries)
      if (entry.value.total case final sum when !sum.isZero)
        CashFlow(entry.key, sum),
  ];
}
