import 'dart:typed_data';

import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import '../domain/investment_codes.dart';
import '../domain/price_file.dart';
import 'price_text.dart';

/// NAVAll.txt header (probe §2.1).
const List<String> amfiLatestHeader = [
  'Scheme Code',
  'ISIN Div Payout/ ISIN Growth',
  'ISIN Div Reinvestment',
  'Scheme Name',
  'Plan',
  'Option',
  'Net Asset Value',
  'Date',
];

/// NAV history report header (probe §2.2): same 8 columns, different order.
const List<String> amfiHistoryHeader = [
  'Scheme Code',
  'NAV Name',
  'Plan',
  'Option',
  'ISIN Div Payout/ISIN Growth',
  'ISIN Div Reinvestment',
  'Net Asset Value',
  'Date',
];

const List<String> _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

final RegExp _schemeCode = RegExp(r'^[0-9]{1,9}$');
final RegExp _amfiDate = RegExp(r'^(\d{2})-([A-Za-z]{3})-(\d{4})$');

/// Parses NAVAll.txt bytes (kind amfiLatest, source amfi).
PriceFile parseAmfiLatest(Uint8List bytes) => _parse(
  bytes,
  header: amfiLatestHeader,
  kind: PriceFileKind.amfiLatest,
  growthIsinColumn: 'ISIN Div Payout/ ISIN Growth',
);

/// Parses NAV history range report bytes (kind amfiHistory, source amfi).
PriceFile parseAmfiHistory(Uint8List bytes) => _parse(
  bytes,
  header: amfiHistoryHeader,
  kind: PriceFileKind.amfiHistory,
  growthIsinColumn: 'ISIN Div Payout/ISIN Growth',
);

/// `DD-Mon-YYYY` with an English month abbreviation (e.g. 01-Mar-2028);
/// used by TASK-080 for the history URL.
String amfiDateText(LocalDate date) =>
    '${date.day.toString().padLeft(2, '0')}-'
    '${_months[date.month - 1]}-'
    '${date.year.toString().padLeft(4, '0')}';

/// Column positions looked up by name in a header constant.
final class _Columns {
  _Columns(List<String> header, String growthIsinColumn)
    : code = columnIndex(header, 'Scheme Code'),
      isin = columnIndex(header, growthIsinColumn),
      isinReinvest = columnIndex(header, 'ISIN Div Reinvestment'),
      nav = columnIndex(header, 'Net Asset Value'),
      date = columnIndex(header, 'Date'),
      count = header.length;

  final int code;
  final int isin;
  final int isinReinvest;
  final int nav;
  final int date;
  final int count;
}

/// Outcome of one data-shaped line.
sealed class _Line {
  const _Line();
}

final class _Failed extends _Line {
  const _Failed();
}

final class _NotAvailable extends _Line {
  const _NotAvailable();
}

final class _Parsed extends _Line {
  const _Parsed(this.row);
  final PriceRow row;
}

PriceFile _parse(
  Uint8List bytes, {
  required List<String> header,
  required PriceFileKind kind,
  required String growthIsinColumn,
}) {
  final lines = priceDataLines(bytes, header: header, delimiter: ';');
  final columns = _Columns(header, growthIsinColumn);

  final parsed = <PriceRow>[];
  var dataLines = 0;
  var naLines = 0;
  for (final line in lines) {
    // A line without ';' is a scheme-type heading or an AMC name.
    if (!line.contains(';')) continue;
    switch (_parseLine(line, columns)) {
      case _NotAvailable():
        naLines++;
      case _Failed():
        dataLines++;
      case _Parsed(:final row):
        dataLines++;
        parsed.add(row);
    }
  }

  final history = kind == PriceFileKind.amfiHistory;
  final deduped = removeDuplicateRows(
    parsed,
    key: history ? (row) => (row.amfiCode, row.date) : (row) => row.amfiCode,
    group: (row) => row.amfiCode,
  );
  return PriceFile(
    source: PriceSource.amfi,
    kind: kind,
    rows: deduped.rows,
    dataLines: dataLines,
    parsedLines: parsed.length,
    naLines: naLines,
    ambiguousLines: deduped.ambiguous,
  );
}

_Line _parseLine(String line, _Columns columns) {
  final fields = line.split(';').map((f) => f.trim()).toList();
  if (fields.length != columns.count) return const _Failed();

  final code = fields[columns.code];
  if (!_schemeCode.hasMatch(code)) return const _Failed();

  final navText = fields[columns.nav];
  if (navText.toUpperCase() == 'N.A.') return const _NotAvailable();
  final nav = UnitPrice.tryParse(navText);
  if (nav == null || nav.micro <= 0) return const _Failed();

  final date = _parseAmfiDate(fields[columns.date]);
  if (date == null) return const _Failed();

  return _Parsed(
    PriceRow(
      amfiCode: code,
      isin: _isinOrNull(fields[columns.isin]),
      isinReinvest: _isinOrNull(fields[columns.isinReinvest]),
      date: date,
      price: nav,
    ),
  );
}

/// A valid ISIN, else null ('-', empty and malformed alike); the row stays.
String? _isinOrNull(String field) => isinPattern.hasMatch(field) ? field : null;

LocalDate? _parseAmfiDate(String text) {
  final match = _amfiDate.firstMatch(text);
  if (match == null) return null;
  final day = int.parse(match.group(1)!);
  final monthText = match.group(2)!.toLowerCase();
  final year = int.parse(match.group(3)!);
  final month = _months.indexWhere((m) => m.toLowerCase() == monthText) + 1;
  if (month == 0 || year < 1) return null;
  if (day < 1 || day > LocalDate.daysInMonth(year, month)) return null;
  return LocalDate(year, month, day);
}
