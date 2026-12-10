import 'dart:convert';
import 'dart:typed_data';

import '../domain/report_table.dart';
import 'export_writers.dart';

const List<int> _utf8Bom = [0xEF, 0xBB, 0xBF];

/// [table] as UTF-8 CSV with a BOM and CRLF after every record (D-066 b, c).
Uint8List writeCsv(ReportTable table) {
  final buffer = StringBuffer();

  void record(Iterable<String> fields) {
    buffer
      ..write(fields.map(_quote).join(','))
      ..write('\r\n');
  }

  record([_neutralise(table.title)]);
  for (final note in table.notes) {
    record([_neutralise(note)]);
  }
  buffer.write('\r\n');
  record(table.columns.map(_neutralise));
  for (final row in table.rows) {
    record(row.map(_field));
  }

  final text = utf8.encode(buffer.toString());
  return Uint8List(_utf8Bom.length + text.length)
    ..setAll(0, _utf8Bom)
    ..setAll(_utf8Bom.length, text);
}

String _field(ReportCell cell) => switch (cell) {
  TextCell(:final text) => _neutralise(text),
  MoneyCell(:final amount) => plainDecimal(amount),
  PercentCell(:final basisPoints) => percentDecimal(basisPoints),
  CountCell(:final count) => count.toString(),
  DateCell(:final date) => date.toString(),
  BlankCell() => '',
};

/// Text values only: a leading `'` stops a spreadsheet reading a formula.
String _neutralise(String text) => needsNeutralising(text) ? "'$text" : text;

/// RFC 4180: a field with `,` `"` CR or LF is wrapped in quotes, and every
/// quote inside it is written twice.
String _quote(String field) {
  if (!field.contains(_needsQuoting)) return field;
  return '"${field.replaceAll('"', '""')}"';
}

final _needsQuoting = RegExp('[,"\r\n]');
