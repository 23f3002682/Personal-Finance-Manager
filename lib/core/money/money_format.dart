import 'package:expense_manager/core/money/money.dart';

/// Formats and parses rupee amounts with Indian digit grouping
/// (`₹1,23,456.78`). Pure Dart; no locale data required.
abstract final class MoneyFormat {
  static const String rupeeSymbol = '₹';

  /// Formats [money]. Examples: `₹1,23,456.78`, `-₹50.00`, `1,000.00`
  /// (with `symbol: false`).
  ///
  /// When [showSign] is true positive values get a leading `+`.
  /// When [hideZeroPaise] is true `₹1,000.00` is shown as `₹1,000`.
  static String format(
    Money money, {
    bool symbol = true,
    bool showSign = false,
    bool hideZeroPaise = false,
  }) {
    final abs = BigInt.from(money.paise).abs();
    final hundred = BigInt.from(100);
    final rupees = abs ~/ hundred;
    final paise = (abs % hundred).toInt();
    final grouped = _groupIndian(rupees.toString());

    final buffer = StringBuffer();
    if (money.isNegative) {
      buffer.write('-');
    } else if (showSign && money.isPositive) {
      buffer.write('+');
    }
    if (symbol) buffer.write(rupeeSymbol);
    buffer.write(grouped);
    if (!(hideZeroPaise && paise == 0)) {
      buffer.write('.');
      buffer.write(paise.toString().padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Parses user-entered text such as `1234`, `1,234.50`, `₹ 1,23,456.7`,
  /// `Rs. 500`, `-200`, or `(200.00)` (negative). Returns `null` when the text
  /// is not a valid amount or exceeds the signed SQLite 64-bit paise range.
  /// Fractions must have one or two digits; amounts are never rounded.
  static Money? tryParse(String input) {
    var text = input.trim();
    if (text.isEmpty) return null;

    var negative = false;
    if (text.startsWith('(') && text.endsWith(')')) {
      negative = true;
      text = text.substring(1, text.length - 1).trim();
    }
    if (text.startsWith('-')) {
      if (negative) return null;
      negative = true;
      text = text.substring(1).trim();
    } else if (text.startsWith('+')) {
      if (negative) return null;
      text = text.substring(1).trim();
    }

    text = _stripCurrencyPrefix(text);
    if (text.isEmpty) return null;

    final parts = text.split('.');
    if (parts.length > 2) return null;
    final intPart = parts[0];
    final fracPart = parts.length == 2 ? parts[1] : '';

    if (intPart.isEmpty && fracPart.isEmpty) return null;
    if (parts.length == 2 && fracPart.isEmpty) return null;
    if (fracPart.length > 2) return null;
    if (fracPart.isNotEmpty && !_isDigits(fracPart)) return null;

    final digitsOnly = _validatedIntegerDigits(intPart);
    if (digitsOnly == null) return null;

    final rupees = digitsOnly.isEmpty ? BigInt.zero : BigInt.parse(digitsOnly);
    final paise = fracPart.isEmpty ? 0 : int.parse(fracPart.padRight(2, '0'));
    final magnitude = rupees * BigInt.from(100) + BigInt.from(paise);
    final total = negative ? -magnitude : magnitude;
    // BigInt.toInt clamps out-of-range values instead of throwing.
    final asInt = total.toInt();
    if (BigInt.from(asInt) != total) return null;
    return Money(asInt);
  }

  static String _stripCurrencyPrefix(String text) {
    final lower = text.toLowerCase();
    for (final prefix in const ['₹', 'rs.', 'rs', 'inr']) {
      if (lower.startsWith(prefix)) {
        return text.substring(prefix.length).trim();
      }
    }
    return text;
  }

  /// Returns the digits of [intPart] if its comma placement is valid
  /// (none, Indian `1,23,456` or western `123,456`), else `null`.
  static String? _validatedIntegerDigits(String intPart) {
    if (intPart.isEmpty) return '';
    if (!intPart.contains(',')) {
      return _isDigits(intPart) ? intPart : null;
    }
    final indian = RegExp(r'^\d{1,2}(,\d{2})*,\d{3}$');
    final western = RegExp(r'^\d{1,3}(,\d{3})+$');
    if (indian.stringMatch(intPart) == intPart ||
        western.stringMatch(intPart) == intPart) {
      return intPart.replaceAll(',', '');
    }
    return null;
  }

  static bool _isDigits(String s) =>
      s.isNotEmpty && !RegExp(r'[^0-9]').hasMatch(s);

  static String _groupIndian(String digits) {
    if (digits.length <= 3) return digits;
    final lastThree = digits.substring(digits.length - 3);
    var rest = digits.substring(0, digits.length - 3);
    final groups = <String>[];
    while (rest.length > 2) {
      groups.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) groups.insert(0, rest);
    return '${groups.join(',')},$lastThree';
  }
}
