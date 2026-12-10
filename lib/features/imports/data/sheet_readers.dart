import 'dart:convert';
import 'dart:typed_data';

import 'package:csv/csv.dart';

import '../parsing/sheet_table.dart';
import 'pdf_text_extractor.dart';

export 'xlsx_reader.dart' show readXlsx;

/// Decodes a delimited text file (CSV, TSV, semicolon-separated) into a
/// [SheetTable] of trimmed strings.
SheetTable readDelimitedText(
  Uint8List bytes, {
  int maxBytes = 5 * 1024 * 1024,
  int maxRows = 20000,
  int maxColumns = 64,
  int maxCellCharacters = 8192,
}) {
  if (maxBytes <= 0 ||
      maxRows <= 0 ||
      maxColumns <= 0 ||
      maxCellCharacters <= 0) {
    throw ArgumentError('Sheet reader limits must be positive.');
  }
  if (bytes.isEmpty) {
    throw const StatementExtractionException('The selected file is empty.');
  }
  if (bytes.length > maxBytes) {
    throw const StatementExtractionException(
      'The file is too large to import.',
    );
  }

  final input = _decodeText(bytes);
  if (!isImportableSheetText(input)) throw _unimportableText;
  if (input.isEmpty) {
    return SheetTable(const []);
  }

  final delimiter = _detectDelimiter(input) ?? _unusedDelimiter(input);
  _preflightDelimited(
    input,
    delimiter,
    maxRows: maxRows,
    maxColumns: maxColumns,
    maxCellCharacters: maxCellCharacters,
  );

  // csv v8: explicit delimiter, no dynamic typing so numeric strings keep
  // leading zeros and exact decimals.
  final decoded = CsvDecoder(
    fieldDelimiter: delimiter,
    dynamicTyping: false,
    skipEmptyLines: false,
  ).convert(input);

  final rows = <List<String>>[];
  for (final record in decoded) {
    final trimmed = <String>[
      for (final cell in record) (cell as String).trim(),
    ];
    if (trimmed.every((cell) => cell.isEmpty)) continue;
    rows.add(trimmed);
  }
  return SheetTable(rows);
}

const _unimportableText = StatementExtractionException(
  'The file contains characters that cannot be imported.',
);

String _decodeText(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    try {
      return const Utf8Decoder(allowMalformed: false).convert(bytes, 3);
    } on FormatException {
      throw const StatementExtractionException(
        'The text file is not valid UTF-8.',
      );
    }
  }
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
          (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
    final littleEndian = bytes[0] == 0xFF;
    if ((bytes.length - 2).isOdd) {
      throw const StatementExtractionException(
        'The text file is not valid UTF-16.',
      );
    }
    final unitCount = (bytes.length - 2) ~/ 2;
    final units = Uint16List(unitCount);
    for (var i = 0; i < unitCount; i++) {
      final b0 = bytes[2 + i * 2];
      final b1 = bytes[3 + i * 2];
      units[i] = littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1);
    }
    return String.fromCharCodes(units);
  }
  try {
    return const Utf8Decoder(allowMalformed: false).convert(bytes);
  } on FormatException {
    return _decodeWindows1252(bytes);
  }
}

String _decodeWindows1252(Uint8List bytes) {
  final units = Uint16List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    units[i] = b >= 0x80 && b <= 0x9F ? (_windows1252C1[b] ?? 0xFFFD) : b;
  }
  return String.fromCharCodes(units);
}

const _windows1252C1 = <int, int>{
  0x80: 0x20AC,
  0x81: 0xFFFD,
  0x82: 0x201A,
  0x83: 0x0192,
  0x84: 0x201E,
  0x85: 0x2026,
  0x86: 0x2020,
  0x87: 0x2021,
  0x88: 0x02C6,
  0x89: 0x2030,
  0x8A: 0x0160,
  0x8B: 0x2039,
  0x8C: 0x0152,
  0x8D: 0xFFFD,
  0x8E: 0x017D,
  0x8F: 0xFFFD,
  0x90: 0xFFFD,
  0x91: 0x2018,
  0x92: 0x2019,
  0x93: 0x201C,
  0x94: 0x201D,
  0x95: 0x2022,
  0x96: 0x2013,
  0x97: 0x2014,
  0x98: 0x02DC,
  0x99: 0x2122,
  0x9A: 0x0161,
  0x9B: 0x203A,
  0x9C: 0x0153,
  0x9D: 0xFFFD,
  0x9E: 0x017E,
  0x9F: 0x0178,
};

String? _detectDelimiter(String input) {
  const candidates = <String>[',', ';', '\t'];
  final countsByCandidate = <String, List<int>>{
    for (final c in candidates) c: <int>[],
  };

  var inQuotes = false;
  var fieldStart = true;
  var hasNonWhitespace = false;
  var commas = 0;
  var semicolons = 0;
  var tabs = 0;
  var sampledLines = 0;

  void finishLine() {
    if (hasNonWhitespace) {
      countsByCandidate[',']!.add(commas);
      countsByCandidate[';']!.add(semicolons);
      countsByCandidate['\t']!.add(tabs);
      sampledLines++;
    }
    commas = 0;
    semicolons = 0;
    tabs = 0;
    hasNonWhitespace = false;
    fieldStart = true;
    inQuotes = false;
  }

  for (var i = 0; i < input.length && sampledLines < 20; i++) {
    final char = input[i];
    if (inQuotes) {
      if (char == '"') {
        if (i + 1 < input.length && input[i + 1] == '"') {
          i++;
          hasNonWhitespace = true;
        } else {
          inQuotes = false;
        }
      } else if (char.trim().isNotEmpty) {
        hasNonWhitespace = true;
      }
      continue;
    }

    if (char == '\n' || char == '\r') {
      if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') {
        i++;
      }
      finishLine();
    } else if (char == '"' && fieldStart) {
      inQuotes = true;
      fieldStart = false;
    } else if (char == ',' || char == ';' || char == '\t') {
      if (char == ',') commas++;
      if (char == ';') semicolons++;
      if (char == '\t') tabs++;
      fieldStart = true;
    } else {
      fieldStart = false;
      if (char != ' ') hasNonWhitespace = true;
    }
  }
  if (sampledLines < 20 &&
      (hasNonWhitespace || commas + semicolons + tabs > 0)) {
    finishLine();
  }

  String? bestDelimiter;
  var bestFreq = 0;
  var bestModeCount = 0;
  for (final candidate in candidates) {
    final freq = <int, int>{};
    for (final count in countsByCandidate[candidate]!) {
      if (count >= 1) {
        freq[count] = (freq[count] ?? 0) + 1;
      }
    }
    if (freq.isEmpty) continue;
    var candidateBestFreq = 0;
    var candidateModeCount = 0;
    for (final entry in freq.entries) {
      if (entry.value > candidateBestFreq ||
          (entry.value == candidateBestFreq &&
              entry.key > candidateModeCount)) {
        candidateBestFreq = entry.value;
        candidateModeCount = entry.key;
      }
    }
    if (candidateBestFreq > bestFreq ||
        (candidateBestFreq == bestFreq && candidateModeCount > bestModeCount)) {
      bestDelimiter = candidate;
      bestFreq = candidateBestFreq;
      bestModeCount = candidateModeCount;
    }
  }
  return bestDelimiter;
}

String _unusedDelimiter(String input) {
  for (var code = 0xE000; code <= 0xE0FF; code++) {
    final ch = String.fromCharCode(code);
    if (!input.contains(ch)) return ch;
  }
  return '\x00';
}

void _preflightDelimited(
  String input,
  String delimiter, {
  required int maxRows,
  required int maxColumns,
  required int maxCellCharacters,
}) {
  var state = 0; // 0 field start, 1 unquoted, 2 quoted, 3 after closing quote
  var rows = 0;
  var columns = 1;
  var characters = 0;

  for (var i = 0; i < input.length; i++) {
    final char = input[i];
    if (state == 2) {
      if (char == '"') {
        if (i + 1 < input.length && input[i + 1] == '"') {
          i++;
          characters++;
        } else {
          state = 3;
        }
      } else {
        characters++;
      }
    } else if (char == delimiter || char == '\n' || char == '\r') {
      characters = 0;
      state = 0;
      if (char == delimiter) {
        columns++;
      } else {
        rows++;
        columns = 1;
        if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
      }
    } else if (char == '"' && state == 0) {
      state = 2;
    } else if (state == 3 || char == '"') {
      throw const StatementExtractionException(
        'The CSV file has invalid quoting.',
      );
    } else {
      state = 1;
      characters++;
    }

    if (rows > maxRows ||
        columns > maxColumns ||
        characters > maxCellCharacters) {
      throw const StatementExtractionException(
        'The CSV file exceeds the row, column or cell limit.',
      );
    }
  }
  if (state == 2) {
    throw const StatementExtractionException(
      'The CSV file has an unterminated quoted cell.',
    );
  }
  final finalRecord =
      input.isNotEmpty && !input.endsWith('\n') && !input.endsWith('\r');
  if (rows + (finalRecord ? 1 : 0) > maxRows) {
    throw const StatementExtractionException(
      'The CSV file exceeds the row limit.',
    );
  }
}
