import 'dart:math' as math;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import '../domain/extracted_document.dart';
import '../domain/pdf_layout.dart';
import '../domain/statement_models.dart';
import 'header_vocabulary.dart';
import 'statement_cells.dart';
import 'statement_values.dart';
import 'table_start.dart';

part 'layout_table_classify.dart';
part 'layout_table_leading.dart';
part 'layout_table_metadata.dart';
part 'layout_table_rows.dart';
part 'layout_table_summary.dart';

/// Parses [doc] using a saved [PdfLayout] without throwing for malformed rows.
///
/// When [tableStart] is given, every line before and including it (earlier
/// pages too) is outside the table: it is only scanned for summary labels.
/// Throws [ArgumentError] when [tableStart] is not a line of [doc].
ParsedStatement parseWithLayout(
  ExtractedDocument doc,
  PdfLayout layout, {
  required String parserId,
  StatementMetadata explicit = const StatementMetadata(),
  TableStart? tableStart,
}) {
  if (tableStart != null) _checkTableStart(doc, tableStart);
  final initialMetadata = _withStatementType(explicit, layout.statementType);
  if (!doc.hasTextLayer) {
    return ParsedStatement(
      parserId: parserId,
      metadata: initialMetadata,
      rows: const [],
      issues: const [
        ImportIssue(
          'unsupported_scan',
          'Every page needs a supported text layer; OCR is not available.',
        ),
      ],
    );
  }

  final columns = [...layout.columns]
    ..sort((a, b) {
      final byLeft = a.left.compareTo(b.left);
      if (byLeft != 0) return byLeft;
      final byRight = a.right.compareTo(b.right);
      return byRight != 0 ? byRight : a.field.index.compareTo(b.field.index);
    });
  final dateColIndex = columns.indexWhere((c) => c.field == LayoutField.date);
  final separateAmounts = columns.any(
    (c) => c.field == LayoutField.debit || c.field == LayoutField.credit,
  );
  final unsignedDirection = switch (layout.unsignedAmountMeans) {
    'debit' => EntryDirection.debit,
    'credit' => EntryDirection.credit,
    _ => null,
  };
  final maxHeaderWords = _computeMaxPhraseWords(layout.headerSynonyms.keys);
  final summaryMatchers = _buildSummaryMatchers(layout.summaryLabels);
  final summaryCollector = _LayoutMetadataCollector(
    initialMetadata: initialMetadata,
    explicit: explicit,
    layout: layout,
  );

  final rows = <ParsedRow>[];
  final pageIssues = <ImportIssue>[];
  final unattachedCounts = <({int pageNumber, int count})>[];
  final edgeAmountCounts = <({int pageNumber, int count})>[];

  for (final page in doc.pages) {
    if (page.lines.isEmpty) {
      pageIssues.add(
        ImportIssue(
          'empty_page',
          'Page ${page.pageNumber} has no text lines.',
          blocking: false,
        ),
      );
      continue;
    }

    final classified = [
      for (final line in page.lines)
        _classifyLine(
          line,
          columns: columns,
          dateColIndex: dateColIndex,
          layout: layout,
          maxHeaderWords: maxHeaderWords,
          summaryMatchers: summaryMatchers,
        ),
    ];

    final preTableCount = _preTableLineCount(page, tableStart);
    int? firstTxIndex;
    int? lastTxIndex;
    for (var i = preTableCount; i < classified.length; i++) {
      if (classified[i].isTxStart) {
        firstTxIndex ??= i;
        lastTxIndex = i;
      }
    }

    _PendingRow? pending;
    void flushPending() {
      final item = pending;
      if (item == null) return;
      rows.add(
        statementRow(
          item.cells,
          ordinal: rows.length,
          separateAmounts: separateAmounts,
          dateOrder: layout.dateOrder,
          twoDigitYearCentury: layout.twoDigitYearCentury,
          dateHasTime: layout.dateHasTime,
          unsignedAmountMeans: unsignedDirection,
          sourcePage: item.page,
          sourceLine: item.line,
          statementType: layout.statementType,
          extraIssues: [
            for (final issue in item.issues)
              ImportIssue(
                issue.code,
                issue.message,
                rowOrdinal: rows.length,
                blocking: issue.blocking,
              ),
          ],
        ),
      );
      pending = null;
    }

    final leading = _findLeadingLines(
      classified,
      preTableCount: preTableCount,
      summaryMatchers: summaryMatchers,
    );

    var unattachedCount = 0;
    var edgeAmountCount = 0;
    for (var i = 0; i < classified.length; i++) {
      final item = classified[i];
      if (item.isHeader) {
        flushPending();
        continue;
      }
      if (leading.leadingIndices.contains(i)) continue;

      if (i < preTableCount || firstTxIndex == null || i < firstTxIndex) {
        // NA-4: the chosen table heading is never a summary line.
        if (tableStart != null &&
            page.pageNumber == tableStart.pageNumber &&
            i == tableStart.lineIndex) {
          continue;
        }
        final matchedSummary = summaryCollector.scanLine(
          item.line,
          summaryMatchers,
        );
        if (!matchedSummary && item.hasFinancialAmount) {
          edgeAmountCount++;
        }
        continue;
      }

      if (i > lastTxIndex!) {
        final current = pending;
        if (current != null &&
            item.canContinue &&
            _fitsContinuationGap(item.line, current) &&
            _matchSummaryLine(item.line, summaryMatchers) == null) {
          _appendContinuation(current, item, columns);
          continue;
        }
        flushPending();
        final matchedSummary = summaryCollector.scanLine(
          item.line,
          summaryMatchers,
        );
        if (!matchedSummary && item.hasFinancialAmount) {
          edgeAmountCount++;
        }
        continue;
      }

      if (item.isTxStart) {
        flushPending();
        pending = _startPendingRow(
          item,
          columns,
          pageNumber: page.pageNumber,
          lineNumber: i + 1,
          leadingLines: [
            for (final index in leading.byTxStart[i] ?? const <int>[])
              classified[index],
          ],
        );
        continue;
      }

      final current = pending;
      if (current != null &&
          item.canContinue &&
          _fitsContinuationGap(item.line, current)) {
        _appendContinuation(current, item, columns);
        continue;
      }

      flushPending();
      if (item.hasFinancialOrStray) {
        pending = _startPendingRow(
          item,
          columns,
          pageNumber: page.pageNumber,
          lineNumber: i + 1,
        );
      } else {
        unattachedCount++;
      }
    }

    flushPending();
    if (unattachedCount > 0) {
      unattachedCounts.add((
        pageNumber: page.pageNumber,
        count: unattachedCount,
      ));
    }
    if (edgeAmountCount > 0) {
      edgeAmountCounts.add((
        pageNumber: page.pageNumber,
        count: edgeAmountCount,
      ));
    }
  }

  final unattachedIssues = [
    for (final entry in unattachedCounts)
      ImportIssue(
        'unattached_line',
        'Page ${entry.pageNumber}: ${entry.count} line(s) inside the table belong to no row.',
        blocking: false,
      ),
  ];
  final edgeAmountIssues = [
    for (final entry in edgeAmountCounts)
      ImportIssue(
        'edge_amount_line',
        'Page ${entry.pageNumber}: ${entry.count} line(s) outside the table carry amounts and were not read.',
        blocking: false,
      ),
  ];

  final ordered = orderStatementRows(rows, newestFirst: layout.newestFirst);
  final resolved = summaryCollector.finish();

  return ParsedStatement(
    parserId: parserId,
    metadata: resolved.metadata,
    rows: ordered,
    issues: [
      ...pageIssues,
      ...unattachedIssues,
      ...edgeAmountIssues,
      ...resolved.issues,
      if (ordered.isEmpty)
        const ImportIssue('no_rows', 'No transaction rows were found.'),
    ],
    cardDue: resolved.cardDue,
  );
}

void _checkTableStart(ExtractedDocument doc, TableStart tableStart) {
  final page = doc.pages
      .where((p) => p.pageNumber == tableStart.pageNumber)
      .firstOrNull;
  if (page == null) {
    throw ArgumentError(
      'Table start page ${tableStart.pageNumber} is not in the document.',
    );
  }
  if (tableStart.lineIndex < 0 || tableStart.lineIndex >= page.lines.length) {
    throw ArgumentError(
      'Table start line is outside page ${tableStart.pageNumber}.',
    );
  }
}

/// Number of lines at the top of [page] that lie in the pre-table region.
int _preTableLineCount(ExtractedPage page, TableStart? tableStart) {
  if (tableStart == null || page.pageNumber > tableStart.pageNumber) return 0;
  if (page.pageNumber < tableStart.pageNumber) return page.lines.length;
  return tableStart.lineIndex + 1;
}
