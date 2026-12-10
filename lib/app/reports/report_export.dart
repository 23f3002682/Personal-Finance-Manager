import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/dates/local_date.dart';
import '../../features/reports/data/export_writers.dart';
import '../../features/reports/domain/networth_change.dart';
import '../../features/reports/domain/period.dart';
import '../../features/reports/domain/report_table.dart';
import 'report_export_tables.dart';
import 'report_period_picker.dart';
import 'reports_providers.dart';

/// The reports that can be exported in v1 (D-066 g).
enum ExportReport {
  incomeExpenditure('Income & Expenditure', 'income-expenditure'),
  balanceSheet('Balance sheet', 'balance-sheet'),
  cashFlow('Cash flow', 'cash-flow'),
  spendingByCategory('Spending by category', 'spending-by-category');

  const ExportReport(this.label, this.slug);

  final String label;
  final String slug;
}

/// What the user picked in the export dialog.
typedef ExportChoice = ({ExportReport report, ExportFormat format});

/// `pfm-export-<slug>-<from>_<to>.<ext>`; the balance sheet uses its one date.
String exportFileName(
  ExportReport report,
  ExportFormat format, {
  required ReportPeriod period,
  required LocalDate statementDate,
}) {
  final range = report == ExportReport.balanceSheet
      ? '$statementDate'
      : '${period.from}_${period.to}';
  return '${ReportExporter.filePrefix}${report.slug}-$range'
      '.${format.extension}';
}

/// Loads [report] for [period] from the services and maps it to a table.
///
/// Calls the services directly, not the `autoDispose` providers: an unwatched
/// one can be disposed mid-read.
Future<ReportTable> loadExportTable(
  ReportServices s,
  ReportLookups lookups,
  ExportReport report, {
  required ReportPeriod period,
  required LocalDate today,
}) async {
  switch (report) {
    case ExportReport.incomeExpenditure:
      final statement = await s.reports.incomeExpenditure(period);
      return incomeExpenditureTable((
        statement: statement,
        savingsRateBp: savingsRateBp(
          saved: statement.saved,
          income: statement.income,
        ),
      ), lookups);
    case ExportReport.balanceSheet:
      return balanceSheetTable(
        await s.netWorth.at(statementDate(period, today: today)),
        lookups,
      );
    case ExportReport.cashFlow:
      return cashFlowTable(await s.reports.cashFlow(period));
    case ExportReport.spendingByCategory:
      return spendingByCategoryTable(
        await s.spending.byCategory(period),
        lookups,
      );
  }
}

/// Shares one file; completes when the share sheet call returns.
typedef ShareFile = Future<void> Function(File file, String mimeType);

/// Writes [bytes] to [file]; replaced in tests to simulate a failed write.
typedef WriteFile = Future<void> Function(File file, List<int> bytes);

Future<void> _writeFlushed(File file, List<int> bytes) =>
    file.writeAsBytes(bytes, flush: true);

/// Writes, shares and deletes export files: the only code that touches them.
final class ReportExporter {
  /// [cacheRoot] is the temporary directory; [share] opens the share sheet.
  ReportExporter({
    required Future<Directory> Function() cacheRoot,
    required ShareFile share,
    WriteFile write = _writeFlushed,
  }) : _cacheRoot = cacheRoot,
       _share = share,
       _write = write;

  /// Every export file name starts with this (and only these are cleaned up).
  static const String filePrefix = 'pfm-export-';

  /// The app's own export folder under the cache root.
  static const String exportFolder = 'pfm_exports';

  /// Where `share_plus` keeps its copy of a shared file.
  static const String sharePlusFolder = 'share_plus';

  final Future<Directory> Function() _cacheRoot;
  final ShareFile _share;
  final WriteFile _write;

  /// Writes [table] as [fileName], shares it, then deletes the app's copy.
  Future<void> exportAndShare(
    ReportTable table,
    ExportFormat format,
    String fileName,
  ) async {
    if (!fileName.startsWith(filePrefix) ||
        !fileName.endsWith('.${format.extension}') ||
        fileName.contains('/') ||
        fileName.contains(r'\') ||
        fileName.contains('..')) {
      throw ArgumentError('Invalid export file name.');
    }
    final bytes = writeReport(table, format);
    await cleanUp();
    final root = await _cacheRoot();
    final folder = Directory(p.join(root.path, exportFolder));
    await folder.create(recursive: true);
    final file = File(p.join(folder.path, fileName));
    try {
      // Inside the try: a write that fails half way (storage full) leaves a
      // partial file that the finally below must still delete.
      await _write(file, bytes);
      await _share(file, format.mimeType);
    } finally {
      // share_plus's own copy is left for the next clean-up: the receiving app
      // may still be reading it (D-066 f).
      try {
        if (file.existsSync()) file.deleteSync();
      } on FileSystemException {
        // The next clean-up removes it.
      }
    }
  }

  /// Deletes leftover export files; never throws.
  Future<void> cleanUp() async {
    final Directory root;
    try {
      root = await _cacheRoot();
    } catch (_) {
      return;
    }
    for (final name in [exportFolder, sharePlusFolder]) {
      try {
        final folder = Directory(p.join(root.path, name));
        if (!folder.existsSync()) continue;
        await for (final entity in folder.list(followLinks: false)) {
          try {
            if (entity is File &&
                p.basename(entity.path).startsWith(filePrefix)) {
              await entity.delete();
            }
          } catch (_) {
            // Carry on with the next entry.
          }
        }
      } catch (_) {
        // A folder that cannot be listed is skipped.
      }
    }
  }
}

final reportExporterProvider = Provider<ReportExporter>(
  (ref) => ReportExporter(
    cacheRoot: getTemporaryDirectory,
    share: (file, mimeType) async {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path, mimeType: mimeType)]),
      );
    },
  ),
);
