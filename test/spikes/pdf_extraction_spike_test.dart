// Phase 0 spike (P0-22): prove pdfrx/PDFium can extract positioned text from a
// PDF on the host, and handles passwords / bad input safely.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../helpers/synthetic_pdf.dart';

void main() {
  const extractor = PdfTextExtractor();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  test(
    'raw engine supplies one box per Unicode scalar for synthetic text',
    () async {
      final bytes = await buildSyntheticBankStatement(kSyntheticRows);
      final pdf = await PdfDocument.openData(bytes);
      try {
        final raw = (await pdf.pages.single.loadText())!;
        expect(raw.charRects, hasLength(raw.fullText.runes.length));

        final words = wordsFromCharacters(
          fullText: raw.fullText,
          charRects: [
            for (final r in raw.charRects)
              (left: r.left, top: r.top, right: r.right, bottom: r.bottom),
          ],
          pageWidth: pdf.pages.single.width,
          pageHeight: pdf.pages.single.height,
        );
        expect(
          words.map((w) => w.text).join(),
          raw.fullText.replaceAll(RegExp(r'\s', unicode: true), ''),
        );
      } finally {
        await pdf.dispose();
      }
    },
  );

  test(
    'extracts supplementary Unicode with native UTF-16 surrogate boxes',
    () async {
      final bytes = _supplementaryUnicodePdf();
      final pdf = await PdfDocument.openData(bytes);
      try {
        final raw = (await pdf.pages.single.loadText())!;
        expect(raw.fullText, '\u{1f600}');
        expect(raw.fullText.length, 2);
        expect(raw.charRects, hasLength(2));
        expect(raw.charRects[0], raw.charRects[1]);
      } finally {
        await pdf.dispose();
      }
      final doc = await extractor.extract(
        bytes,
        sourceName: 'synthetic-unicode.pdf',
      );
      expect(doc.fullText, '\u{1f600}');
      expect(doc.pages.single.lines.single.words.single.width, greaterThan(0));
    },
  );

  test('extracts lines with coordinates from a generated PDF', () async {
    final bytes = await buildSyntheticBankStatement(kSyntheticRows);
    final doc = await extractor.extract(bytes, sourceName: 'synthetic.pdf');

    expect(doc.pages, hasLength(1));
    expect(doc.hasTextLayer, isTrue);

    final texts = doc.allLines.map((l) => l.text).toList();
    expect(texts.first, contains('SAMPLE BANK LIMITED'));
    final headerLine = doc.allLines.firstWhere(
      (l) => l.text.contains('Description'),
    );
    expect(headerLine.text, 'Date Description Ref No Debit Credit Balance');

    // Header words are ordered left to right at the expected x positions.
    final xs = headerLine.words.map((w) => w.left).toList();
    expect(xs, orderedEquals([...xs]..sort()));
    final debitWord = headerLine.words.firstWhere((w) => w.text == 'Debit');
    expect((debitWord.left - SyntheticColumns.debit).abs(), lessThan(3));

    // A data row keeps its column cells apart.
    final groceryLine = doc.allLines.firstWhere(
      (l) => l.text.contains('GROCERY MART'),
    );
    expect(groceryLine.text, contains('02/04/2025'));
    expect(groceryLine.text, contains('1,250.50'));
    expect(groceryLine.text, contains('8,749.50'));
    expect(
      groceryLine.textBetween(
        SyntheticColumns.debit - 5,
        SyntheticColumns.credit - 5,
      ),
      '1,250.50',
    );

    // Lines run top to bottom.
    final tops = doc.pages.single.lines.map((l) => l.top).toList();
    expect(tops, orderedEquals([...tops]..sort()));
  });

  test('keeps page order for multi-page documents', () async {
    final rows = List.generate(
      40,
      (i) => SyntheticRow(
        '01/05/2025',
        'ROW-${i.toString().padLeft(3, '0')}',
        debit: '${i + 1}.00',
      ),
    );
    final bytes = await buildSyntheticBankStatement(rows, rowsPerPage: 25);
    final doc = await extractor.extract(bytes, sourceName: 'multi.pdf');
    expect(doc.pages, hasLength(2));
    expect(doc.pages[0].text, contains('ROW-000'));
    expect(doc.pages[1].text, contains('ROW-039'));
    expect(doc.pages[1].text, isNot(contains('ROW-000')));
  });

  test(
    'rejects empty, oversized and non-PDF input with clear errors',
    () async {
      await expectLater(
        extractor.extract(Uint8List(0), sourceName: 'empty.pdf'),
        throwsA(isA<StatementExtractionException>()),
      );
      await expectLater(
        const PdfTextExtractor(maxBytes: 10)
            .extract(Uint8List(11), sourceName: 'big.pdf'),
        throwsA(isA<StatementExtractionException>()),
      );
      await expectLater(
        extractor.extract(
          Uint8List.fromList('this is not a pdf at all'.codeUnits),
          sourceName: 'text.pdf',
        ),
        throwsA(isA<StatementExtractionException>()),
      );
    },
  );

  test(
    'enforces page, dimension and raw text budgets without partial output',
    () async {
      final bytes = await buildSyntheticPdf([
        [const PdfText('SYNTHETIC PAGE ONE', 40, 40)],
        [const PdfText('SYNTHETIC PAGE TWO', 40, 40)],
      ]);
      for (final limited in [
        const PdfTextExtractor(maxPages: 1),
        const PdfTextExtractor(maxPageDimension: 500),
        const PdfTextExtractor(maxCharactersPerPage: 10),
        const PdfTextExtractor(maxCharacters: 25),
      ]) {
        await expectLater(
          limited.extract(bytes, sourceName: 'synthetic-limits.pdf'),
          throwsA(isA<StatementExtractionException>()),
        );
      }
      // Exactly the raw-text budgets are accepted, not treated as over-limit.
      final pdf = await PdfDocument.openData(bytes);
      late int perPage;
      late int total;
      try {
        final lengths = [
          for (final page in pdf.pages)
            (await page.loadText())!.fullText.length,
        ];
        perPage = lengths.reduce((a, b) => a > b ? a : b);
        total = lengths.fold(0, (a, b) => a + b);
      } finally {
        await pdf.dispose();
      }
      final doc = await PdfTextExtractor(
        maxBytes: bytes.length,
        maxPages: 2,
        maxCharactersPerPage: perPage,
        maxCharacters: total,
      ).extract(bytes, sourceName: 'synthetic-boundaries.pdf');
      expect(doc.pages, hasLength(2));
    },
  );

  test('accepts an empty text layer without inventing text', () async {
    final bytes = await buildSyntheticPdf([[]]);
    final doc = await extractor.extract(bytes, sourceName: 'blank.pdf');
    expect(doc.pages, hasLength(1));
    expect(doc.fullText, isEmpty);
    expect(doc.hasTextLayer, isFalse);
  });

  group('password protected (committed synthetic fixture)', () {
    final file = File('test/fixtures/synthetic/bank_basic_encrypted.pdf');
    const password = 'test1234';

    setUpAll(() {
      expect(
        file.existsSync(),
        isTrue,
        reason: 'Required committed synthetic encrypted fixture is missing.',
      );
    });

    test('asks for a password and reads the text when it is correct', () async {
      final bytes = file.readAsBytesSync();
      final prompts = <bool>[];
      final doc = await extractor.extract(
        bytes,
        sourceName: 'enc.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          prompts.add(previousAttemptFailed);
          return password;
        },
      );
      expect(prompts, [false]);
      expect(doc.fullText, contains('GROCERY MART'));
    });

    test('no prompt callback → password required', () async {
      await expectLater(
        extractor.extract(file.readAsBytesSync(), sourceName: 'enc.pdf'),
        throwsA(isA<PdfPasswordRequiredException>()),
      );
    });

    test('wrong password then cancel → wrong password error', () async {
      var calls = 0;
      await expectLater(
        extractor.extract(
          file.readAsBytesSync(),
          sourceName: 'enc.pdf',
          passwordPrompt: ({required previousAttemptFailed}) async {
            calls++;
            return calls == 1 ? 'wrong-password' : null;
          },
        ),
        throwsA(isA<PdfWrongPasswordException>()),
      );
      expect(calls, 2);
    });

    test('canceling the first prompt still means password required', () async {
      await expectLater(
        extractor.extract(
          file.readAsBytesSync(),
          sourceName: 'enc.pdf',
          passwordPrompt: ({required previousAttemptFailed}) async => null,
        ),
        throwsA(isA<PdfPasswordRequiredException>()),
      );
    });

    test('bounds repeated wrong passwords and reports retry state', () async {
      final prompts = <bool>[];
      await expectLater(
        extractor.extract(
          file.readAsBytesSync(),
          sourceName: 'enc.pdf',
          passwordPrompt: ({required previousAttemptFailed}) async {
            prompts.add(previousAttemptFailed);
            return 'wrong-password';
          },
        ),
        throwsA(isA<PdfWrongPasswordException>()),
      );
      expect(prompts, [false, true, true]);
    });

    test('permits a correct password after a failed attempt', () async {
      final prompts = <bool>[];
      final doc = await extractor.extract(
        file.readAsBytesSync(),
        sourceName: 'enc.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          prompts.add(previousAttemptFailed);
          return previousAttemptFailed ? password : 'wrong-password';
        },
      );
      expect(prompts, [false, true]);
      expect(doc.fullText, contains('GROCERY MART'));
    });
  });

  group('wordsFromCharacters', () {
    CharBox box(double left, double width) =>
        (left: left, top: 800, right: left + width, bottom: 790);

    test('splits on whitespace and on wide gaps; flips the y axis', () {
      final words = wordsFromCharacters(
        fullText: 'AB CD  EF',
        charRects: [
          box(0, 5),
          box(5, 5),
          box(10, 5), // space
          box(15, 5),
          box(20, 5),
          box(25, 5), // space
          box(30, 5), // space
          box(35, 5),
          box(40, 5),
        ],
        pageWidth: 595,
        pageHeight: 842,
      );
      expect(words.map((w) => w.text), ['AB', 'CD', 'EF']);
      expect(words.first.top, 42); // 842 - 800
      expect(words.first.bottom, 52); // 842 - 790
      expect(words[1].left, 15);

      final gapped = wordsFromCharacters(
        fullText: 'ABCD',
        charRects: [box(0, 5), box(5, 5), box(40, 5), box(45, 5)],
        pageWidth: 595,
        pageHeight: 842,
      );
      expect(gapped.map((w) => w.text), ['AB', 'CD']);
    });
  });

  group('groupWordsIntoLines', () {
    ExtractedWord w(String t, double left, double top) => ExtractedWord(
      text: t,
      left: left,
      top: top,
      right: left + 20,
      bottom: top + 10,
    );

    test('clusters by vertical position and orders each line by x', () {
      final lines = groupWordsIntoLines([
        w('B', 50, 100.5),
        w('A', 10, 100),
        w('D', 50, 120),
        w('C', 10, 120.4),
      ]);
      expect(lines.map((l) => l.text), ['A B', 'C D']);
    });
  });
}

// An ASCII-only PDF source maps one Helvetica glyph to a supplementary scalar.
// No external font/data is needed to exercise PDFium's actual Unicode indexing.
Uint8List _supplementaryUnicodePdf() {
  const content = 'BT /F1 12 Tf 20 150 Td <01> Tj ET';
  const cmap = '''/CIDInit /ProcSet findresource begin
12 dict begin
begincmap
/CIDSystemInfo << /Registry (Synthetic) /Ordering (Unicode) /Supplement 0 >> def
/CMapName /SyntheticUnicode def
/CMapType 2 def
1 begincodespacerange
<00> <FF>
endcodespacerange
1 beginbfchar
<01> <D83DDE00>
endbfchar
endcmap
CMapName currentdict /CMap defineresource pop
end
end''';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] '
        '/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica '
        '/Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding '
        '/Differences [1 /A] >> /ToUnicode 6 0 R >>',
    '<< /Length ${cmap.length} >>\nstream\n$cmap\nendstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}
