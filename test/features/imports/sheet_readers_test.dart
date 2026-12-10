import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/data/sheet_readers.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _encodeUtf16(String text, {required bool littleEndian}) {
  final units = text.codeUnits;
  final out = Uint8List(2 + units.length * 2);
  out[0] = littleEndian ? 0xFF : 0xFE;
  out[1] = littleEndian ? 0xFE : 0xFF;
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    if (littleEndian) {
      out[2 + i * 2] = u & 0xFF;
      out[3 + i * 2] = (u >> 8) & 0xFF;
    } else {
      out[2 + i * 2] = (u >> 8) & 0xFF;
      out[3 + i * 2] = u & 0xFF;
    }
  }
  return out;
}

Uint8List _zipEntries(Map<String, String> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _buildXlsx({
  required Map<String, String> sheets,
  String? sharedStringsXml,
  String? stylesXml,
  bool date1904 = false,
  Map<String, String> extraEntries = const {},
}) {
  final sheetNames = sheets.keys.toList();
  final workbookSheets = [
    for (var i = 0; i < sheetNames.length; i++)
      '<sheet name="${sheetNames[i]}" sheetId="${i + 1}" r:id="rId${i + 1}"/>',
  ].join();
  final rels = [
    for (var i = 0; i < sheetNames.length; i++)
      '<Relationship Id="rId${i + 1}" '
          'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
          'Target="worksheets/sheet${i + 1}.xml"/>',
  ].join();

  final entries = <String, String>{
    'xl/workbook.xml':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '${date1904 ? '<workbookPr date1904="1"/>' : '<workbookPr/>'}'
        '<sheets>$workbookSheets</sheets>'
        '</workbook>',
    'xl/_rels/workbook.xml.rels':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '$rels'
        '</Relationships>',
    for (var i = 0; i < sheetNames.length; i++)
      'xl/worksheets/sheet${i + 1}.xml': sheets[sheetNames[i]]!,
    'xl/sharedStrings.xml': ?sharedStringsXml,
    'xl/styles.xml': ?stylesXml,
    ...extraEntries,
  };
  return _zipEntries(entries);
}

Uint8List _replaceUint32LE(Uint8List bytes, int targetValue, int newValue) {
  final out = Uint8List.fromList(bytes);
  final b0 = targetValue & 0xFF;
  final b1 = (targetValue >> 8) & 0xFF;
  final b2 = (targetValue >> 16) & 0xFF;
  final b3 = (targetValue >> 24) & 0xFF;
  final n0 = newValue & 0xFF;
  final n1 = (newValue >> 8) & 0xFF;
  final n2 = (newValue >> 16) & 0xFF;
  final n3 = (newValue >> 24) & 0xFF;
  for (var i = 0; i <= out.length - 4; i++) {
    if (out[i] == b0 &&
        out[i + 1] == b1 &&
        out[i + 2] == b2 &&
        out[i + 3] == b3) {
      out[i] = n0;
      out[i + 1] = n1;
      out[i + 2] = n2;
      out[i + 3] = n3;
    }
  }
  return out;
}

void main() {
  group('readDelimitedText decoding', () {
    test('decodes UTF-8 without and with BOM', () {
      const csv = 'Date,Note,Amount\n01/04/2025,Chai ₹20,20.00\n';
      final plain = readDelimitedText(Uint8List.fromList(utf8.encode(csv)));
      final withBom = readDelimitedText(
        Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]),
      );

      expect(plain.rows, [
        ['Date', 'Note', 'Amount'],
        ['01/04/2025', 'Chai ₹20', '20.00'],
      ]);
      expect(withBom.rows, plain.rows);
    });

    test('decodes UTF-16 LE and UTF-16 BE with BOM', () {
      const csv = 'Date,Note,Amount\n01/04/2025,Chai ₹20,20.00\n';
      final le = readDelimitedText(_encodeUtf16(csv, littleEndian: true));
      final be = readDelimitedText(_encodeUtf16(csv, littleEndian: false));

      expect(le.rows, [
        ['Date', 'Note', 'Amount'],
        ['01/04/2025', 'Chai ₹20', '20.00'],
      ]);
      expect(be.rows, le.rows);
    });

    test('falls back to Windows-1252 when strict UTF-8 fails', () {
      // Invalid UTF-8 bytes: 0x80 (€), 0x96 (–), and undefined 0x81/0x9D -> U+FFFD
      final bytes = Uint8List.fromList([
        ...ascii.encode('Date,Note,Amount\n01/04/2025,'),
        0x80,
        0x20,
        0x96,
        0x20,
        0x81,
        0x8D,
        0x8F,
        0x90,
        0x9D,
        ...ascii.encode(',100.00\n'),
      ]);

      final table = readDelimitedText(bytes);
      expect(table.rows, [
        ['Date', 'Note', 'Amount'],
        [
          '01/04/2025',
          '\u20AC \u2013 \uFFFD\uFFFD\uFFFD\uFFFD\uFFFD',
          '100.00',
        ],
      ]);
    });

    test('rejects invalid UTF-8 after explicit UTF-8 BOM and odd UTF-16', () {
      expect(
        () => readDelimitedText(Uint8List.fromList([0xEF, 0xBB, 0xBF, 0x80])),
        throwsA(isA<StatementExtractionException>()),
      );
      expect(
        () => readDelimitedText(Uint8List.fromList([0xFF, 0xFE, 0x41])),
        throwsA(isA<StatementExtractionException>()),
      );
    });
  });

  group('readDelimitedText delimiters, trimming and limits', () {
    test('detects comma, semicolon, tab and ignores quoted delimiters', () {
      final semicolon = readDelimitedText(
        Uint8List.fromList(
          utf8.encode(
            'Account;1234\n\nDate;Desc;Amount\n'
            '01/04/2025;"Tea, Coffee";50.00\n'
            '02/04/2025;Bus, Pass;25.00\n',
          ),
        ),
      );
      expect(semicolon.rows, [
        ['Account', '1234'],
        ['Date', 'Desc', 'Amount'],
        ['01/04/2025', 'Tea, Coffee', '50.00'],
        ['02/04/2025', 'Bus, Pass', '25.00'],
      ]);

      final tab = readDelimitedText(
        Uint8List.fromList(
          utf8.encode('  Date \t Note\tAmount \n01/04/2025\t Coffee \t 50 \n'),
        ),
      );
      expect(tab.rows, [
        ['Date', 'Note', 'Amount'],
        ['01/04/2025', 'Coffee', '50'],
      ]);
    });

    test('breaks delimiter ties in favor of comma', () {
      final tied = readDelimitedText(
        Uint8List.fromList(utf8.encode('a,b;c\n1,2;3\n')),
      );
      expect(tied.rows, [
        ['a', 'b;c'],
        ['1', '2;3'],
      ]);
    });

    test('returns single-column table when no delimiter is present', () {
      final lines = [
        for (var i = 0; i < 22; i++) 'line $i',
        'line 22, with comma later',
      ].join('\n');
      final table = readDelimitedText(Uint8List.fromList(utf8.encode(lines)));
      expect(table.rows, hasLength(23));
      expect(table.rows.last, ['line 22, with comma later']);
    });

    test('drops fully empty rows', () {
      final table = readDelimitedText(
        Uint8List.fromList(utf8.encode('A,B\n   ,  \n\n1,2\n')),
      );
      expect(table.rows, [
        ['A', 'B'],
        ['1', '2'],
      ]);
    });

    test('enforces limits and quoting without leaking cell text', () {
      const secret = 'SECRET_NARRATION_9988';
      final bytes = Uint8List.fromList(
        utf8.encode('D,N,A\n01/04/2025,$secret,100\n02/04/2025,B,200\n'),
      );

      for (final call in [
        () => readDelimitedText(bytes, maxBytes: 10),
        () => readDelimitedText(bytes, maxRows: 2),
        () => readDelimitedText(bytes, maxColumns: 2),
        () => readDelimitedText(bytes, maxCellCharacters: 5),
        () => readDelimitedText(
          Uint8List.fromList(utf8.encode('D,N\n1,"$secret')),
        ),
      ]) {
        expect(
          call,
          throwsA(
            isA<StatementExtractionException>().having(
              (e) => e.message.contains(secret),
              'contains cell text',
              isFalse,
            ),
          ),
        );
      }
    });
  });

  group('readXlsx', () {
    test('reads shared, inline, rich-text, str, b, e and empty cells', () {
      final bytes = _buildXlsx(
        sharedStringsXml:
            '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<si><t> Shared </t></si>'
            '<si><r><t>Rich </t></r><r><t xml:space="preserve">Text</t></r>'
            '<rPh sb="0" eb="1"><t>IGNORED</t></rPh></si>'
            '</sst>',
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData>'
              '<row r="1">'
              '<c r="A1" t="s"><v>0</v></c>'
              '<c r="B1" t="s"><v>1</v></c>'
              '<c r="C1" t="inlineStr"><is><t>Inline</t></is></c>'
              '<c r="D1" t="str"><v>FormulaStr</v></c>'
              '<c r="E1" t="b"><v>1</v></c>'
              '<c r="F1" t="e"><v>#REF!</v></c>'
              '<c r="G1" t="b"><v>0</v></c>'
              '<c r="H1"/>'
              '</row>'
              '<row r="2">'
              '<c r="A2" t="inlineStr"><is><r><t>In</t></r><r><t>Line</t></r>'
              '<rPh sb="0" eb="1"><t>NO</t></rPh></is></c>'
              '</row>'
              '</sheetData>'
              '</worksheet>',
        },
      );

      final table = readXlsx(bytes);
      expect(table.rows, [
        ['Shared', 'Rich Text', 'Inline', 'FormulaStr', 'TRUE', '', 'FALSE'],
        ['InLine', '', '', '', '', '', ''],
      ]);
    });

    test('normalizes numbers without doubles and rounds only IEEE noise', () {
      final bytes = _buildXlsx(
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData>'
              '<row r="1">'
              '<c r="A1"><v>1250.5</v></c>'
              '<c r="B1"><v>1250.4999999999998</v></c>'
              '<c r="C1"><v>1250.123</v></c>'
              '<c r="D1"><v>1.2345678E7</v></c>'
              '<c r="E1"><v>-0.5</v></c>'
              '<c r="F1"><v>-1250.4999999999998</v></c>'
              '<c r="G1"><v>0.0000001</v></c>'
              '</row>'
              '</sheetData>'
              '</worksheet>',
        },
      );

      final table = readXlsx(bytes);
      expect(table.rows.single, [
        '1250.5',
        '1250.50',
        '1250.123',
        '12345678',
        '-0.5',
        '-1250.50',
        '0.00',
      ]);
    });

    test('converts built-in, custom, time and 1900/1904 serial dates', () {
      const styles =
          '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<numFmts count="2">'
          '<numFmt numFmtId="164" formatCode="dd\\-mmm\\-yyyy"/>'
          '<numFmt numFmtId="165" formatCode="[Red]0.00&quot;d&quot;"/>'
          '</numFmts>'
          '<cellXfs count="4">'
          '<xf numFmtId="0"/>'
          '<xf numFmtId="14"/>'
          '<xf numFmtId="164"/>'
          '<xf numFmtId="165"/>'
          '</cellXfs>'
          '</styleSheet>';

      final bytes1900 = _buildXlsx(
        stylesXml: styles,
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData>'
              '<row r="1">'
              '<c r="A1" s="1"><v>45749</v></c>'
              '<c r="B1" s="2"><v>45749.5</v></c>'
              '<c r="C1" s="1"><v>45749.9999</v></c>'
              '<c r="D1" s="1"><v>1</v></c>'
              '<c r="E1" s="1"><v>59</v></c>'
              '<c r="F1" s="1"><v>61</v></c>'
              '<c r="G1" s="3"><v>123.45</v></c>'
              '</row>'
              '</sheetData>'
              '</worksheet>',
        },
      );
      expect(readXlsx(bytes1900).rows.single, [
        '2025-04-02',
        '2025-04-02 12:00',
        '2025-04-02 23:59',
        '1900-01-01',
        '1900-02-28',
        '1900-03-01',
        '123.45',
      ]);

      final bytes1904 = _buildXlsx(
        date1904: true,
        stylesXml: styles,
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData>'
              '<row r="1">'
              '<c r="A1" s="1"><v>0</v></c>'
              '<c r="B1" s="1"><v>1</v></c>'
              '</row>'
              '</sheetData>'
              '</worksheet>',
        },
      );
      expect(readXlsx(bytes1904).rows.single, ['1904-01-01', '1904-01-02']);

      final serial60 = _buildXlsx(
        stylesXml: styles,
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData><row r="1"><c r="A1" s="1"><v>60</v></c></row></sheetData>'
              '</worksheet>',
        },
      );
      expect(
        () => readXlsx(serial60),
        throwsA(
          isA<StatementExtractionException>().having(
            (e) => e.message.toLowerCase(),
            'message',
            contains('invalid date'),
          ),
        ),
      );
    });

    test('truncates Excel date-time fractions so times never spill to next day (1900 and 1904)', () {
      const styles =
          '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<cellXfs count="2">'
          '<xf numFmtId="0"/>'
          '<xf numFmtId="14"/>'
          '</cellXfs>'
          '</styleSheet>';

      // 2026-03-31 is serial 46112 in 1900 system and 44650 in 1904 system.
      // 23:59:45 = 86385/86400; 23:59:59.999 = 86399.999/86400; 12:00:30 = 43230/86400.
      const frac235945 = '9998263888888889';
      const frac235959999 = '999999988425926';
      const frac120030 = '5003472222222222';

      String sheetFor(int serial) =>
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<sheetData><row r="1">'
          '<c r="A1" s="1"><v>$serial.$frac235945</v></c>'
          '<c r="B1" s="1"><v>$serial.$frac235959999</v></c>'
          '<c r="C1" s="1"><v>$serial</v></c>'
          '<c r="D1" s="1"><v>$serial.$frac120030</v></c>'
          '</row></sheetData>'
          '</worksheet>';

      final bytes1900 = _buildXlsx(
        stylesXml: styles,
        sheets: {'Sheet1': sheetFor(46112)},
      );
      expect(readXlsx(bytes1900).rows.single, [
        '2026-03-31 23:59',
        '2026-03-31 23:59',
        '2026-03-31',
        '2026-03-31 12:00',
      ]);

      final bytes1904 = _buildXlsx(
        date1904: true,
        stylesXml: styles,
        sheets: {'Sheet1': sheetFor(44650)},
      );
      expect(readXlsx(bytes1904).rows.single, [
        '2026-03-31 23:59',
        '2026-03-31 23:59',
        '2026-03-31',
        '2026-03-31 12:00',
      ]);
    });

    test('a float-noise midnight rolls to the next day; real times still '
        'truncate (D-038 tolerance)', () {
      const styles =
          '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<cellXfs count="2">'
          '<xf numFmtId="0"/>'
          '<xf numFmtId="14"/>'
          '</cellXfs>'
          '</styleSheet>';
      // 45747 is 2025-03-31 in the 1900 system.
      final bytes = _buildXlsx(
        stylesXml: styles,
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData><row r="1">'
              '<c r="A1" s="1"><v>45747.99999999999</v></c>'
              '<c r="B1" s="1"><v>45747.9999995</v></c>'
              '<c r="C1" s="1"><v>45747.5</v></c>'
              '<c r="D1" s="1"><v>45747.999999999</v></c>'
              '<c r="E1" s="1"><v>45747.999999998</v></c>'
              '</row></sheetData>'
              '</worksheet>',
        },
      );
      expect(readXlsx(bytes).rows.single, [
        '2025-04-01 00:00',
        '2025-03-31 23:59',
        '2025-03-31 12:00',
        '2025-04-01 00:00',
        '2025-03-31 23:59',
      ]);
    });

    test(
      'handles cells without r, ragged rows, missing rows and sheet selection',
      () {
        final bytes = _buildXlsx(
          sheets: {
            'Empty':
                '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                '<sheetData><row r="1"><c r="A1"/></row></sheetData>'
                '</worksheet>',
            'Data':
                '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                '<sheetData>'
                '<row r="1"><c r="A1" t="inlineStr"><is><t>Date</t></is></c>'
                '<c t="inlineStr"><is><t>Amt</t></is></c>'
                '<c r="D1" t="inlineStr"><is><t>Bal</t></is></c></row>'
                '<row r="4"><c r="B4"><v>100</v></c></row>'
                '</sheetData>'
                '</worksheet>',
          },
        );

        expect(readXlsx(bytes).rows, [
          ['Date', 'Amt', '', 'Bal'],
          ['', '100', '', ''],
        ]);
        expect(readXlsx(bytes, sheetName: 'Empty').rows, isEmpty);
        expect(
          () => readXlsx(bytes, sheetName: 'Missing'),
          throwsA(
            isA<StatementExtractionException>().having(
              (e) => e.message,
              'message',
              'The sheet "Missing" was not found.',
            ),
          ),
        );
      },
    );

    test(
      'rejects out-of-range shared string, DOCTYPE and non-workbook ZIP',
      () {
        final badShared = _buildXlsx(
          sharedStringsXml:
              '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<si><t>OnlyOne</t></si></sst>',
          sheets: {
            'Sheet1':
                '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                '<sheetData><row r="1"><c r="A1" t="s"><v>1</v></c></row></sheetData>'
                '</worksheet>',
          },
        );
        expect(
          () => readXlsx(badShared),
          throwsA(isA<StatementExtractionException>()),
        );

        final doctypeSheet = _buildXlsx(
          sheets: {
            'Sheet1': '<?xml version="1.0"?><!DOCTYPE foo><worksheet><sheetData/></worksheet>',
          },
        );
        expect(
          () => readXlsx(doctypeSheet),
          throwsA(isA<StatementExtractionException>()),
        );

        final nonWorkbookZip = _zipEntries({'foo.txt': 'bar'});
        expect(
          () => readXlsx(nonWorkbookZip),
          throwsA(isA<StatementExtractionException>()),
        );
      },
    );

    test('enforces ZIP entry-count and decompressed size limits', () {
      final manyEntries = _buildXlsx(
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>'
              '</worksheet>',
        },
        extraEntries: {for (var i = 0; i < 500; i++) 'xl/extra/$i.txt': 'x'},
      );
      expect(
        () => readXlsx(manyEntries),
        throwsA(
          isA<StatementExtractionException>().having(
            (e) => e.message,
            'message',
            'This workbook is too large or malformed.',
          ),
        ),
      );

      const bigEntrySize = 20 * 1024 * 1024 + 100;
      final bigComment = ' ' * (bigEntrySize - 200);
      final declaredTooLarge = _buildXlsx(
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<!--$bigComment-->'
              '<sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>'
              '</worksheet>',
        },
      );
      expect(
        () => readXlsx(declaredTooLarge),
        throwsA(
          isA<StatementExtractionException>().having(
            (e) => e.message,
            'message',
            'This workbook is too large or malformed.',
          ),
        ),
      );

      // Spoof declared uncompressed size in the ZIP headers to test the
      // streaming decompression cap against zip bombs.
      final sheetXmlSize = utf8
          .encode(
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<!--$bigComment-->'
            '<sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>'
            '</worksheet>',
          )
          .length;
      final spoofedBomb = _replaceUint32LE(declaredTooLarge, sheetXmlSize, 100);
      expect(
        () => readXlsx(spoofedBomb),
        throwsA(
          isA<StatementExtractionException>().having(
            (e) => e.message,
            'message',
            'This workbook is too large or malformed.',
          ),
        ),
      );

      // Total decompressed size > 50 MiB across three entries each <= 20 MiB.
      final pad18MiB = ' ' * (18 * 1024 * 1024);
      final totalTooLarge = _buildXlsx(
        sharedStringsXml:
            '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<!--$pad18MiB--><si><t>Hi</t></si></sst>',
        stylesXml:
            '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<!--$pad18MiB--><cellXfs count="1"><xf numFmtId="0"/></cellXfs></styleSheet>',
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<!--$pad18MiB-->'
              '<sheetData><row r="1"><c r="A1" t="s"><v>0</v></c></row></sheetData>'
              '</worksheet>',
        },
      );
      expect(
        () => readXlsx(totalTooLarge),
        throwsA(
          isA<StatementExtractionException>().having(
            (e) => e.message,
            'message',
            'This workbook is too large or malformed.',
          ),
        ),
      );
    });

    test('enforces row, column, byte and cell character limits without leaking content', () {
      const secret = 'PRIVATE_CELL_9876';
      final bytes = _buildXlsx(
        sheets: {
          'Sheet1':
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
              '<sheetData>'
              '<row r="1"><c r="A1" t="inlineStr"><is><t>$secret</t></is></c>'
              '<c r="B1"><v>1</v></c><c r="C1"><v>2</v></c></row>'
              '<row r="2"><c r="A2"><v>3</v></c></row>'
              '<row r="3"><c r="A3"><v>4</v></c></row>'
              '</sheetData>'
              '</worksheet>',
        },
      );

      for (final call in [
        () => readXlsx(bytes, maxBytes: 10),
        () => readXlsx(bytes, maxRows: 2),
        () => readXlsx(bytes, maxColumns: 2),
        () => readXlsx(bytes, maxCellCharacters: 5),
      ]) {
        expect(
          call,
          throwsA(
            isA<StatementExtractionException>().having(
              (e) => e.message.contains(secret),
              'contains cell text',
              isFalse,
            ),
          ),
        );
      }
    });
  });
}
