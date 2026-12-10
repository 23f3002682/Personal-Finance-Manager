import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../../core/dates/local_date.dart';
import '../parsing/sheet_table.dart';
import 'pdf_text_extractor.dart';

part 'xlsx_cells.dart';

const _maxZipEntries = 500;
const _maxEntryBytes = 20 * 1024 * 1024;
const _maxTotalDecompressedBytes = 50 * 1024 * 1024;
const _relsNs =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

const _badWorkbook = StatementExtractionException(
  'This file is not a readable Excel workbook.',
);
const _malformedOrTooLarge = StatementExtractionException(
  'This workbook is too large or malformed.',
);
const _unimportableText = StatementExtractionException(
  'The file contains characters that cannot be imported.',
);
const _badDate = StatementExtractionException(
  'The workbook contains an invalid date.',
);

/// Default largest XLSX file readXlsx accepts.
const int maxXlsxFileBytes = 5 * 1024 * 1024;

/// Reads an XLSX workbook into a [SheetTable] of trimmed strings.
SheetTable readXlsx(
  Uint8List bytes, {
  String? sheetName,
  int maxBytes = maxXlsxFileBytes,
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

  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } on Object {
    throw _badWorkbook;
  }
  if (archive.files.length > _maxZipEntries) throw _malformedOrTooLarge;

  final files = <String, ArchiveFile>{
    for (final entry in archive.files)
      if (entry.isFile) entry.name: entry,
  };
  final reader = _ZipEntryReader(files);

  final workbookDoc = reader.readXml('xl/workbook.xml');
  final relsDoc = reader.readXml('xl/_rels/workbook.xml.rels');
  if (workbookDoc == null || relsDoc == null) throw _badWorkbook;

  final workbook = _parseWorkbook(workbookDoc);
  final rels = _parseRelationships(relsDoc);
  final sharedStringsDoc = reader.readXml('xl/sharedStrings.xml');
  final sharedStrings = sharedStringsDoc == null
      ? const <String>[]
      : _parseSharedStrings(sharedStringsDoc);
  final stylesDoc = reader.readXml('xl/styles.xml');
  final dateStyles = stylesDoc == null
      ? const <bool>[]
      : _parseDateStyles(stylesDoc);

  SheetTable loadSheet(String rId) {
    final path = rels[rId];
    final sheetDoc = path == null ? null : reader.readXml(path);
    if (sheetDoc == null) throw _badWorkbook;
    final table = _parseSheet(
      sheetDoc,
      sharedStrings: sharedStrings,
      dateStyles: dateStyles,
      date1904: workbook.date1904,
      maxRows: maxRows,
      maxColumns: maxColumns,
      maxCellCharacters: maxCellCharacters,
    );
    // Every cell (shared, inline or formatted) is checked before the table
    // leaves the reader; backups refuse such text (P2-5).
    for (final row in table.rows) {
      if (!row.every(isImportableSheetText)) throw _unimportableText;
    }
    return table;
  }

  if (sheetName != null) {
    final target = workbook.sheets
        .where((s) => s.name == sheetName)
        .firstOrNull;
    if (target == null) {
      throw StatementExtractionException(
        'The sheet "$sheetName" was not found.',
      );
    }
    return loadSheet(target.rId);
  }

  for (final sheet in workbook.sheets) {
    final table = loadSheet(sheet.rId);
    if (table.rows.isNotEmpty) return table;
  }
  return SheetTable(const []);
}

final class _ZipEntryReader {
  _ZipEntryReader(this._files);

  final Map<String, ArchiveFile> _files;
  int _totalDecompressedBytes = 0;

  XmlDocument? readXml(String path) {
    final entry = _files[path];
    if (entry == null) return null;

    if (entry.size < 0 ||
        entry.size > _maxEntryBytes ||
        _totalDecompressedBytes + entry.size > _maxTotalDecompressedBytes) {
      throw _malformedOrTooLarge;
    }

    final budget = math.min(
      _maxEntryBytes,
      _maxTotalDecompressedBytes - _totalDecompressedBytes,
    );
    final output = _BoundedOutputStream(budget);
    try {
      entry.writeContent(output);
    } on StatementExtractionException {
      rethrow;
    } on Object {
      throw _malformedOrTooLarge;
    }
    final rawBytes = output.getBytes();
    _totalDecompressedBytes += rawBytes.length;

    final String text;
    try {
      final offset =
          rawBytes.length >= 3 &&
              rawBytes[0] == 0xEF &&
              rawBytes[1] == 0xBB &&
              rawBytes[2] == 0xBF
          ? 3
          : 0;
      text = const Utf8Decoder(allowMalformed: false).convert(rawBytes, offset);
    } on FormatException {
      throw _badWorkbook;
    }

    if (_doctypePattern.hasMatch(text)) throw _badWorkbook;
    try {
      final document = XmlDocument.parse(text);
      if (document.doctypeElement != null) throw _badWorkbook;
      return document;
    } on StatementExtractionException {
      rethrow;
    } on Object {
      throw _badWorkbook;
    }
  }
}

final _doctypePattern = RegExp(r'<!doctype\b', caseSensitive: false);

final class _BoundedOutputStream extends OutputStream {
  _BoundedOutputStream(this._maxBytes)
    : _inner = OutputMemoryStream(),
      super(byteOrder: ByteOrder.littleEndian);

  final int _maxBytes;
  final OutputMemoryStream _inner;

  @override
  int get length => _inner.length;

  void _checkAdd(int count) {
    if (count < 0 || length + count > _maxBytes) throw _malformedOrTooLarge;
  }

  @override
  void clear() => _inner.clear();

  @override
  void flush() => _inner.flush();

  @override
  Uint8List getBytes() => _inner.getBytes();

  @override
  Uint8List subset(int start, [int? end]) => _inner.subset(start, end);

  @override
  void writeByte(int value) {
    _checkAdd(1);
    _inner.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _checkAdd(length ?? bytes.length);
    _inner.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _checkAdd(stream.length);
    _inner.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _checkAdd(count);
    _inner.writeBackReference(distance, count);
  }
}

typedef _WorkbookMeta = ({
  bool date1904,
  List<({String name, String rId})> sheets,
});

_WorkbookMeta _parseWorkbook(XmlDocument doc) {
  final root = doc.rootElement;
  final workbookPr = root
      .findAllElements('workbookPr', namespaceUri: '*')
      .firstOrNull;
  final date1904Attr = workbookPr?.getAttribute('date1904')?.toLowerCase();
  final date1904 = date1904Attr == '1' || date1904Attr == 'true';

  final sheets = <({String name, String rId})>[];
  for (final element in root.findAllElements('sheet', namespaceUri: '*')) {
    final name = element.getAttribute('name');
    final rId =
        element.getAttribute('id', namespaceUri: _relsNs) ??
        element.getAttribute('id', namespaceUri: '*');
    if (name == null || rId == null || rId.isEmpty) throw _badWorkbook;
    sheets.add((name: name, rId: rId));
  }
  if (sheets.isEmpty) throw _badWorkbook;
  return (date1904: date1904, sheets: sheets);
}

Map<String, String> _parseRelationships(XmlDocument doc) {
  final result = <String, String>{};
  for (final rel in doc.rootElement.findAllElements(
    'Relationship',
    namespaceUri: '*',
  )) {
    final id = rel.getAttribute('Id');
    final target = rel.getAttribute('Target');
    final targetMode = rel.getAttribute('TargetMode');
    if (id == null ||
        id.isEmpty ||
        target == null ||
        target.isEmpty ||
        targetMode?.toLowerCase() == 'external') {
      continue;
    }
    final resolved = _resolveXlTarget(target);
    if (resolved != null) result[id] = resolved;
  }
  return result;
}

String? _resolveXlTarget(String target) {
  var path = target.replaceAll('\\', '/');
  if (path.startsWith('/')) {
    path = path.substring(1);
  } else if (!path.startsWith('xl/')) {
    path = 'xl/$path';
  }
  final normalized = <String>[];
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (normalized.isEmpty) return null;
      normalized.removeLast();
    } else {
      normalized.add(segment);
    }
  }
  return normalized.isEmpty ? null : normalized.join('/');
}

List<String> _parseSharedStrings(XmlDocument doc) => [
  for (final si in doc.rootElement.findAllElements('si', namespaceUri: '*'))
    _collectRichText(si),
];

String _collectRichText(XmlElement container) {
  final buffer = StringBuffer();
  for (final child in container.childElements) {
    if (child.localName == 't') {
      buffer.write(child.innerText);
    } else if (child.localName == 'r') {
      for (final runChild in child.childElements) {
        if (runChild.localName == 't') buffer.write(runChild.innerText);
      }
    }
  }
  return buffer.toString();
}

List<bool> _parseDateStyles(XmlDocument doc) {
  final customFormats = <int, String>{};
  for (final fmt in doc.rootElement.findAllElements(
    'numFmt',
    namespaceUri: '*',
  )) {
    final id = int.tryParse(fmt.getAttribute('numFmtId') ?? '');
    final code = fmt.getAttribute('formatCode');
    if (id != null && code != null) customFormats[id] = code;
  }
  final cellXfs = doc.rootElement
      .findElements('cellXfs', namespaceUri: '*')
      .firstOrNull;
  if (cellXfs == null) return const <bool>[];
  return [
    for (final xf in cellXfs.findElements('xf', namespaceUri: '*'))
      _isDateNumFmt(
        int.tryParse(xf.getAttribute('numFmtId') ?? '0') ?? 0,
        customFormats,
      ),
  ];
}

bool _isDateNumFmt(int numFmtId, Map<int, String> customFormats) {
  if ((numFmtId >= 14 && numFmtId <= 22) ||
      (numFmtId >= 45 && numFmtId <= 47)) {
    return true;
  }
  final code = customFormats[numFmtId];
  if (code == null) return false;
  final stripped = code
      .replaceAll(_quotedLiteralPattern, '')
      .replaceAll(_bracketSectionPattern, '');
  return _dateTokenPattern.hasMatch(stripped);
}

final _quotedLiteralPattern = RegExp(r'"[^"]*"');
final _bracketSectionPattern = RegExp(r'\[[^\]]*\]');
final _dateTokenPattern = RegExp(r'[yd]', caseSensitive: false);
