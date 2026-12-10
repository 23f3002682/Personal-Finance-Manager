// P2-5: text that backups cannot hold (U+0000, lone UTF-16 surrogates) is
// refused when a CSV/XLSX is read, with a fixed message.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/data/sheet_readers.dart';
import 'package:expense_manager/features/imports/parsing/sheet_table.dart';
import 'package:flutter_test/flutter_test.dart';

const _message = 'The file contains characters that cannot be imported.';
const _payee = 'SYNTHPAYEE';

Matcher _refused() => throwsA(
  isA<StatementExtractionException>()
      .having((e) => e.message, 'message', _message)
      .having((e) => e.toString(), 'toString', isNot(contains(_payee))),
);

/// A CSV over 8 KiB whose last row's narration is [lastNarration].
String _longCsv(String lastNarration) {
  final buffer = StringBuffer('Date,Narration,Amount\n');
  var i = 0;
  while (buffer.length < 9000) {
    buffer.write('01/04/2025,SYNTH ROW $i,1.00\n');
    i++;
  }
  buffer.write('02/04/2025,$lastNarration,2.00\n');
  return buffer.toString();
}

Uint8List _utf16le(String text) {
  final units = text.codeUnits;
  final out = Uint8List(2 + units.length * 2);
  out[0] = 0xFF;
  out[1] = 0xFE;
  for (var i = 0; i < units.length; i++) {
    out[2 + i * 2] = units[i] & 0xFF;
    out[3 + i * 2] = (units[i] >> 8) & 0xFF;
  }
  return out;
}

Uint8List _xlsx({required String sheetXml, String? sharedStringsXml}) {
  final archive = Archive();
  void add(String name, String text) =>
      archive.addFile(ArchiveFile.string(name, text));
  add(
    'xl/workbook.xml',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<workbookPr/><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>',
  );
  add(
    'xl/_rels/workbook.xml.rels',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
        'Target="worksheets/sheet1.xml"/>'
        '</Relationships>',
  );
  add('xl/worksheets/sheet1.xml', sheetXml);
  if (sharedStringsXml != null) add('xl/sharedStrings.xml', sharedStringsXml);
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _sheet(String cellsXml) =>
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    '<sheetData><row r="1">$cellsXml</row></sheetData></worksheet>';

String _shared(String textXml) =>
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    '<si><t>Date</t></si><si><t>$textXml</t></si></sst>';

void main() {
  group('isImportableSheetText', () {
    test('plain, empty and valid surrogate pairs are importable', () {
      expect(isImportableSheetText(''), isTrue);
      expect(isImportableSheetText('SYNTH ₹ é'), isTrue);
      expect(isImportableSheetText('PAY \u{1F600} ok'), isTrue);
      expect(isImportableSheetText('\u{1F600}'), isTrue);
    });

    test('NUL and lone or reversed surrogates are not', () {
      expect(isImportableSheetText('a\u0000b'), isFalse);
      expect(isImportableSheetText('\u0000'), isFalse);
      expect(isImportableSheetText(String.fromCharCode(0xD800)), isFalse);
      expect(isImportableSheetText('a${String.fromCharCode(0xDBFF)}'), isFalse);
      expect(isImportableSheetText('${String.fromCharCode(0xDC00)}a'), isFalse);
      expect(
        isImportableSheetText(String.fromCharCodes([0xDC00, 0xD800])),
        isFalse,
      );
      expect(
        isImportableSheetText(String.fromCharCodes([0xD800, 0x0041])),
        isFalse,
      );
    });
  });

  group('readDelimitedText', () {
    test('UTF-8 with a NUL after the 8 KiB sniff window is refused', () {
      final bytes = Uint8List.fromList(utf8.encode(_longCsv('$_payee\u0000X')));
      expect(bytes.indexOf(0), greaterThan(8192));
      expect(() => readDelimitedText(bytes), _refused());
    });

    test('UTF-8 with a BOM and a NUL is refused', () {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('Date,Narration\n01/04/2025,$_payee\u0000\n'),
      ]);
      expect(() => readDelimitedText(bytes), _refused());
    });

    test('UTF-16 LE with a 0x0000 code unit is refused', () {
      final bytes = _utf16le('Date,Narration\n01/04/2025,$_payee\u0000\n');
      expect(() => readDelimitedText(bytes), _refused());
    });

    test('UTF-16 LE with a lone 0xD800 is refused', () {
      final bytes = _utf16le(
        'Date,Narration\n01/04/2025,$_payee${String.fromCharCode(0xD800)}\n',
      );
      expect(() => readDelimitedText(bytes), _refused());
    });

    test('UTF-16 LE with a valid surrogate pair is accepted', () {
      final bytes = _utf16le('Date,Narration\n01/04/2025,PAY \u{1F600}\n');
      final table = readDelimitedText(bytes);
      expect(table.rows.last.last, 'PAY \u{1F600}');
    });

    test('Windows-1252 with a NUL after 8 KiB is refused', () {
      final text = _longCsv('CAFÉ $_payee\u0000');
      final bytes = Uint8List.fromList(latin1.encode(text));
      // 0xC9 alone is not valid UTF-8, so the Windows-1252 path decodes it.
      expect(bytes, contains(0xC9));
      expect(bytes.indexOf(0), greaterThan(8192));
      expect(() => readDelimitedText(bytes), _refused());
    });

    test('Windows-1252 without a NUL is unchanged', () {
      final bytes = Uint8List.fromList(
        latin1.encode('Date,Narration\n01/04/2025,CAFÉ\n'),
      );
      expect(readDelimitedText(bytes).rows.last.last, 'CAFÉ');
    });
  });

  group('readXlsx', () {
    test('a shared string with a lone surrogate is refused', () {
      final bytes = _xlsx(
        sheetXml: _sheet(
          '<c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>',
        ),
        sharedStringsXml: _shared('$_payee&#xD800;'),
      );
      expect(() => readXlsx(bytes), _refused());
    });

    test('a shared string with a NUL is refused', () {
      final bytes = _xlsx(
        sheetXml: _sheet(
          '<c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>',
        ),
        sharedStringsXml: _shared('$_payee&#x0;'),
      );
      expect(() => readXlsx(bytes), _refused());
    });

    test('an inline string with a lone surrogate is refused', () {
      final bytes = _xlsx(
        sheetXml: _sheet(
          '<c r="A1" t="inlineStr"><is><t>$_payee&#xDC00;</t></is></c>',
        ),
      );
      expect(() => readXlsx(bytes), _refused());
    });

    test('a normal workbook is unchanged', () {
      final bytes = _xlsx(
        sheetXml: _sheet(
          '<c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>'
          '<c r="C1" t="inlineStr"><is><t>PAY &#x1F600;</t></is></c>',
        ),
        sharedStringsXml: _shared('SYNTH ROW'),
      );
      expect(readXlsx(bytes).rows, [
        ['Date', 'SYNTH ROW', 'PAY \u{1F600}'],
      ]);
    });
  });
}
