import 'dart:typed_data';

import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:flutter_test/flutter_test.dart';

const _box = (left: 10.0, top: 90.0, right: 15.0, bottom: 80.0);
const _point = (left: 0.0, top: 0.0, right: 0.0, bottom: 0.0);

List<ExtractedWord> _words(String text, List<CharBox> boxes) =>
    wordsFromCharacters(
      fullText: text,
      charRects: boxes,
      pageWidth: 100,
      pageHeight: 100,
    );

void main() {
  group('PDF evidence alignment', () {
    for (final evidence in [
      (text: 'AB', boxes: [_box]),
      (text: 'A', boxes: [_box, _box]),
      (text: '', boxes: [_box]),
      (text: ' ', boxes: <CharBox>[]),
    ]) {
      test(
        'rejects mismatch ${evidence.text.length}/${evidence.boxes.length}',
        () {
          expect(
            () => _words(evidence.text, evidence.boxes),
            throwsA(isA<StatementExtractionException>()),
          );
        },
      );
    }

    test('accepts duplicate UTF-16 boxes for a surrogate pair', () {
      final words = _words('A\u{1f600}B', [
        _box,
        (left: 15, top: 90, right: 20, bottom: 80),
        (left: 15, top: 90, right: 20, bottom: 80),
        (left: 20, top: 90, right: 25, bottom: 80),
      ]);
      expect(words.single.text, 'A\u{1f600}B');
      expect(words.single.right, 25);
    });

    test(
      'rejects ambiguous surrogate boxes instead of assigning a location',
      () {
        expect(
          () => _words('\u{1f600}', [
            _box,
            (left: 50, top: 90, right: 55, bottom: 80),
          ]),
          throwsA(isA<StatementExtractionException>()),
        );
        expect(
          () => _words('\u{1f600}', [_box, _box, _box]),
          throwsA(isA<StatementExtractionException>()),
        );
      },
    );

    test('uses Unicode scalar indexing rather than truncating UTF-16', () {
      final words = _words('A\u{1f600}B', [
        _box,
        (left: 15, top: 90, right: 20, bottom: 80),
        (left: 20, top: 90, right: 25, bottom: 80),
      ]);
      expect(words.single.text, 'A\u{1f600}B');
      expect(words.single.right, 25);
    });

    for (final text in ['\ud800', '\udfff', '\u0000', '\u0001', '\u007f']) {
      test('rejects unmapped or invalid scalar ${text.codeUnitAt(0)}', () {
        expect(
          () => _words(text, [_box]),
          throwsA(isA<StatementExtractionException>()),
        );
      });
    }

    test('normalizes PDFium U+0002 line-end hyphen to ASCII hyphen', () {
      final words = _words('A\u0002', [
        (left: 10, top: 90, right: 15, bottom: 80),
        (left: 15.5, top: 86, right: 17.2, bottom: 85.4),
      ]);
      expect(words.single.text, 'A-');
      expect(words.single.right, 17.2);
    });

    test('permits synthetic separator point boxes and Unicode whitespace', () {
      final separators = ' \r\n\t\u000b\u000c\u00a0\u2007\u202f\u2028\u2029';
      final words = _words('A${separators}B', [
        _box,
        for (var i = 0; i < separators.length; i++) _point,
        _box,
      ]);
      expect(words.map((w) => w.text), ['A', 'B']);
      expect(_words('', []), isEmpty);
    });

    test('separates vertically disjoint text even without a newline', () {
      final words = _words('AB', [
        _box,
        (left: 10, top: 70, right: 15, bottom: 60),
      ]);
      expect(words.map((w) => w.text), ['A', 'B']);
      expect(groupWordsIntoLines(words).map((l) => l.text), ['A', 'B']);
    });
  });

  group('PDF character geometry', () {
    final invalid = <String, CharBox>{
      'NaN': (left: double.nan, top: 90, right: 15, bottom: 80),
      'infinite': (left: 10, top: double.infinity, right: 15, bottom: 80),
      'negative': (left: -1, top: 90, right: 15, bottom: 80),
      'below page': (left: 10, top: 90, right: 15, bottom: -1),
      'past width': (left: 10, top: 90, right: 101, bottom: 80),
      'past height': (left: 10, top: 101, right: 15, bottom: 80),
      'reversed x': (left: 20, top: 90, right: 15, bottom: 80),
      'reversed y': (left: 10, top: 80, right: 15, bottom: 90),
    };
    for (final entry in invalid.entries) {
      for (final text in ['A', ' ']) {
        test('rejects ${entry.key} on ${text == ' ' ? 'space' : 'text'}', () {
          expect(
            () => _words(text, [entry.value]),
            throwsA(isA<StatementExtractionException>()),
          );
        });
      }
    }
    for (final box in [
      _point,
      (left: 10.0, top: 90.0, right: 10.0, bottom: 80.0),
      (left: 10.0, top: 80.0, right: 15.0, bottom: 80.0),
    ]) {
      test('rejects visible text with zero-area box $box', () {
        for (final boxes in [
          [box],
          [box, _box],
          [_box, box],
        ]) {
          final text = boxes.length == 1 ? 'A' : 'AB';
          expect(
            () => _words(text, boxes),
            throwsA(isA<StatementExtractionException>()),
          );
        }
      });
    }
    test('keeps narrow punctuation attached to ordinary amounts', () {
      final words = _words('1,2', [
        (left: 10, top: 90, right: 12.3, bottom: 83.7),
        (left: 14.8, top: 84.6, right: 15.7, bottom: 82.4),
        (left: 16.7, top: 90, right: 21, bottom: 83.7),
      ]);
      expect(words.single.text, '1,2');
    });

    test('keeps edge-of-page geometry without clipping', () {
      final words = _words('X', [(left: 0, top: 100, right: 100, bottom: 0)]);
      expect(words.single.left, 0);
      expect(words.single.top, 0);
      expect(words.single.right, 100);
      expect(words.single.bottom, 100);
    });
  });

  group('PDF extraction configuration', () {
    for (final extractor in [
      const PdfTextExtractor(maxBytes: 0),
      const PdfTextExtractor(maxPages: -1),
      const PdfTextExtractor(maxCharactersPerPage: 0),
      const PdfTextExtractor(maxCharacters: -1),
      const PdfTextExtractor(maxPageDimension: double.nan),
      const PdfTextExtractor(maxPageDimension: double.infinity),
      const PdfTextExtractor(maxPageDimension: 0),
      const PdfTextExtractor(maxPasswordAttempts: 0),
    ]) {
      test(
        'rejects invalid limits before opening an engine document $extractor',
        () async {
          await expectLater(
            extractor.extract(Uint8List(1), sourceName: 'unused.pdf'),
            throwsArgumentError,
          );
        },
      );
    }
    for (final value in [0.0, -1.0, double.nan, double.infinity]) {
      test('rejects page dimension $value', () {
        for (final width in [true, false]) {
          expect(
            () => wordsFromCharacters(
              fullText: '',
              charRects: [],
              pageWidth: width ? value : 100,
              pageHeight: width ? 100 : value,
            ),
            throwsA(isA<StatementExtractionException>()),
          );
        }
      });
    }
    for (final value in [-1.0, double.nan, double.infinity]) {
      test(
        'rejects invalid grouping parameters $value even for empty text',
        () {
          expect(
            () => wordsFromCharacters(
              fullText: '',
              charRects: [],
              pageWidth: 100,
              pageHeight: 100,
              gapFactor: value,
            ),
            throwsArgumentError,
          );
          expect(
            () => groupWordsIntoLines([], tolerance: value),
            throwsArgumentError,
          );
        },
      );
    }
  });

  test('rejects finite grouping parameters that overflow derived limits', () {
    expect(
      () => wordsFromCharacters(
        fullText: 'A',
        charRects: [_box],
        pageWidth: 100,
        pageHeight: 100,
        gapFactor: double.maxFinite,
      ),
      throwsArgumentError,
    );
    expect(
      () => groupWordsIntoLines(const [
        ExtractedWord(text: 'A', left: 0, top: 0, right: 10, bottom: 10),
      ], tolerance: double.maxFinite),
      throwsArgumentError,
    );
  });

  group('provider-independent geometry validation', () {
    test('rejects invalid const word geometry at line/grouping boundaries', () {
      for (final word in [
        const ExtractedWord(text: 'X', left: 0, top: 0, right: 0, bottom: 10),
        const ExtractedWord(
          text: 'X',
          left: 0,
          top: double.nan,
          right: 10,
          bottom: 10,
        ),
        const ExtractedWord(text: '', left: 0, top: 0, right: 10, bottom: 10),
        const ExtractedWord(text: 'X', left: -1, top: 0, right: 10, bottom: 10),
      ]) {
        expect(() => ExtractedLine([word]), throwsArgumentError);
        expect(() => groupWordsIntoLines([word]), throwsArgumentError);
      }
    });

    test('validates page number, dimensions and contained word bounds', () {
      final lines = [
        ExtractedLine(const [
          ExtractedWord(text: 'X', left: 0, top: 0, right: 10, bottom: 10),
        ]),
      ];
      for (final dimensions in [
        (number: 0, width: 100.0, height: 100.0),
        (number: 1, width: double.infinity, height: 100.0),
        (number: 1, width: 100.0, height: double.nan),
        (number: 1, width: 0.0, height: 100.0),
        (number: 1, width: 5.0, height: 100.0),
        (number: 1, width: 100.0, height: 5.0),
      ]) {
        expect(
          () => ExtractedPage(
            pageNumber: dimensions.number,
            width: dimensions.width,
            height: dimensions.height,
            lines: lines,
          ),
          throwsArgumentError,
        );
      }
    });
  });
}
