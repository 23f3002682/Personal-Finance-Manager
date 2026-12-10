part of 'mapped_sheet_parser.dart';

({StatementMetadata metadata, List<ImportIssue> issues}) _resolveMetadata({
  required SheetTable table,
  required int headerRowIndex,
  required int? lastTxRowIndex,
  required CsvMapping mapping,
  required Map<String, String> normalizedLabels,
  required bool hasBalanceColumn,
  required StatementType statementType,
  required StatementMetadata explicit,
  required StatementMetadata initialMetadata,
  required List<ParsedRow> orderedRows,
}) {
  final amountCollector = StatementMetadataCollector(initialMetadata);
  final foundDates = <String, LocalDate>{};
  final conflictedDates = <String>{};
  final labelAttemptedFields = <String>{};
  final dateIssues = <ImportIssue>[];

  final tableEnd = lastTxRowIndex ?? headerRowIndex;
  if (normalizedLabels.isNotEmpty) {
    for (var r = 0; r < table.rows.length; r++) {
      if (r >= headerRowIndex && r <= tableEnd) continue;
      final match = _matchMetadataLabelRow(table.rows[r], normalizedLabels);
      if (match == null) continue;
      labelAttemptedFields.add(match.field);
      if (match.field == 'periodStart' || match.field == 'periodEnd') {
        final parsedDate = parseStatementDate(
          match.valueText,
          order: mapping.dateOrder,
          twoDigitYearCentury: mapping.twoDigitYearCentury,
          allowTrailingTime: mapping.dateHasTime,
        );
        if (parsedDate == null) {
          dateIssues.add(
            ImportIssue(
              'invalid_metadata',
              'Printed ${match.field} value is invalid.',
            ),
          );
        } else {
          final previous = foundDates[match.field];
          if (previous != null && previous != parsedDate) {
            conflictedDates.add(match.field);
            dateIssues.add(
              ImportIssue(
                'contradictory_metadata',
                'Printed ${match.field} values disagree.',
              ),
            );
          }
          foundDates.putIfAbsent(match.field, () => parsedDate);
        }
      } else {
        final parsedAmount = _parseSheetMetadataAmount(
          match.valueText,
          field: match.field,
          statementType: statementType,
        );
        if (parsedAmount == null) {
          amountCollector.issues.add(
            ImportIssue(
              'invalid_metadata',
              'Printed ${match.field} value is invalid.',
            ),
          );
        } else {
          amountCollector.add(match.field, parsedAmount);
        }
      }
    }
  }

  final fromLabels = amountCollector.finish();
  LocalDate? resolveDate(String field, LocalDate? supplied) {
    final found = foundDates[field];
    if (supplied != null && found != null && supplied != found) {
      dateIssues.add(
        ImportIssue(
          'contradictory_metadata',
          'Explicit and printed $field disagree.',
        ),
      );
    }
    return supplied ?? (conflictedDates.contains(field) ? null : found);
  }

  var openingBalance = fromLabels.openingBalance;
  var closingBalance = fromLabels.closingBalance;
  var periodStart = resolveDate('periodStart', initialMetadata.periodStart);
  var periodEnd = resolveDate('periodEnd', initialMetadata.periodEnd);
  final derivedIssues = <ImportIssue>[];

  if (hasBalanceColumn && orderedRows.isNotEmpty) {
    final derived = _deriveMissingMetadata(
      orderedRows: orderedRows,
      statementType: statementType,
      labelAttemptedFields: labelAttemptedFields,
      openingBalance: openingBalance,
      closingBalance: closingBalance,
      periodStart: periodStart,
      periodEnd: periodEnd,
    );
    openingBalance = derived.openingBalance;
    closingBalance = derived.closingBalance;
    periodStart = derived.periodStart;
    periodEnd = derived.periodEnd;
    derivedIssues.addAll(derived.issues);
  }

  final sameAsExplicit =
      explicit.type == statementType &&
      openingBalance == explicit.openingBalance &&
      closingBalance == explicit.closingBalance &&
      fromLabels.totalDebits == explicit.totalDebits &&
      fromLabels.totalCredits == explicit.totalCredits &&
      periodStart == explicit.periodStart &&
      periodEnd == explicit.periodEnd;

  return (
    metadata: sameAsExplicit
        ? explicit
        : StatementMetadata(
            type: statementType,
            openingBalance: openingBalance,
            closingBalance: closingBalance,
            totalDebits: fromLabels.totalDebits,
            totalCredits: fromLabels.totalCredits,
            periodStart: periodStart,
            periodEnd: periodEnd,
          ),
    issues: [...amountCollector.issues, ...dateIssues, ...derivedIssues],
  );
}

/// A printed summary amount; null when invalid. An edge `Dr`/`Cr` marker
/// follows the statement's polarity for balances (D-043b: card `Dr` is owed,
/// so positive) and must name the total's own side for `totalDebits` /
/// `totalCredits`. Without a marker the value is parsed as before.
Money? _parseSheetMetadataAmount(
  String text, {
  required String field,
  required StatementType statementType,
}) {
  final trimmed = text.trim();
  final match = _sheetEdgeMarker.firstMatch(trimmed);
  if (match == null) return parseStatementAmount(text)?.value;
  final isDr =
      (match[1] ?? match[2] ?? match[3] ?? match[4])!.toUpperCase() == 'DR';
  final rest = trimmed.replaceRange(match.start, match.end, '').trim();
  if (rest.isEmpty) return null;
  final parsed = parseStatementAmount(rest);
  if (parsed == null || parsed.direction != null) return null;
  final value = parsed.value;
  switch (field) {
    case 'openingBalance' || 'closingBalance':
      final positive = statementType == StatementType.creditCard ? isDr : !isDr;
      return positive ? value : -value;
    case 'totalDebits':
      return isDr ? value : null;
    case 'totalCredits':
      return isDr ? null : value;
  }
  return null;
}

// Copied verbatim from `_cardEdgeMarker` in layout_table_metadata.dart.
final _sheetEdgeMarker = RegExp(
  r'^(?:\((DR|CR)\)|(DR|CR)\.?(?![A-Za-z]))\s*|\s*(?:\((DR|CR)\)|(?<![A-Za-z])(DR|CR)\.?)$',
  caseSensitive: false,
);

({
  Money? openingBalance,
  Money? closingBalance,
  LocalDate? periodStart,
  LocalDate? periodEnd,
  List<ImportIssue> issues,
})
_deriveMissingMetadata({
  required List<ParsedRow> orderedRows,
  required StatementType statementType,
  required Set<String> labelAttemptedFields,
  required Money? openingBalance,
  required Money? closingBalance,
  required LocalDate? periodStart,
  required LocalDate? periodEnd,
}) {
  var opening = openingBalance;
  var closing = closingBalance;
  var start = periodStart;
  var end = periodEnd;
  final issues = <ImportIssue>[];

  ImportIssue derivedIssue(String field, String label) => ImportIssue(
    'derived_$field',
    '$label was derived from the rows, not printed on the statement.',
    blocking: false,
  );

  if (opening == null && !labelAttemptedFields.contains('openingBalance')) {
    final first = orderedRows.first;
    if (first.amount != null &&
        first.amount!.isPositive &&
        first.direction != null &&
        first.runningBalance != null) {
      final increases = statementType == StatementType.creditCard
          ? first.direction == EntryDirection.debit
          : first.direction == EntryDirection.credit;
      try {
        opening = increases
            ? first.runningBalance! - first.amount!
            : first.runningBalance! + first.amount!;
        issues.add(derivedIssue('openingBalance', 'Opening balance'));
      } on RangeError {
        // Leave null on 64-bit overflow so reconciliation reports it.
      }
    }
  }

  if (closing == null && !labelAttemptedFields.contains('closingBalance')) {
    final lastBalance = orderedRows.last.runningBalance;
    if (lastBalance != null) {
      closing = lastBalance;
      issues.add(derivedIssue('closingBalance', 'Closing balance'));
    }
  }

  LocalDate? minDate;
  LocalDate? maxDate;
  for (final row in orderedRows) {
    final d = row.date;
    if (d == null) continue;
    if (minDate == null || d.isBefore(minDate)) minDate = d;
    if (maxDate == null || d.isAfter(maxDate)) maxDate = d;
  }
  if (start == null &&
      !labelAttemptedFields.contains('periodStart') &&
      minDate != null) {
    start = minDate;
    issues.add(derivedIssue('periodStart', 'Period start'));
  }
  if (end == null &&
      !labelAttemptedFields.contains('periodEnd') &&
      maxDate != null) {
    end = maxDate;
    issues.add(derivedIssue('periodEnd', 'Period end'));
  }
  return (
    openingBalance: opening,
    closingBalance: closing,
    periodStart: start,
    periodEnd: end,
    issues: issues,
  );
}

({String field, String valueText})? _matchMetadataLabelRow(
  List<String> row,
  Map<String, String> normalizedLabels,
) {
  final firstIdx = row.indexWhere((c) => c.trim().isNotEmpty);
  if (firstIdx == -1) return null;

  final cell = row[firstIdx].trim();
  String? field;
  var inlineValue = '';

  final exactKey = CsvMapping.normalizeLabel(cell);
  if (normalizedLabels.containsKey(exactKey)) {
    field = normalizedLabels[exactKey];
  } else {
    final colonIndex = cell.indexOf(':');
    if (colonIndex >= 0) {
      final prefixKey = CsvMapping.normalizeLabel(
        cell.substring(0, colonIndex),
      );
      if (normalizedLabels.containsKey(prefixKey)) {
        field = normalizedLabels[prefixKey];
        inlineValue = cell.substring(colonIndex + 1).trim();
      } else {
        final collapsed = _normalizeHeaderCell(cell);
        for (final entry in normalizedLabels.entries) {
          if (entry.key.contains(':') &&
              collapsed.startsWith('${entry.key}:')) {
            field = entry.value;
            final afterColon = _findColonAfterPrefix(cell, entry.key);
            if (afterColon >= 0) {
              inlineValue = cell.substring(afterColon + 1).trim();
            }
            break;
          }
        }
      }
    }
  }

  if (field == null) return null;

  var valueText = inlineValue;
  if (valueText.isEmpty) {
    for (var j = firstIdx + 1; j < row.length; j++) {
      final next = row[j].trim();
      if (next.isNotEmpty) {
        valueText = next;
        break;
      }
    }
  }
  return (field: field, valueText: valueText);
}

int _findColonAfterPrefix(String cell, String normalizedLabel) {
  final targetColons = normalizedLabel.split(':').length;
  var seen = 0;
  for (var i = 0; i < cell.length; i++) {
    if (cell[i] == ':' && ++seen == targetColons) return i;
  }
  return -1;
}
