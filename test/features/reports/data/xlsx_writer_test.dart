import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/money_format.dart';
import 'package:expense_manager/features/imports/data/xlsx_reader.dart';
import 'package:expense_manager/features/reports/data/xlsx_writer.dart';
import 'package:expense_manager/features/reports/domain/report_table.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

const _hyperlink = '=HYPERLINK("http://x","y")';
const _int64Min = -9223372036854775807 - 1;

const _entryNames = [
  '[Content_Types].xml',
  '_rels/.rels',
  'xl/workbook.xml',
  'xl/_rels/workbook.xml.rels',
  'xl/styles.xml',
  'xl/worksheets/sheet1.xml',
];

Map<String, String> _parts(Uint8List bytes) => {
  for (final file in ZipDecoder().decodeBytes(bytes).files)
    file.name: utf8.decode(file.content),
};

XmlDocument _sheet(ReportTable table) =>
    XmlDocument.parse(_parts(writeXlsx(table))['xl/worksheets/sheet1.xml']!);

XmlElement? _cell(XmlDocument sheet, String ref) => sheet
    .findAllElements('c')
    .where((c) => c.getAttribute('r') == ref)
    .firstOrNull;

String _inlineText(XmlElement cell) =>
    cell.findElements('is').single.findElements('t').single.innerText;

/// Title, two notes, spacer (row 4), header (row 5), data from row 6.
ReportTable _sample() => ReportTable(
  title: 'Income & Expenditure',
  notes: const ['Period: FY 2025-26', '=note'],
  columns: const ['Line', 'Amount', 'Share', 'Count', 'Date', 'Blank'],
  rows: [
    [
      const TextCell(_hyperlink),
      const MoneyCell(Money(123450)),
      const PercentCell(1234),
      CountCell(42),
      DateCell(LocalDate(2026, 3, 31)),
      const BlankCell(),
    ],
    [
      const TextCell('Refund'),
      const MoneyCell(Money(-100)),
      const PercentCell(-250),
      CountCell(0),
      const BlankCell(),
      const BlankCell(),
    ],
    [
      const TextCell('Extreme'),
      const MoneyCell(Money(_int64Min)),
      const BlankCell(),
      const BlankCell(),
      const BlankCell(),
      const BlankCell(),
    ],
  ],
);

void main() {
  group('package structure', () {
    test('the six entries exist in the stated order', () {
      final names = [
        for (final f in ZipDecoder().decodeBytes(writeXlsx(_sample())).files)
          f.name,
      ];
      expect(names, _entryNames);
    });

    test('every part starts with the XML declaration and parses', () {
      final parts = _parts(writeXlsx(_sample()));
      for (final name in _entryNames) {
        expect(
          parts[name],
          startsWith('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'),
        );
        expect(() => XmlDocument.parse(parts[name]!), returnsNormally);
      }
    });

    test('the sheet is always named Report', () {
      final workbook = XmlDocument.parse(
        _parts(writeXlsx(_sample()))['xl/workbook.xml']!,
      );
      final sheet = workbook.findAllElements('sheet').single;
      expect(sheet.getAttribute('name'), 'Report');
    });

    test('styles have exactly three cellXfs: general, money 4, percent 2', () {
      final styles = XmlDocument.parse(
        _parts(writeXlsx(_sample()))['xl/styles.xml']!,
      );
      final xfs = styles.findAllElements('cellXfs').single.findElements('xf');
      expect(
        [for (final xf in xfs) xf.getAttribute('numFmtId')],
        ['0', '4', '2'],
      );
      expect(styles.findAllElements('numFmts'), isEmpty);
    });
  });

  group('cells', () {
    test('the sheet has no <f> element and no t="str" or t="s"', () {
      final parts = _parts(writeXlsx(_sample()));
      final sheet = XmlDocument.parse(parts['xl/worksheets/sheet1.xml']!);
      expect(sheet.findAllElements('f'), isEmpty);
      final types = {
        for (final c in sheet.findAllElements('c')) c.getAttribute('t'),
      };
      expect(types, isNot(contains('str')));
      expect(types, isNot(contains('s')));
      expect(parts['xl/worksheets/sheet1.xml'], isNot(contains('<f>')));
    });

    test('=HYPERLINK text is an inline string with no apostrophe', () {
      final cell = _cell(_sheet(_sample()), 'A6')!;
      expect(cell.getAttribute('t'), 'inlineStr');
      expect(_inlineText(cell), _hyperlink);
    });

    test('title, note and header are inline strings with no apostrophe', () {
      final sheet = _sheet(_sample());
      expect(_inlineText(_cell(sheet, 'A1')!), 'Income & Expenditure');
      expect(_cell(sheet, 'A3')!.getAttribute('t'), 'inlineStr');
      expect(_inlineText(_cell(sheet, 'A3')!), '=note');
      expect(_inlineText(_cell(sheet, 'F5')!), 'Blank');
    });

    test('money 123450 → <v>1234.50</v>, s="1", no t', () {
      final cell = _cell(_sheet(_sample()), 'B6')!;
      expect(cell.getAttribute('s'), '1');
      expect(cell.getAttribute('t'), isNull);
      expect(cell.findElements('v').single.innerText, '1234.50');
    });

    test('money -100 → <v>-1.00</v>', () {
      final cell = _cell(_sheet(_sample()), 'B7')!;
      expect(cell.getAttribute('t'), isNull);
      expect(cell.findElements('v').single.innerText, '-1.00');
    });

    test('int64 min money is exact', () {
      final cell = _cell(_sheet(_sample()), 'B8')!;
      expect(cell.findElements('v').single.innerText, '-92233720368547758.08');
    });

    test('percent → s="2" with exact decimal', () {
      final sheet = _sheet(_sample());
      final cell = _cell(sheet, 'C6')!;
      expect(cell.getAttribute('s'), '2');
      expect(cell.getAttribute('t'), isNull);
      expect(cell.findElements('v').single.innerText, '12.34');
      expect(_cell(sheet, 'C7')!.findElements('v').single.innerText, '-2.50');
    });

    test('count → no s and no t', () {
      final cell = _cell(_sheet(_sample()), 'D6')!;
      expect(cell.getAttribute('s'), isNull);
      expect(cell.getAttribute('t'), isNull);
      expect(cell.findElements('v').single.innerText, '42');
    });

    test('date → inline string 2026-03-31', () {
      final cell = _cell(_sheet(_sample()), 'E6')!;
      expect(cell.getAttribute('t'), 'inlineStr');
      expect(_inlineText(cell), '2026-03-31');
    });

    test('a blank cell has no <c> element', () {
      final sheet = _sheet(_sample());
      expect(_cell(sheet, 'F6'), isNull);
      expect(_cell(sheet, 'E7'), isNull);
    });

    test('rows: one element per line, none for the spacer', () {
      final sheet = _sheet(_sample());
      final rows = [
        for (final r in sheet.findAllElements('row')) r.getAttribute('r'),
      ];
      expect(rows, ['1', '2', '3', '5', '6', '7', '8']);
    });

    test('an all-blank data row still has a row element', () {
      final sheet = _sheet(
        ReportTable(
          title: 'T',
          columns: const ['A'],
          rows: const [
            [BlankCell()],
          ],
        ),
      );
      final rows = sheet.findAllElements('row').toList();
      expect([for (final r in rows) r.getAttribute('r')], ['1', '3', '4']);
      expect(rows.last.findElements('c'), isEmpty);
    });

    test('with 27 columns the last header is in AA', () {
      final sheet = _sheet(
        ReportTable(
          title: 'T',
          columns: [for (var i = 0; i < 27; i++) 'H$i'],
          rows: const [],
        ),
      );
      expect(_inlineText(_cell(sheet, 'AA3')!), 'H26');
      expect(_inlineText(_cell(sheet, 'Z3')!), 'H25');
    });
  });

  group('xlsxColumnName', () {
    final cases = {0: 'A', 25: 'Z', 26: 'AA', 701: 'ZZ', 702: 'AAA'};
    cases.forEach((index, name) {
      test('$index → $name', () => expect(xlsxColumnName(index), name));
    });

    test('-1 throws RangeError', () {
      expect(() => xlsxColumnName(-1), throwsRangeError);
    });
  });

  group('text escaping', () {
    String roundTrip(String text) => _inlineText(
      _cell(
        _sheet(
          ReportTable(
            title: 'T',
            columns: const ['C'],
            rows: [
              [TextCell(text)],
            ],
          ),
        ),
        'A4',
      )!,
    );

    test('control characters and an unpaired surrogate become U+FFFD', () {
      expect(roundTrip('a\u0001b'), 'a\uFFFDb');
      expect(roundTrip('a\uD800b'), 'a\uFFFDb');
      expect(roundTrip('a\uDC00'), 'a\uFFFD');
      expect(roundTrip('\u0000\u000B\u000C\u001F\uFFFE\uFFFF'), '\uFFFD' * 6);
    });

    test('an emoji is kept', () {
      expect(roundTrip('ok 😀 done'), 'ok 😀 done');
    });

    test('CR survives parsing as CR', () {
      final text = roundTrip('a\rb\r\nc');
      expect(text, 'a\rb\r\nc');
      expect(text, contains('\r'));
    });

    test('CR is written as &#13;, never raw', () {
      // Spec-following XML parsers turn a raw CR into LF; package:xml does not,
      // so the round-trip above alone cannot tell the difference.
      final xml = _parts(
        writeXlsx(
          ReportTable(
            title: 'T\r1',
            notes: const ['n\r2'],
            columns: const ['h\r3'],
            rows: const [
              [TextCell('a\rb')],
            ],
          ),
        ),
      )['xl/worksheets/sheet1.xml']!;
      expect(xml, isNot(contains('\r')));
      expect('&#13;'.allMatches(xml), hasLength(4));
    });

    test('tab and LF stay as they are', () {
      expect(roundTrip('a\tb\nc'), 'a\tb\nc');
    });

    test('&<>" and leading/trailing spaces round-trip exactly', () {
      expect(roundTrip('  A & B <c> "d"  '), '  A & B <c> "d"  ');
    });

    test('₹ and Devanagari round-trip', () {
      expect(roundTrip('₹ किराना'), '₹ किराना');
    });
  });

  test('two calls on one table give identical bytes', () {
    final table = _sample();
    expect(writeXlsx(table), writeXlsx(table));
  });

  test('every zip entry carries the fixed 2000-01-01 timestamp', () {
    // Without this, two calls within the same second would still match above.
    final files = ZipDecoder().decodeBytes(writeXlsx(_sample())).files;
    for (final file in files) {
      expect(file.lastModDateTime, DateTime.utc(2000, 1, 1));
    }
  });

  test('round-trip through the app readXlsx', () {
    final table = ReportTable(
      title: '  Balance sheet  ',
      notes: const ['Note one'],
      columns: const ['Account', 'Balance'],
      rows: [
        [const TextCell(' Savings '), const MoneyCell(Money(123450))],
        [const TextCell('Card'), const MoneyCell(Money(-100))],
        [const TextCell('Exact'), const MoneyCell(Money(5))],
      ],
    );
    final read = readXlsx(writeXlsx(table));
    // readXlsx drops the empty spacer row and pads rows to the widest one.
    expect(read.rows, hasLength(6));
    expect(read.rows[0].first, 'Balance sheet');
    expect(read.rows[1].first, 'Note one');
    expect(read.rows[2], ['Account', 'Balance']);
    expect(
      [for (final row in read.rows.skip(3)) row.first],
      ['Savings', 'Card', 'Exact'],
    );
    expect(MoneyFormat.tryParse(read.rows[3][1]), const Money(123450));
    expect(MoneyFormat.tryParse(read.rows[4][1]), const Money(-100));
    expect(MoneyFormat.tryParse(read.rows[5][1]), const Money(5));
  });
}
