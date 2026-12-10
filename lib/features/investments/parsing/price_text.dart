import 'dart:convert';
import 'dart:typed_data';

import '../domain/price_file.dart';

/// A 12-character ISIN: country, nine alphanumerics, check digit.
final RegExp isinPattern = RegExp(r'^[A-Z]{2}[A-Z0-9]{9}[0-9]$');

/// The non-blank lines after a verified header, in file order.
///
/// Decodes UTF-8 (malformed bytes replaced), strips one leading BOM, then
/// throws [PriceFileException] for blank text, an HTML body or a header that
/// is not exactly [header] once each name is trimmed.
List<String> priceDataLines(
  Uint8List bytes, {
  required List<String> header,
  required String delimiter,
}) {
  var text = utf8.decode(bytes, allowMalformed: true);
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  if (text.trim().isEmpty) {
    throw const PriceFileException(PriceFileProblem.empty);
  }
  // Checked before the header: 404 pages and soft-404 home pages are HTML.
  if (text.trimLeft().startsWith('<')) {
    throw const PriceFileException(PriceFileProblem.htmlBody);
  }

  final lines = <String>[];
  for (var line in text.split('\n')) {
    if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
    if (line.trim().isEmpty) continue;
    lines.add(line);
  }
  // Text is not blank, so there is at least one non-blank line.
  final names = lines.first.split(delimiter).map((n) => n.trim()).toList();
  if (!_sameList(names, header)) {
    throw const PriceFileException(PriceFileProblem.badHeader);
  }
  return lines.sublist(1);
}

/// The index of [name] in [header]; throws [StateError] when absent (a bug
/// in a header constant, never a data problem).
int columnIndex(List<String> header, String name) {
  final index = header.indexOf(name);
  if (index < 0) throw StateError('Header constant lacks a column.');
  return index;
}

/// Parsed rows after the duplicate rule (card §4): rows sharing [key] that
/// are all equal collapse to the first; any difference drops every row of
/// that [group] and counts them in [ambiguous].
({List<PriceRow> rows, int ambiguous}) removeDuplicateRows(
  List<PriceRow> parsed, {
  required Object? Function(PriceRow row) key,
  required Object? Function(PriceRow row) group,
}) {
  final firstByKey = <Object?, PriceRow>{};
  final conflicting = <Object?>{};
  for (final row in parsed) {
    final first = firstByKey.putIfAbsent(key(row), () => row);
    if (first != row) conflicting.add(group(row));
  }

  final kept = <PriceRow>[];
  final seenKeys = <Object?>{};
  var ambiguous = 0;
  for (final row in parsed) {
    if (conflicting.contains(group(row))) {
      ambiguous++;
    } else if (seenKeys.add(key(row))) {
      kept.add(row);
    }
  }
  return (rows: kept, ambiguous: ambiguous);
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
