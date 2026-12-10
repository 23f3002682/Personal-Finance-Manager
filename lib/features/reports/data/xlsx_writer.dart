import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../domain/report_table.dart';
import 'export_writers.dart';

const _xmlDeclaration =
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
const _mainNs = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const _relsNs =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _packageRelsNs =
    'http://schemas.openxmlformats.org/package/2006/relationships';

/// Style index of money cells (built-in `#,##0.00`, numFmtId 4).
const _moneyStyle = 1;

/// Style index of percent cells (built-in `0.00`, numFmtId 2).
const _percentStyle = 2;

/// Fixed zip timestamp so the same table always gives the same bytes.
final _zipTimestamp = DateTime.utc(2000, 1, 1);

/// The column letters for a zero-based [index]: 0 → `A`, 26 → `AA`.
String xlsxColumnName(int index) {
  if (index < 0) throw RangeError.value(index, 'index', 'Must not be negative');
  final letters = <int>[];
  var remaining = index + 1;
  while (remaining > 0) {
    final digit = (remaining - 1) % 26;
    letters.insert(0, 0x41 + digit);
    remaining = (remaining - 1) ~/ 26;
  }
  return String.fromCharCodes(letters);
}

/// [table] as a one-sheet XLSX workbook (D-066 b, d, e).
///
/// Text and dates are inline strings (never formulas); money, percent and
/// count are numeric cells whose `<v>` is the exact decimal text.
Uint8List writeXlsx(ReportTable table) {
  final archive = Archive();
  void add(String name, String xml) {
    archive.addFile(ArchiveFile.bytes(name, utf8.encode(xml)));
  }

  add('[Content_Types].xml', _contentTypes);
  add('_rels/.rels', _rootRels);
  add('xl/workbook.xml', _workbook);
  add('xl/_rels/workbook.xml.rels', _workbookRels);
  add('xl/styles.xml', _styles);
  add('xl/worksheets/sheet1.xml', _sheet(table));

  return ZipEncoder().encodeBytes(archive, modified: _zipTimestamp);
}

String _sheet(ReportTable table) {
  final buffer = StringBuffer()
    ..write(_xmlDeclaration)
    ..write('<worksheet xmlns="$_mainNs"><sheetData>');

  var rowNumber = 1;
  void textRow(Iterable<String> texts) {
    buffer.write('<row r="$rowNumber">');
    var column = 0;
    for (final text in texts) {
      _writeText(buffer, '${xlsxColumnName(column)}$rowNumber', text);
      column++;
    }
    buffer.write('</row>');
    rowNumber++;
  }

  textRow([table.title]);
  for (final note in table.notes) {
    textRow([note]);
  }
  rowNumber++; // The spacer row has no element.
  textRow(table.columns);

  for (final row in table.rows) {
    buffer.write('<row r="$rowNumber">');
    for (var column = 0; column < row.length; column++) {
      final ref = '${xlsxColumnName(column)}$rowNumber';
      switch (row[column]) {
        case TextCell(:final text):
          _writeText(buffer, ref, text);
        case DateCell(:final date):
          _writeText(buffer, ref, date.toString());
        case MoneyCell(:final amount):
          buffer.write(
            '<c r="$ref" s="$_moneyStyle"><v>${plainDecimal(amount)}</v></c>',
          );
        case PercentCell(:final basisPoints):
          buffer.write(
            '<c r="$ref" s="$_percentStyle">'
            '<v>${percentDecimal(basisPoints)}</v></c>',
          );
        case CountCell(:final count):
          buffer.write('<c r="$ref"><v>$count</v></c>');
        case BlankCell():
          break;
      }
    }
    buffer.write('</row>');
    rowNumber++;
  }

  buffer.write('</sheetData></worksheet>');
  return buffer.toString();
}

/// An inline-string cell: the string type is the formula neutralising.
void _writeText(StringBuffer buffer, String ref, String text) {
  buffer
    ..write('<c r="$ref" t="inlineStr"><is><t xml:space="preserve">')
    ..write(_escapeXmlText(text))
    ..write('</t></is></c>');
}

/// Escapes [text] for element content; characters XML 1.0 forbids (and
/// unpaired surrogates) become U+FFFD. CR is a character reference because a
/// raw CR is normalised to LF by XML parsers.
String _escapeXmlText(String text) {
  final out = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      final next = i + 1 < text.length ? text.codeUnitAt(i + 1) : -1;
      if (next >= 0xDC00 && next <= 0xDFFF) {
        out
          ..writeCharCode(unit)
          ..writeCharCode(next);
        i++;
      } else {
        out.writeCharCode(0xFFFD);
      }
      continue;
    }
    if (unit >= 0xDC00 && unit <= 0xDFFF) {
      out.writeCharCode(0xFFFD);
      continue;
    }
    switch (unit) {
      case 0x26:
        out.write('&amp;');
      case 0x3C:
        out.write('&lt;');
      case 0x3E:
        out.write('&gt;');
      case 0x22:
        out.write('&quot;');
      case 0x0D:
        out.write('&#13;');
      case 0x09 || 0x0A:
        out.writeCharCode(unit);
      case < 0x20 || 0xFFFE || 0xFFFF:
        out.writeCharCode(0xFFFD);
      default:
        out.writeCharCode(unit);
    }
  }
  return out.toString();
}

const _contentTypes =
    '$_xmlDeclaration'
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" '
    'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/>'
    '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.'
    'openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
    '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/'
    'vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
    '<Override PartName="/xl/styles.xml" ContentType="application/vnd.'
    'openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
    '</Types>';

const _rootRels =
    '$_xmlDeclaration'
    '<Relationships xmlns="$_packageRelsNs">'
    '<Relationship Id="rId1" Type="$_relsNs/officeDocument" '
    'Target="xl/workbook.xml"/>'
    '</Relationships>';

// The sheet name is fixed text, never user input.
const _workbook =
    '$_xmlDeclaration'
    '<workbook xmlns="$_mainNs" xmlns:r="$_relsNs">'
    '<sheets><sheet name="Report" sheetId="1" r:id="rId1"/></sheets>'
    '</workbook>';

const _workbookRels =
    '$_xmlDeclaration'
    '<Relationships xmlns="$_packageRelsNs">'
    '<Relationship Id="rId1" Type="$_relsNs/worksheet" '
    'Target="worksheets/sheet1.xml"/>'
    '<Relationship Id="rId2" Type="$_relsNs/styles" Target="styles.xml"/>'
    '</Relationships>';

// cellXfs: 0 general, 1 money (#,##0.00), 2 percent (0.00). Built-in formats
// only, so there is no numFmts element.
const _styles =
    '$_xmlDeclaration'
    '<styleSheet xmlns="$_mainNs">'
    '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
    '<fills count="2">'
    '<fill><patternFill patternType="none"/></fill>'
    '<fill><patternFill patternType="gray125"/></fill>'
    '</fills>'
    '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/>'
    '</border></borders>'
    '<cellStyleXfs count="1">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
    '</cellStyleXfs>'
    '<cellXfs count="3">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
    '<xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" '
    'applyNumberFormat="1"/>'
    '<xf numFmtId="2" fontId="0" fillId="0" borderId="0" xfId="0" '
    'applyNumberFormat="1"/>'
    '</cellXfs>'
    '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/>'
    '</cellStyles>'
    '</styleSheet>';
