import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'pdf_text_extractor.dart';
import 'xlsx_reader.dart' show maxXlsxFileBytes;

/// Statement file kind inferred from magic bytes rather than filename suffix.
enum SourceKind { pdf, xlsx, legacyXls, html, binary, text }

/// Sniffs [bytes] by magic bytes and container structure.
SourceKind sniffSource(Uint8List bytes) {
  if (bytes.isEmpty) {
    throw const StatementExtractionException('The selected file is empty.');
  }
  if (_startsWith(bytes, _pdfMagic)) {
    return SourceKind.pdf;
  }
  if (_startsWith(bytes, _zipMagic)) {
    return _sniffZip(bytes);
  }
  if (_startsWith(bytes, _ole2Magic)) {
    return SourceKind.legacyXls;
  }
  // UTF-16 text holds NUL bytes, so it is recognised before the binary check.
  if (_startsWith(bytes, _utf16LeBom) || _startsWith(bytes, _utf16BeBom)) {
    return SourceKind.text;
  }
  if (_looksBinary(bytes)) {
    return SourceKind.binary;
  }
  if (_looksLikeHtml(bytes)) {
    return SourceKind.html;
  }
  return SourceKind.text;
}

/// True for a known image or archive signature, or a NUL byte in the first
/// [_nulWindow] bytes (text files never hold one).
bool _looksBinary(Uint8List bytes) {
  for (final signature in _binaryMagics) {
    if (_startsWith(bytes, signature)) return true;
  }
  if (_startsWith(bytes, _riffMagic) &&
      bytes.length >= 12 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true; // WebP
  }
  final end = bytes.length < _nulWindow ? bytes.length : _nulWindow;
  for (var i = 0; i < end; i++) {
    if (bytes[i] == 0x00) return true;
  }
  return false;
}

SourceKind _sniffZip(Uint8List bytes) {
  // Too large to read as XLSX anyway: let readXlsx refuse it without decoding.
  if (bytes.length > maxXlsxFileBytes) return SourceKind.xlsx;
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    final hasWorkbook = archive.files.any(
      (entry) => entry.isFile && entry.name == 'xl/workbook.xml',
    );
    if (hasWorkbook) {
      return SourceKind.xlsx;
    }
  } on Object {
    // Fall through to the non-workbook ZIP error below.
  }
  throw const StatementExtractionException(
    'This file is a ZIP archive but not an Excel workbook.',
  );
}

bool _looksLikeHtml(Uint8List bytes) {
  var offset = 0;
  if (_startsWith(bytes, _utf8Bom)) {
    offset = _utf8Bom.length;
  }
  while (offset < bytes.length && _isAsciiWhitespace(bytes[offset])) {
    offset++;
  }
  if (offset >= bytes.length) return false;

  const maxPrefix = 14; // length of "<!doctype html"
  final end = offset + maxPrefix <= bytes.length
      ? offset + maxPrefix
      : bytes.length;
  final codes = <int>[];
  for (var i = offset; i < end; i++) {
    final b = bytes[i];
    if (b >= 0x80) break;
    codes.add(b >= 0x41 && b <= 0x5A ? b + 0x20 : b);
  }
  final prefix = String.fromCharCodes(codes);
  return prefix.startsWith('<!doctype html') ||
      prefix.startsWith('<html') ||
      prefix.startsWith('<table');
}

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _isAsciiWhitespace(int byte) =>
    byte == 0x20 ||
    byte == 0x09 ||
    byte == 0x0A ||
    byte == 0x0B ||
    byte == 0x0C ||
    byte == 0x0D;

const _pdfMagic = <int>[0x25, 0x50, 0x44, 0x46]; // %PDF
const _zipMagic = <int>[0x50, 0x4B, 0x03, 0x04]; // PK\x03\x04
const _ole2Magic = <int>[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
const _utf8Bom = <int>[0xEF, 0xBB, 0xBF];
const _utf16LeBom = <int>[0xFF, 0xFE];
const _utf16BeBom = <int>[0xFE, 0xFF];
const _riffMagic = <int>[
  0x52,
  0x49,
  0x46,
  0x46,
]; // RIFF (WebP when 'WEBP' follows)
const _nulWindow = 8192;
const _binaryMagics = <List<int>>[
  [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], // PNG
  [0xFF, 0xD8, 0xFF], // JPEG
  [0x47, 0x49, 0x46, 0x38], // GIF
  [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], // 7-Zip
  [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07], // RAR
  [0x1F, 0x8B], // GZIP
];
