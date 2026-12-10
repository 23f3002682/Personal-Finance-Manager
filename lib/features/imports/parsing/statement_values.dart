import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';

enum DateOrder { dayFirst, monthFirst }

/// Date-only, English month names or numeric dates. Two-digit years have no
/// clock-dependent pivot: [twoDigitYearCentury] must be a multiple of 100.
/// When [allowTrailingTime] is true, a trailing 24-hour `HH:MM` or `HH:MM:SS`
/// separated by whitespace is removed before parsing.
LocalDate? parseStatementDate(
  String text, {
  DateOrder order = DateOrder.dayFirst,
  int? twoDigitYearCentury,
  bool allowTrailingTime = false,
}) {
  if (text.length > 80) return null;
  var value = text.trim();
  if (allowTrailingTime) {
    value = value.replaceFirst(_trailingTime, '');
  }
  final iso = LocalDate.tryParse(value);
  if (iso != null) return iso;
  if (twoDigitYearCentury != null &&
      (twoDigitYearCentury < 0 ||
          twoDigitYearCentury > 9900 ||
          twoDigitYearCentury % 100 != 0)) {
    return null;
  }
  int? day, month;
  String? yearText;
  final numeric = RegExp(r'^(\d{1,2})([/.-])(\d{1,2})\2(\d{4}|\d{2})$')
      .firstMatch(value);
  if (numeric != null) {
    final a = int.parse(numeric[1]!);
    final b = int.parse(numeric[3]!);
    day = order == DateOrder.dayFirst ? a : b;
    month = order == DateOrder.dayFirst ? b : a;
    yearText = numeric[4];
  } else {
    final named = RegExp(r'^(\d{1,2})[ -]([A-Za-z]+)[ -](\d{4}|\d{2})$')
        .firstMatch(value);
    final monthFirst = RegExp(r'^([A-Za-z]+)[ -](\d{1,2}),?[ -](\d{4}|\d{2})$')
        .firstMatch(value);
    if (named != null) {
      day = int.parse(named[1]!);
      month = _months[named[2]!.toLowerCase()];
      yearText = named[3];
    } else if (monthFirst != null) {
      day = int.parse(monthFirst[2]!);
      month = _months[monthFirst[1]!.toLowerCase()];
      yearText = monthFirst[3];
    }
  }
  if (day == null || month == null || yearText == null) return null;
  if (yearText.length == 2 && twoDigitYearCentury == null) return null;
  final year =
      int.parse(yearText) + (yearText.length == 2 ? twoDigitYearCentury! : 0);
  if (year < 1 ||
      year > 9999 ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > LocalDate.daysInMonth(year, month)) {
    return null;
  }
  return LocalDate(year, month, day);
}

final _trailingTime = RegExp(r'\s+(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?$');

const _months = <String, int>{
  'jan': 1,
  'january': 1,
  'feb': 2,
  'february': 2,
  'mar': 3,
  'march': 3,
  'apr': 4,
  'april': 4,
  'may': 5,
  'jun': 6,
  'june': 6,
  'jul': 7,
  'july': 7,
  'aug': 8,
  'august': 8,
  'sep': 9,
  'sept': 9,
  'september': 9,
  'oct': 10,
  'october': 10,
  'nov': 11,
  'november': 11,
  'dec': 12,
  'december': 12,
};

class ParsedAmount {
  const ParsedAmount({required this.value, this.direction});
  final Money value;
  final EntryDirection? direction;
}

/// INR only, exact paise, with Indian or western comma grouping. Signs and
/// DR/CR must agree. An unsigned number carries no direction evidence.
/// On credit-card rows (D-056f) a minus sign or parentheses means credit.
ParsedAmount? parseStatementAmount(String text, {bool creditCardRow = false}) {
  if (text.length > 128) return null;
  final minusMeans = creditCardRow
      ? EntryDirection.credit
      : EntryDirection.debit;
  var value = text.trim();
  EntryDirection? direction;
  var currencySeen = false;
  var markerSeen = false;
  var signSeen = false;
  var parenthesesSeen = false;
  bool agree(EntryDirection next) {
    if (direction != null && direction != next) return false;
    direction = next;
    return true;
  }

  // Peel only recognised edge tokens; never erase whitespace inside a number.
  for (var i = 0; i < 8; i++) {
    final currency = RegExp(
      r'^(?:INR|Rs\.?|₹)\s*|\s*(?:INR|Rs\.?|₹)$',
      caseSensitive: false,
    ).firstMatch(value);
    if (currency != null) {
      if (currencySeen) return null;
      currencySeen = true;
      value = value.replaceRange(currency.start, currency.end, '').trim();
      continue;
    }
    final marker = RegExp(
      r'^(DR|CR)\s*|\s*(DR|CR)$',
      caseSensitive: false,
    ).firstMatch(value);
    if (marker != null) {
      if (markerSeen) return null;
      markerSeen = true;
      final token = (marker[1] ?? marker[2])!.toUpperCase();
      if (!agree(
        token == 'DR' ? EntryDirection.debit : EntryDirection.credit,
      )) {
        return null;
      }
      value = value.replaceRange(marker.start, marker.end, '').trim();
      continue;
    }
    if (value.startsWith('(') && value.endsWith(')')) {
      if (parenthesesSeen || !agree(minusMeans)) return null;
      parenthesesSeen = true;
      value = value.substring(1, value.length - 1).trim();
      continue;
    }
    final sign = RegExp(r'^[+-]|[+-]$').firstMatch(value);
    if (sign != null) {
      if (signSeen) return null;
      signSeen = true;
      if (!agree(sign[0] == '-' ? minusMeans : EntryDirection.credit)) {
        return null;
      }
      value = value.replaceRange(sign.start, sign.end, '').trim();
      continue;
    }
    break;
  }
  if (!RegExp(
    r'^(?:\d+|\d{1,3}(?:,\d{3})+|\d{1,2}(?:,\d{2})*,\d{3})(?:\.\d{1,2})?$',
  ).hasMatch(value)) {
    return null;
  }
  final parts = value.replaceAll(',', '').split('.');
  var paise =
      BigInt.parse(parts[0]) * BigInt.from(100) +
      BigInt.parse(parts.length == 1 ? '0' : parts[1].padRight(2, '0'));
  if (direction == EntryDirection.debit) paise = -paise;
  if (paise < -(BigInt.one << 63) || paise > (BigInt.one << 63) - BigInt.one) {
    return null;
  }
  return ParsedAmount(value: Money(paise.toInt()), direction: direction);
}
