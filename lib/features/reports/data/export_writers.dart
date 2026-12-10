/// Shared helpers for exporting a [ReportTable] to CSV or XLSX.
///
/// This is the D-061 (9) / D-066 (d) export boundary: money leaves the app as
/// exact decimal text; the spreadsheet app converts it to its own
/// floating-point number; the app never reads an export back.
library;

import 'dart:typed_data';

import '../../../core/money/money.dart';
import '../domain/report_table.dart';
import 'csv_writer.dart';
import 'xlsx_writer.dart';

/// File formats a report can be exported to.
enum ExportFormat {
  csv('csv', 'text/csv'),
  xlsx(
    'xlsx',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  );

  const ExportFormat(this.extension, this.mimeType);

  final String extension;
  final String mimeType;
}

/// Money as a plain decimal with exactly two places, e.g. `1234.50`, `-0.05`.
String plainDecimal(Money amount) => _twoPlaces(amount.paise);

/// Basis points as a percentage with exactly two places, e.g. 1234 → `12.34`.
String percentDecimal(int basisPoints) => _twoPlaces(basisPoints);

/// True when [text] starts with `=`, `+`, `-`, `@`, tab or CR (D-066 e).
bool needsNeutralising(String text) {
  if (text.isEmpty) return false;
  final first = text.codeUnitAt(0);
  return first == 0x3D || // =
      first == 0x2B || // +
      first == 0x2D || // -
      first == 0x40 || // @
      first == 0x09 || // tab
      first == 0x0D; // CR
}

/// The bytes of [table] in [format].
Uint8List writeReport(ReportTable table, ExportFormat format) =>
    switch (format) {
      ExportFormat.csv => writeCsv(table),
      ExportFormat.xlsx => writeXlsx(table),
    };

/// [hundredths] as `[-]whole.ff` with integer arithmetic only. [BigInt] so the
/// absolute value of the most negative 64-bit integer does not overflow.
String _twoPlaces(int hundredths) {
  final value = BigInt.from(hundredths);
  final abs = value.abs();
  final hundred = BigInt.from(100);
  final whole = abs ~/ hundred;
  final fraction = (abs % hundred).toString().padLeft(2, '0');
  return '${value.isNegative ? '-' : ''}$whole.$fraction';
}
