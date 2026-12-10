part of 'masking_service.dart';

final RegExp _numericDateRegex = RegExp(
  r'^\d{1,2}[/.-]\d{1,2}[/.-](?:\d{2}|\d{4})$',
);
final RegExp _isoDateRegex = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final RegExp _namedMonthDateRegex = RegExp(
  r'^(\d{1,2})[-/.]?([A-Za-z]+)[-/.,]?(?:\d{2}|\d{4})$',
);
final RegExp _timeRegex = RegExp(r'^\d{1,2}:\d{2}(?::\d{2})?$');
final RegExp _leadingCurrencyRegex = RegExp(
  r'^(?:₹|rs\.?|inr)',
  caseSensitive: false,
);
final RegExp _leadingDrCrRegex = RegExp(r'^(?:dr|cr)\.?', caseSensitive: false);
final RegExp _trailingDrCrRegex = RegExp(
  r'(?:dr|cr)\.?$',
  caseSensitive: false,
);
final RegExp _groupedAmountRegex = RegExp(
  r'^\d{1,3}(?:,\d{2,3})+(?:\.\d{1,2})?$',
);
final RegExp _plainDecimalAmountRegex = RegExp(r'^\d{1,4}\.\d{1,2}$');

bool _shouldKeepDigits(String token, {String? prev, String? next}) {
  if (_hasFiveConsecutiveDigits(token)) return false;

  final candidate = _stripOneTrailingCommaOrSemicolon(token);
  if (candidate.isEmpty) return false;

  if (_isDateToken(candidate)) return true;
  if (_isSplitDateToken(candidate, prev: prev, next: next)) return true;
  if (_timeRegex.hasMatch(candidate)) return true;
  if (_isAmountToken(candidate)) return true;
  return false;
}

bool _hasFiveConsecutiveDigits(String token) {
  var run = 0;
  for (var i = 0; i < token.length; i++) {
    if (_isAsciiDigit(token.codeUnitAt(i))) {
      run++;
      if (run >= 5) return true;
    } else {
      run = 0;
    }
  }
  return false;
}

bool _isDateToken(String candidate) {
  if (_numericDateRegex.hasMatch(candidate) ||
      _isoDateRegex.hasMatch(candidate)) {
    return parseStatementDate(
              candidate,
              order: DateOrder.dayFirst,
              twoDigitYearCentury: 2000,
            ) !=
            null ||
        parseStatementDate(
              candidate,
              order: DateOrder.monthFirst,
              twoDigitYearCentury: 2000,
            ) !=
            null;
  }

  final match = _namedMonthDateRegex.firstMatch(candidate);
  if (match == null) return false;
  final day = int.tryParse(match.group(1)!);
  final month = match.group(2)!.toLowerCase();
  return day != null && day >= 1 && day <= 31 && _monthNames.contains(month);
}

bool _isSplitDateToken(String candidate, {String? prev, String? next}) {
  if (_isOneOrTwoDigits(candidate) &&
      next != null &&
      _isWholeTokenMonth(next)) {
    return true;
  }
  if (_isTwoOrFourDigits(candidate) &&
      prev != null &&
      _isWholeTokenMonth(prev)) {
    return true;
  }
  return false;
}

bool _isWholeTokenMonth(String token) {
  final stripped = _stripOneTrailingCommaOrDot(token);
  return stripped.isNotEmpty &&
      _isAllAsciiLetters(stripped) &&
      _monthNames.contains(stripped.toLowerCase());
}

bool _isAmountToken(String candidate) {
  var s = candidate;
  if (s.length >= 2 && s.startsWith('(') && s.endsWith(')')) {
    s = s.substring(1, s.length - 1);
  }

  final currency = _leadingCurrencyRegex.matchAsPrefix(s);
  if (currency != null) {
    s = s.substring(currency.end);
  }

  if (s.isNotEmpty && (s.startsWith('+') || s.startsWith('-'))) {
    s = s.substring(1);
  } else if (s.isNotEmpty && (s.endsWith('+') || s.endsWith('-'))) {
    s = s.substring(0, s.length - 1);
  }

  final leadingMarker = _leadingDrCrRegex.matchAsPrefix(s);
  if (leadingMarker != null) {
    s = s.substring(leadingMarker.end);
  } else {
    final trailingMarker = _trailingDrCrRegex.firstMatch(s);
    if (trailingMarker != null) {
      s = s.substring(0, trailingMarker.start);
    }
  }

  return _groupedAmountRegex.hasMatch(s) ||
      _plainDecimalAmountRegex.hasMatch(s);
}

String _stripOneTrailingCommaOrSemicolon(String s) {
  if (s.isNotEmpty && (s.endsWith(',') || s.endsWith(';'))) {
    return s.substring(0, s.length - 1);
  }
  return s;
}
