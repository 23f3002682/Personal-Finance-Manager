import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/data/source_sniffer.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _zipBytes(Map<String, String> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  test('sniffs PDF magic bytes', () {
    final bytes = Uint8List.fromList(utf8.encode('%PDF-1.7\n...'));
    expect(sniffSource(bytes), SourceKind.pdf);
  });

  test('sniffs XLSX only when ZIP contains xl/workbook.xml', () {
    final xlsx = _zipBytes({
      'xl/workbook.xml': '<workbook/>',
      'xl/worksheets/sheet1.xml': '<worksheet/>',
    });
    expect(sniffSource(xlsx), SourceKind.xlsx);
  });

  test('rejects a ZIP archive that is not an Excel workbook', () {
    final otherZip = _zipBytes({'readme.txt': 'hello'});
    expect(
      () => sniffSource(otherZip),
      throwsA(
        isA<StatementExtractionException>().having(
          (e) => e.message,
          'message',
          'This file is a ZIP archive but not an Excel workbook.',
        ),
      ),
    );
  });

  test('sniffs legacy OLE2 .xls magic bytes', () {
    final bytes = Uint8List.fromList([
      0xD0,
      0xCF,
      0x11,
      0xE0,
      0xA1,
      0xB1,
      0x1A,
      0xE1,
      0x00,
      0x00,
    ]);
    expect(sniffSource(bytes), SourceKind.legacyXls);
  });

  test('sniffs HTML including UTF-8 BOM and leading whitespace', () {
    for (final sample in [
      '<!DOCTYPE html><html><body></body></html>',
      '<html><body><table></table></body></html>',
      '<table><tr><td>1</td></tr></table>',
    ]) {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('  \r\n\t$sample'),
      ]);
      expect(sniffSource(bytes), SourceKind.html);
    }
  });

  test('sniffs plain delimited text as text', () {
    final bytes = Uint8List.fromList(utf8.encode('Date,Narration,Amount\n'));
    expect(sniffSource(bytes), SourceKind.text);
  });

  group('binary files', () {
    Uint8List padded(List<int> head) =>
        Uint8List.fromList([...head, ...utf8.encode(' filler text')]);

    test('image and archive signatures are binary', () {
      final signatures = <String, List<int>>{
        'PNG': [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        'JPEG': [0xFF, 0xD8, 0xFF, 0xE0],
        'GIF': [0x47, 0x49, 0x46, 0x38, 0x39, 0x61],
        'WebP': [
          ...utf8.encode('RIFF'),
          0x24,
          0x08,
          0x00,
          0x00,
          ...utf8.encode('WEBP'),
        ],
        'GZIP': [0x1F, 0x8B, 0x08],
        '7-Zip': [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04],
        'RAR': [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00],
      };
      for (final entry in signatures.entries) {
        expect(
          sniffSource(padded(entry.value)),
          SourceKind.binary,
          reason: entry.key,
        );
      }
    });

    test('a RIFF file that is not WebP is not recognised by signature', () {
      final wav = padded([
        ...utf8.encode('RIFF'),
        0x24,
        0x08,
        0x01,
        0x01,
        ...utf8.encode('WAVE'),
      ]);
      expect(sniffSource(wav), SourceKind.text);
    });

    test('a NUL byte inside the first 8,192 bytes is binary', () {
      final bytes = Uint8List.fromList(utf8.encode('a,b\n' * 3000));
      bytes[8191] = 0x00;
      expect(sniffSource(bytes), SourceKind.binary);

      final first = Uint8List.fromList(utf8.encode('Date,Amount\n'))..[3] = 0;
      expect(sniffSource(first), SourceKind.binary);
    });

    test('a NUL byte at offset 8,192 is outside the window', () {
      final bytes = Uint8List.fromList(utf8.encode('a,b\n' * 3000));
      bytes[8192] = 0x00;
      expect(sniffSource(bytes), SourceKind.text);
    });

    test('UTF-16 text with a BOM is still text', () {
      final le = Uint8List.fromList([
        0xFF,
        0xFE,
        for (final unit in 'Date,Amount\n'.codeUnits) ...[unit, 0x00],
      ]);
      final be = Uint8List.fromList([
        0xFE,
        0xFF,
        for (final unit in 'Date,Amount\n'.codeUnits) ...[0x00, unit],
      ]);
      expect(sniffSource(le), SourceKind.text);
      expect(sniffSource(be), SourceKind.text);
    });

    test('a CSV that merely starts with GIF is text', () {
      final bytes = Uint8List.fromList(utf8.encode('GIFT,Amount\nbook,10\n'));
      expect(sniffSource(bytes), SourceKind.text);
    });

    test('PDF, ZIP and OLE2 are decided before the binary check', () {
      final pdf = Uint8List.fromList([...utf8.encode('%PDF-1.7\n'), 0x00]);
      expect(sniffSource(pdf), SourceKind.pdf);
      final ole = Uint8List.fromList([
        0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00, //
      ]);
      expect(sniffSource(ole), SourceKind.legacyXls);
    });
  });

  test('rejects empty input', () {
    expect(
      () => sniffSource(Uint8List(0)),
      throwsA(
        isA<StatementExtractionException>().having(
          (e) => e.message,
          'message',
          'The selected file is empty.',
        ),
      ),
    );
  });
}
