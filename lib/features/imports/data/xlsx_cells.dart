part of 'xlsx_reader.dart';

SheetTable _parseSheet(
  XmlDocument doc, {
  required List<String> sharedStrings,
  required List<bool> dateStyles,
  required bool date1904,
  required int maxRows,
  required int maxColumns,
  required int maxCellCharacters,
}) {
  final sheetData = doc.rootElement
      .findElements('sheetData', namespaceUri: '*')
      .firstOrNull;
  if (sheetData == null) return SheetTable(const []);

  final usedRows = <Map<int, String>>[];
  var maxCol = -1;

  for (final row in sheetData.findElements('row', namespaceUri: '*')) {
    var nextCol = 0;
    final rowCells = <int, String>{};
    for (final cell in row.findElements('c', namespaceUri: '*')) {
      final ref = cell.getAttribute('r');
      final int col;
      if (ref != null) {
        col = _parseCellColumn(ref);
        nextCol = col + 1;
      } else {
        col = nextCol++;
      }

      final value = _extractCellValue(
        cell,
        sharedStrings: sharedStrings,
        dateStyles: dateStyles,
        date1904: date1904,
      );
      if (value.length > maxCellCharacters) {
        throw const StatementExtractionException(
          'This workbook exceeds the cell character limit.',
        );
      }
      if (value.isNotEmpty) {
        if (col >= maxColumns) {
          throw const StatementExtractionException(
            'This workbook exceeds the column limit.',
          );
        }
        rowCells[col] = value;
        if (col > maxCol) maxCol = col;
      }
    }
    if (rowCells.isNotEmpty) {
      usedRows.add(rowCells);
      if (usedRows.length > maxRows) {
        throw const StatementExtractionException(
          'This workbook exceeds the row limit.',
        );
      }
    }
  }

  if (usedRows.isEmpty) return SheetTable(const []);
  final width = maxCol + 1;
  return SheetTable([
    for (final row in usedRows)
      [for (var col = 0; col < width; col++) row[col] ?? ''],
  ]);
}

int _parseCellColumn(String reference) {
  final match = _cellRefPattern.firstMatch(reference);
  if (match == null) throw _badWorkbook;
  var col = 0;
  final letters = match[1]!.toUpperCase();
  for (var i = 0; i < letters.length; i++) {
    col = col * 26 + (letters.codeUnitAt(i) - 0x41 + 1);
  }
  return col - 1;
}

final _cellRefPattern = RegExp(r'^([A-Za-z]+)\d+$');

String _extractCellValue(
  XmlElement cell, {
  required List<String> sharedStrings,
  required List<bool> dateStyles,
  required bool date1904,
}) {
  final type = cell.getAttribute('t');
  switch (type) {
    case 's':
      final raw = _childText(cell, 'v').trim();
      if (raw.isEmpty) return '';
      final index = int.tryParse(raw);
      if (index == null || index < 0 || index >= sharedStrings.length) {
        throw _badWorkbook;
      }
      return sharedStrings[index].trim();
    case 'inlineStr':
      final inline = cell.findElements('is', namespaceUri: '*').firstOrNull;
      return inline == null ? '' : _collectRichText(inline).trim();
    case 'str' || 'd':
      return _childText(cell, 'v').trim();
    case 'b':
      final raw = _childText(cell, 'v').trim().toLowerCase();
      if (raw.isEmpty) return '';
      if (raw == '1' || raw == 'true') return 'TRUE';
      if (raw == '0' || raw == 'false') return 'FALSE';
      throw _badWorkbook;
    case 'e':
      return '';
    case 'n' || null:
      final raw = _childText(cell, 'v').trim();
      if (raw.isEmpty) return '';
      final styleIndex = int.tryParse(cell.getAttribute('s') ?? '');
      final isDate =
          styleIndex != null &&
          styleIndex >= 0 &&
          styleIndex < dateStyles.length &&
          dateStyles[styleIndex];
      return isDate
          ? _formatExcelSerialDate(raw, date1904: date1904)
          : _normalizeExcelNumber(raw);
    default:
      throw _badWorkbook;
  }
}

String _childText(XmlElement parent, String localName) =>
    parent.findElements(localName, namespaceUri: '*').firstOrNull?.innerText ??
    '';

/// Normalizes an XLSX numeric cell string using exact [BigInt] decimal math.
///
/// This is the only rounding in the reader: if the normalized decimal has more
/// than 2 fractional digits and lies within `0.000001` of its 2-decimal half-up
/// rounding (IEEE-754 floating-point noise such as `1250.4999999999998`), it
/// outputs that 2-decimal value (`1250.50`). Any real extra precision passes
/// through unrounded so downstream amount parsing rejects it as `invalid_amount`.
String _normalizeExcelNumber(String raw) {
  final dec = _parseExactDecimal(raw);
  if (dec == null) throw _badWorkbook;
  final scale = dec.fracDigits.length;
  if (scale <= 2) return dec.formatted;

  final intVal = BigInt.parse('${dec.intDigits}${dec.fracDigits}');
  final divisor = BigInt.from(10).pow(scale - 2);
  final quotient = intVal ~/ divisor;
  final remainder = intVal % divisor;
  final roundedHundredths = remainder * BigInt.two >= divisor
      ? quotient + BigInt.one
      : quotient;
  final diff = (intVal - roundedHundredths * divisor).abs();

  final bool withinTolerance;
  if (scale <= 6) {
    withinTolerance = diff * BigInt.from(10).pow(6 - scale) <= BigInt.one;
  } else {
    withinTolerance = diff <= BigInt.from(10).pow(scale - 6);
  }
  if (!withinTolerance) return dec.formatted;

  if (roundedHundredths == BigInt.zero) return '0.00';
  final whole = roundedHundredths ~/ BigInt.from(100);
  final frac = (roundedHundredths % BigInt.from(100)).toString().padLeft(
    2,
    '0',
  );
  return '${dec.negative ? '-' : ''}$whole.$frac';
}

String _formatExcelSerialDate(String raw, {required bool date1904}) {
  final dec = _parseExactDecimal(raw);
  if (dec == null || dec.negative) throw _badDate;
  final serial = int.tryParse(dec.intDigits);
  if (serial == null) throw _badDate;

  final int days;
  final LocalDate baseDate;
  if (date1904) {
    days = serial;
    baseDate = LocalDate(1904, 1, 1);
  } else {
    if (serial < 1 || serial == 60) throw _badDate;
    // Excel's 1900 system treats 1900 as a leap year; serials 1..59 shift +1.
    days = serial < 60 ? serial + 1 : serial;
    baseDate = LocalDate(1899, 12, 30);
  }

  try {
    if (dec.fracDigits.isEmpty) return baseDate.addDays(days).toIso();
    final fracNum = BigInt.parse(dec.fracDigits);
    final fracDenom = BigInt.from(10).pow(dec.fracDigits.length);
    // A fraction within 1e-9 of a whole day (about 86 microseconds) is float noise
    // around the next midnight (D-038 tolerance), not 23:59 of this day.
    // Real times up to 23:59:59.999 still truncate (I-12).
    if ((fracDenom - fracNum) * BigInt.from(1000000000) <= fracDenom) {
      return '${baseDate.addDays(days + 1).toIso()} 00:00';
    }
    final totalMinutes = (fracNum * BigInt.from(1440)) ~/ fracDenom;
    final minutes = totalMinutes.toInt();
    final date = baseDate.addDays(days);
    final hh = (minutes ~/ 60).toString().padLeft(2, '0');
    final mm = (minutes % 60).toString().padLeft(2, '0');
    return '${date.toIso()} $hh:$mm';
  } on RangeError {
    throw _badDate;
  }
}

typedef _ExactDecimal = ({
  bool negative,
  String intDigits,
  String fracDigits,
  String formatted,
});

_ExactDecimal? _parseExactDecimal(String raw) {
  final match = _decimalPattern.firstMatch(raw);
  if (match == null) return null;

  var negative = match[1] == '-';
  final rawInt = match[2] ?? '';
  final rawFrac = match[3] ?? match[4] ?? '';
  final expText = match[5];
  final exp = expText == null ? 0 : int.tryParse(expText);
  if (exp == null || exp.abs() > 1000) return null;

  final digits = '$rawInt$rawFrac';
  if (_allZeros(digits)) {
    return (negative: false, intDigits: '0', fracDigits: '', formatted: '0');
  }

  final decimalPos = rawInt.length + exp;
  final String expandedInt;
  final String expandedFrac;
  if (decimalPos <= 0) {
    expandedInt = '0';
    expandedFrac = '${'0' * (-decimalPos)}$digits';
  } else if (decimalPos >= digits.length) {
    expandedInt = '$digits${'0' * (decimalPos - digits.length)}';
    expandedFrac = '';
  } else {
    expandedInt = digits.substring(0, decimalPos);
    expandedFrac = digits.substring(decimalPos);
  }

  final intDigits = _trimLeadingZeros(expandedInt);
  final fracDigits = _trimTrailingZeros(expandedFrac);
  if (intDigits == '0' && fracDigits.isEmpty) negative = false;
  final sign = negative ? '-' : '';
  final formatted = fracDigits.isEmpty
      ? '$sign$intDigits'
      : '$sign$intDigits.$fracDigits';
  return (
    negative: negative,
    intDigits: intDigits,
    fracDigits: fracDigits,
    formatted: formatted,
  );
}

final _decimalPattern = RegExp(
  r'^([+-])?(?:(\d+)(?:\.(\d*))?|\.(\d+))(?:[eE]([+-]?\d+))?$',
);

bool _allZeros(String s) {
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) != 0x30) return false;
  }
  return true;
}

String _trimLeadingZeros(String s) {
  var i = 0;
  while (i < s.length - 1 && s.codeUnitAt(i) == 0x30) {
    i++;
  }
  return s.substring(i);
}

String _trimTrailingZeros(String s) {
  var end = s.length;
  while (end > 0 && s.codeUnitAt(end - 1) == 0x30) {
    end--;
  }
  return s.substring(0, end);
}
