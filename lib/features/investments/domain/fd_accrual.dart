/// Integer-only accrual of a cumulative fixed deposit (design §6.4, D-055 c).
/// Pure Dart.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import 'investment_codes.dart';

// rateBp ÷ 10 000 per year, ÷ 4 per quarter.
final BigInt _quarterDivisor = BigInt.from(40000);
// rateBp ÷ 10 000 per year, ÷ 365 per day.
final BigInt _dayDivisor = BigInt.from(3650000);
final BigInt _maxPaise = (BigInt.one << 63) - BigInt.one;
// Index of the last representable month (9999-12) for LocalDate.addMonths.
const int _lastMonthIndex = 9999 * 12 - 1;

/// Value on [end] of a cumulative deposit of [principal] opened on [start] (D-055 c).
///
/// quarterly: for k = 1, 2, … while start.addMonths(3 * k) <= end:
///   balance += halfUp(balance × rateBp ÷ 40 000);
///   then for the n days from the last quarter boundary (start when none) to end:
///   balance += halfUp(balance × rateBp × n ÷ 3 650 000).
/// none (simple): balance = principal + halfUp(principal × rateBp × days(start→end) ÷ 3 650 000).
/// halfUp rounds half away from zero; all arithmetic in BigInt.
Money accrueCumulative({
  required Money principal,
  required int rateBp,
  required Compounding compounding,
  required LocalDate start,
  required LocalDate end,
}) {
  if (end.isBefore(start)) throw ArgumentError('End is before start.');
  if (principal.isNegative) {
    throw ArgumentError('Principal must not be negative.');
  }
  if (rateBp < 1 || rateBp > 10000) throw ArgumentError('Rate out of range.');

  final rate = BigInt.from(rateBp);
  var balance = BigInt.from(principal.paise);
  switch (compounding) {
    case Compounding.none:
      final days = BigInt.from(end.differenceInDays(start));
      balance += _halfUp(balance * rate * days, _dayDivisor);
    case Compounding.quarterly:
      var last = start;
      final startIndex = (start.year - 1) * 12 + (start.month - 1);
      for (var k = 1; startIndex + 3 * k <= _lastMonthIndex; k++) {
        // Always from the start, never chained (31 Jan → 30 Apr → 31 Jul).
        final boundary = start.addMonths(3 * k);
        if (boundary.isAfter(end)) break;
        balance += _halfUp(balance * rate, _quarterDivisor);
        _checkRange(balance);
        last = boundary;
      }
      final days = BigInt.from(end.differenceInDays(last));
      balance += _halfUp(balance * rate * days, _dayDivisor);
  }
  _checkRange(balance);
  return Money(balance.toInt());
}

/// [numerator] ÷ [divisor] rounded half away from zero ([divisor] > 0).
BigInt _halfUp(BigInt numerator, BigInt divisor) {
  final magnitude = numerator.abs();
  var quotient = magnitude ~/ divisor;
  if (BigInt.two * (magnitude % divisor) >= divisor) quotient += BigInt.one;
  return numerator.isNegative ? -quotient : quotient;
}

void _checkRange(BigInt paise) {
  if (paise > _maxPaise) {
    throw RangeError('Money exceeds the signed SQLite 64-bit range');
  }
}
