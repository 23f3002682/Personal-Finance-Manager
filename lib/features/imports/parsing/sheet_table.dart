import 'dart:math' as math;

/// Rows of trimmed cell strings from a CSV/XLSX export. Never doubles.
final class SheetTable {
  /// Creates an unmodifiable deep copy of [rows].
  SheetTable(List<List<String>> rows)
    : rows = List<List<String>>.unmodifiable([
        for (final row in rows) List<String>.unmodifiable(row),
      ]);

  final List<List<String>> rows;
}

/// Index of the first row within the first [searchRows] rows that contains a
/// cell equal (case-insensitive, whitespace-collapsed, trimmed) to every
/// name in [requiredHeaders]; null when none does.
int? findHeaderRow(
  SheetTable table,
  Iterable<String> requiredHeaders, {
  int searchRows = 50,
}) {
  if (searchRows < 0) {
    throw ArgumentError.value(
      searchRows,
      'searchRows',
      'must be non-negative.',
    );
  }
  final required = <String>{
    for (final header in requiredHeaders) _normalizeHeaderCell(header),
  };
  if (required.isEmpty) {
    throw ArgumentError.value(
      requiredHeaders,
      'requiredHeaders',
      'must not be empty.',
    );
  }
  final limit = math.min(searchRows, table.rows.length);
  for (var i = 0; i < limit; i++) {
    final cells = <String>{
      for (final cell in table.rows[i]) _normalizeHeaderCell(cell),
    };
    if (required.every(cells.contains)) {
      return i;
    }
  }
  return null;
}

/// False when [text] holds U+0000 or a lone UTF-16 surrogate (backups refuse both).
bool isImportableSheetText(String text) {
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit == 0) return false;
    if (unit < 0xD800 || unit > 0xDFFF) continue;
    // A high surrogate (D800..DBFF) must be followed by a low one (DC00..DFFF).
    if (unit > 0xDBFF || i + 1 >= text.length) return false;
    final next = text.codeUnitAt(i + 1);
    if (next < 0xDC00 || next > 0xDFFF) return false;
    i++;
  }
  return true;
}

String _normalizeHeaderCell(String value) =>
    value.trim().replaceAll(_whitespaceRun, ' ').toLowerCase();

final _whitespaceRun = RegExp(r'\s+');
