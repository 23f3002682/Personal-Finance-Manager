import 'dart:math' as math;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import '../domain/csv_mapping.dart';
import '../domain/statement_models.dart';
import 'header_vocabulary.dart';
import 'sheet_table.dart';
import 'statement_cells.dart';
import 'statement_values.dart';

part 'mapped_sheet_metadata.dart';

/// Parses a sheet with a saved mapping. Never throws for bad rows: problems are
/// reported as [ImportIssue]s.
ParsedStatement parseMappedSheet(
  SheetTable table,
  CsvMapping mapping, {
  required StatementType statementType,
  required String parserId,
  StatementMetadata explicit = const StatementMetadata(),
}) {
  final initialMetadata = _withStatementType(explicit, statementType);
  ParsedStatement fail(String code, String message) => ParsedStatement(
    parserId: parserId,
    metadata: initialMetadata,
    rows: const [],
    issues: [ImportIssue(code, message)],
  );

  final validated = _validateMapping(mapping);
  if (validated.error != null) {
    return fail('invalid_mapping', validated.error!);
  }
  final valid = validated.value!;
  final mappedColumns = valid.columns;

  final headerRowIndex = findHeaderRow(table, mappedColumns.values);
  if (headerRowIndex == null) {
    return fail(
      'header_not_found',
      'Could not find a header row containing every mapped column.',
    );
  }

  final headerRow = table.rows[headerRowIndex];
  final fieldIndices = _mapHeaderIndices(headerRow, mappedColumns);
  if (fieldIndices == null) {
    return fail(
      'ambiguous_header',
      'A mapped column name appears more than once in the header row.',
    );
  }

  final parsed = _parseTableRows(
    table: table,
    headerRowIndex: headerRowIndex,
    headerRow: headerRow,
    fieldIndices: fieldIndices,
    mapping: mapping,
    separateAmounts: valid.separateAmounts,
    unsignedDirection: valid.unsignedDirection,
    statementType: statementType,
  );
  final ordered = orderStatementRows(
    parsed.rows,
    newestFirst: mapping.newestFirst,
  );

  final metadataResult = _resolveMetadata(
    table: table,
    headerRowIndex: headerRowIndex,
    lastTxRowIndex: parsed.lastTxRowIndex,
    mapping: mapping,
    normalizedLabels: valid.normalizedLabels,
    hasBalanceColumn: mappedColumns.containsKey('balance'),
    statementType: statementType,
    explicit: explicit,
    initialMetadata: initialMetadata,
    orderedRows: ordered,
  );

  return ParsedStatement(
    parserId: parserId,
    metadata: metadataResult.metadata,
    rows: ordered,
    issues: [
      ...metadataResult.issues,
      if (ordered.isEmpty)
        const ImportIssue('no_rows', 'No transaction rows were found.'),
    ],
  );
}

/// Suggests a [CsvMapping] by scanning the first 50 rows of [table] for the
/// first unambiguous header containing `date`, `narration`, and `amount` (or
/// both `debit` and `credit`).
CsvMapping? suggestMapping(SheetTable table) {
  final limit = math.min(50, table.rows.length);
  for (var r = 0; r < limit; r++) {
    final mapped = <String, String>{};
    var duplicateField = false;
    for (final cell in table.rows[r]) {
      final norm = _normalizeHeaderCell(cell);
      if (norm.isEmpty) continue;
      final field = statementHeaderSynonyms[norm];
      if (field == null || field == 'ignore') continue;
      if (mapped.containsKey(field)) {
        duplicateField = true;
      } else {
        mapped[field] = cell;
      }
    }

    final hasAmount = mapped.containsKey('amount');
    final hasDebit = mapped.containsKey('debit');
    final hasCredit = mapped.containsKey('credit');
    final hasSeparate = hasDebit && hasCredit;
    if (!mapped.containsKey('date') || !mapped.containsKey('narration')) {
      continue;
    }
    if (hasAmount && (hasDebit || hasCredit)) return null;
    if (!hasAmount && !hasSeparate) continue;
    if (mapped.length < 3) continue;
    if (duplicateField) return null;

    return CsvMapping(
      dateColumn: mapped['date']!,
      narrationColumn: mapped['narration']!,
      debitColumn: hasSeparate ? mapped['debit'] : null,
      creditColumn: hasSeparate ? mapped['credit'] : null,
      amountColumn: hasAmount ? mapped['amount'] : null,
      directionColumn: hasAmount ? mapped['direction'] : null,
      balanceColumn: mapped['balance'],
      referenceColumn: mapped['reference'],
    );
  }
  return null;
}

StatementMetadata _withStatementType(
  StatementMetadata explicit,
  StatementType statementType,
) => explicit.type == statementType
    ? explicit
    : StatementMetadata(
        type: statementType,
        openingBalance: explicit.openingBalance,
        closingBalance: explicit.closingBalance,
        totalDebits: explicit.totalDebits,
        totalCredits: explicit.totalCredits,
        periodStart: explicit.periodStart,
        periodEnd: explicit.periodEnd,
      );

typedef _ValidatedMapping = ({
  Map<String, String> columns,
  bool separateAmounts,
  EntryDirection? unsignedDirection,
  Map<String, String> normalizedLabels,
});

({String? error, _ValidatedMapping? value}) _validateMapping(
  CsvMapping mapping,
) {
  ({String? error, _ValidatedMapping? value}) fail(String message) =>
      (error: message, value: null);

  final columns = <String, String>{
    'date': mapping.dateColumn.trim(),
    'narration': mapping.narrationColumn.trim(),
    if (mapping.debitColumn != null) 'debit': mapping.debitColumn!.trim(),
    if (mapping.creditColumn != null) 'credit': mapping.creditColumn!.trim(),
    if (mapping.amountColumn != null) 'amount': mapping.amountColumn!.trim(),
    if (mapping.directionColumn != null)
      'direction': mapping.directionColumn!.trim(),
    if (mapping.balanceColumn != null) 'balance': mapping.balanceColumn!.trim(),
    if (mapping.referenceColumn != null)
      'reference': mapping.referenceColumn!.trim(),
  };

  final hasAmount = columns.containsKey('amount');
  final hasDebit = columns.containsKey('debit');
  final hasCredit = columns.containsKey('credit');
  final normalizedNames = columns.values.map(_normalizeHeaderCell).toSet();
  final century = mapping.twoDigitYearCentury;

  if (columns.values.any((v) => v.isEmpty) ||
      normalizedNames.length != columns.length ||
      hasAmount == (hasDebit || hasCredit) ||
      (!hasAmount && (!hasDebit || !hasCredit)) ||
      (columns.containsKey('direction') && !hasAmount) ||
      (century != null &&
          (century < 0 || century > 9900 || century % 100 != 0))) {
    return fail(
      'Map unique columns and choose amount OR both debit/credit columns.',
    );
  }

  final EntryDirection? unsignedDirection;
  switch (mapping.unsignedAmountMeans) {
    case null:
      unsignedDirection = null;
    case 'debit' || 'credit':
      if (!hasAmount) {
        return fail('unsignedAmountMeans requires an amountColumn.');
      }
      unsignedDirection = mapping.unsignedAmountMeans == 'debit'
          ? EntryDirection.debit
          : EntryDirection.credit;
    default:
      return fail('unsignedAmountMeans must be debit, credit or null.');
  }

  try {
    return (
      error: null,
      value: (
        columns: columns,
        separateAmounts: hasDebit && hasCredit,
        unsignedDirection: unsignedDirection,
        normalizedLabels: CsvMapping.normalizeMetadataLabels(
          mapping.metadataLabels,
        ),
      ),
    );
  } on FormatException catch (e) {
    return fail(e.message);
  }
}

Map<String, int>? _mapHeaderIndices(
  List<String> headerRow,
  Map<String, String> mappedColumns,
) {
  final normalized = [for (final cell in headerRow) _normalizeHeaderCell(cell)];
  final indices = <String, int>{};
  for (final entry in mappedColumns.entries) {
    final target = _normalizeHeaderCell(entry.value);
    var found = -1;
    for (var c = 0; c < normalized.length; c++) {
      if (normalized[c] != target) continue;
      if (found >= 0) return null;
      found = c;
    }
    indices[entry.key] = found;
  }
  return indices;
}

({List<ParsedRow> rows, int? lastTxRowIndex}) _parseTableRows({
  required SheetTable table,
  required int headerRowIndex,
  required List<String> headerRow,
  required Map<String, int> fieldIndices,
  required CsvMapping mapping,
  required bool separateAmounts,
  required EntryDirection? unsignedDirection,
  required StatementType statementType,
}) {
  final dateCol = fieldIndices['date']!;
  int? lastTxRowIndex;
  for (var r = headerRowIndex + 1; r < table.rows.length; r++) {
    final row = table.rows[r];
    final dateText = dateCol < row.length ? row[dateCol].trim() : '';
    if (dateText.isEmpty) continue;
    final parsedDate = parseStatementDate(
      dateText,
      order: mapping.dateOrder,
      twoDigitYearCentury: mapping.twoDigitYearCentury,
      allowTrailingTime: mapping.dateHasTime,
    );
    if (parsedDate != null) lastTxRowIndex = r;
  }

  final rows = <ParsedRow>[];
  if (lastTxRowIndex == null) return (rows: rows, lastTxRowIndex: null);

  final headerRawKeys = _buildHeaderRawKeys(headerRow);
  for (var r = headerRowIndex + 1; r <= lastTxRowIndex; r++) {
    final row = table.rows[r];
    if (row.every((cell) => cell.trim().isEmpty)) continue;
    final raw = <String, String>{};
    for (var c = 0; c < headerRawKeys.length; c++) {
      raw[headerRawKeys[c]] = c < row.length ? row[c] : '';
    }
    var hasExtraCells = false;
    for (var c = headerRawKeys.length; c < row.length; c++) {
      if (row[c].trim().isNotEmpty) {
        raw['sheet:#$c'] = row[c];
        hasExtraCells = true;
      }
    }
    for (final entry in fieldIndices.entries) {
      raw[entry.key] = entry.value < row.length ? row[entry.value] : '';
    }
    rows.add(
      statementRow(
        raw,
        ordinal: rows.length,
        separateAmounts: separateAmounts,
        dateOrder: mapping.dateOrder,
        twoDigitYearCentury: mapping.twoDigitYearCentury,
        dateHasTime: mapping.dateHasTime,
        unsignedAmountMeans: unsignedDirection,
        sourceLine: r + 1,
        statementType: statementType,
        extraIssues: [
          if (hasExtraCells)
            ImportIssue(
              'extra_cells',
              'Row has non-empty cells beyond the header columns.',
              rowOrdinal: rows.length,
              blocking: false,
            ),
        ],
      ),
    );
  }
  return (rows: rows, lastTxRowIndex: lastTxRowIndex);
}

List<String> _buildHeaderRawKeys(List<String> headerRow) {
  final trimmed = [for (final cell in headerRow) cell.trim()];
  final counts = <String, int>{};
  for (final text in trimmed) {
    if (text.isNotEmpty) counts[text] = (counts[text] ?? 0) + 1;
  }
  final keys = <String>[];
  final used = <String>{};
  for (var c = 0; c < trimmed.length; c++) {
    final text = trimmed[c];
    final candidate = 'sheet:$text';
    final key =
        (text.isEmpty || (counts[text] ?? 0) > 1 || used.contains(candidate))
        ? 'sheet:#$c'
        : candidate;
    used.add(key);
    keys.add(key);
  }
  return keys;
}

String _normalizeHeaderCell(String value) =>
    value.trim().replaceAll(_whitespaceRun, ' ').toLowerCase();

final _whitespaceRun = RegExp(r'\s+');
