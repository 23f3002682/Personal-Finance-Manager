import 'money.dart';

/// Micro-units per unit and micro-rupees per rupee (both 10^6).
const int microPerUnit = 1000000;

final BigInt _minimum = -(BigInt.one << 63);
final BigInt _maximum = (BigInt.one << 63) - BigInt.one;
final BigInt _micro = BigInt.from(microPerUnit);

/// Micro-units × micro-rupees per paisa: 10^6 × 10^6 ÷ 100.
final BigInt _paiseDivisor = BigInt.from(10000000000);

bool _fits(BigInt value) => value >= _minimum && value <= _maximum;

/// A quantity of units in micro-units (12.345 units = 12345000). Signed, so
/// positions and deltas can be summed; stored rows are always positive.
/// Arithmetic throws [RangeError] outside the signed 64-bit range.
extension type const Units(int micro) {
  static const Units zero = Units(0);

  static Units _fromBigInt(BigInt value) {
    if (!_fits(value)) {
      throw RangeError('Units exceed the signed SQLite 64-bit range');
    }
    return Units(value.toInt());
  }

  Units operator +(Units other) =>
      _fromBigInt(BigInt.from(micro) + BigInt.from(other.micro));
  Units operator -(Units other) =>
      _fromBigInt(BigInt.from(micro) - BigInt.from(other.micro));
  Units operator -() => _fromBigInt(-BigInt.from(micro));

  bool operator <(Units other) => micro < other.micro;
  bool operator <=(Units other) => micro <= other.micro;
  bool operator >(Units other) => micro > other.micro;
  bool operator >=(Units other) => micro >= other.micro;

  bool get isZero => micro == 0;
  bool get isNegative => micro < 0;
  bool get isPositive => micro > 0;

  Units abs() => _fromBigInt(BigInt.from(micro).abs());

  int compareTo(Units other) => micro.compareTo(other.micro);

  /// Parses decimal text (up to 6 places, optional '-', optional Indian or
  /// western comma grouping). Returns null when invalid; never rounds.
  static Units? tryParse(String input) {
    final micro = _parseMicro(input, allowNegative: true);
    return micro == null ? null : Units(micro);
  }

  /// Plain decimal text, no grouping, at least [minFractionDigits] places.
  String toDecimalString({int minFractionDigits = 0}) =>
      _formatMicro(micro, minFractionDigits);
}

/// A price per unit in micro-rupees (₹48.1234 = 48123400). Comparison only;
/// prices are never added together.
extension type const UnitPrice(int micro) {
  bool operator <(UnitPrice other) => micro < other.micro;
  bool operator <=(UnitPrice other) => micro <= other.micro;
  bool operator >(UnitPrice other) => micro > other.micro;
  bool operator >=(UnitPrice other) => micro >= other.micro;

  int compareTo(UnitPrice other) => micro.compareTo(other.micro);

  /// Parses decimal text like [Units.tryParse], but a leading '-' is
  /// invalid. Returns null when invalid; never rounds.
  static UnitPrice? tryParse(String input) {
    final micro = _parseMicro(input, allowNegative: false);
    return micro == null ? null : UnitPrice(micro);
  }

  /// Plain decimal text, no grouping, at least [minFractionDigits] places.
  String toDecimalString({int minFractionDigits = 0}) =>
      _formatMicro(micro, minFractionDigits);
}

extension UnitsIterableX on Iterable<Units> {
  /// Sum (zero when empty). Only the final total must fit in 64 bits.
  Units get total {
    var sum = BigInt.zero;
    for (final u in this) {
      sum += BigInt.from(u.micro);
    }
    return Units._fromBigInt(sum);
  }
}

/// The only place units meet prices: units × price in paise, rounded half
/// away from zero to the paisa (D-055 a).
Money valueOf(Units units, UnitPrice price) {
  if (price.micro < 0) {
    throw ArgumentError('Price must not be negative.');
  }
  if (units.micro == 0 || price.micro == 0) return Money.zero;
  final product = BigInt.from(units.micro) * BigInt.from(price.micro);
  final magnitude = product.abs();
  var quotient = magnitude ~/ _paiseDivisor;
  final remainder = magnitude % _paiseDivisor;
  if (BigInt.two * remainder >= _paiseDivisor) quotient += BigInt.one;
  final paise = product.isNegative ? -quotient : quotient;
  if (!_fits(paise)) {
    throw RangeError('Money exceeds the signed SQLite 64-bit range');
  }
  return Money(paise.toInt());
}

final RegExp _asciiDigits = RegExp(r'^[0-9]+$');
final RegExp _fractionDigits = RegExp(r'^[0-9]{1,6}$');
// Same comma rules as MoneyFormat._validatedIntegerDigits (copied, not shared).
final RegExp _indianGrouping = RegExp(r'^\d{1,2}(,\d{2})*,\d{3}$');
final RegExp _westernGrouping = RegExp(r'^\d{1,3}(,\d{3})+$');

/// Decimal text → micro value, or null. Shared by [Units] and [UnitPrice].
int? _parseMicro(String input, {required bool allowNegative}) {
  var text = input.trim();
  if (text.isEmpty) return null;

  var negative = false;
  if (text.startsWith('-')) {
    if (!allowNegative) return null;
    negative = true;
    text = text.substring(1);
  }

  final parts = text.split('.');
  if (parts.length > 2) return null;
  final intPart = parts[0];
  final fracPart = parts.length == 2 ? parts[1] : '';
  if (parts.length == 2 && !_fractionDigits.hasMatch(fracPart)) return null;

  final digits = _integerDigits(intPart);
  if (digits == null) return null;

  final magnitude =
      BigInt.parse(digits) * _micro +
      (fracPart.isEmpty
          ? BigInt.zero
          : BigInt.parse(fracPart.padRight(6, '0')));
  final value = negative ? -magnitude : magnitude;
  if (!_fits(value)) return null;
  return value.toInt();
}

/// The ASCII digits of [intPart] when it is plain or validly comma-grouped.
String? _integerDigits(String intPart) {
  if (!intPart.contains(',')) {
    return _asciiDigits.hasMatch(intPart) ? intPart : null;
  }
  if (_indianGrouping.hasMatch(intPart) || _westernGrouping.hasMatch(intPart)) {
    return intPart.replaceAll(',', '');
  }
  return null;
}

String _formatMicro(int micro, int minFractionDigits) {
  if (minFractionDigits < 0 || minFractionDigits > 6) {
    throw ArgumentError('minFractionDigits must be 0 to 6.');
  }
  final magnitude = BigInt.from(micro).abs();
  final whole = magnitude ~/ _micro;
  var fraction = (magnitude % _micro).toString().padLeft(6, '0');
  var end = fraction.length;
  while (end > minFractionDigits && fraction[end - 1] == '0') {
    end--;
  }
  fraction = fraction.substring(0, end);
  final sign = micro < 0 ? '-' : '';
  return fraction.isEmpty ? '$sign$whole' : '$sign$whole.$fraction';
}
