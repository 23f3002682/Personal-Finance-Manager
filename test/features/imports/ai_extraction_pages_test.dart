import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/imports/services/statement_ai_extractor.dart';
import 'package:flutter_test/flutter_test.dart';

// TASK-060 Decisions 5 and 6: the AI sees one chosen page and its header id
// may sit on any page. All statement content below is invented.

ExtractedWord _w(String text, double left, double right, double top) =>
    ExtractedWord(
      text: text,
      left: left,
      top: top,
      right: right,
      bottom: top + 10,
    );

ExtractedLine _l(List<ExtractedWord> words) => ExtractedLine(words);

ExtractedPage _page(int number, List<ExtractedLine> lines) =>
    ExtractedPage(pageNumber: number, width: 595, height: 842, lines: lines);

/// Cover page 1 (with a dated line holding a word outside every column),
/// disclaimer page 2, statement page 3. Page 3 lines: 0 title, 1 opening,
/// 2 header, 3 row 1, 4 row 2, 5 closing.
ExtractedDocument _doc() => ExtractedDocument(
  sourceName: 'synthetic.pdf',
  pages: [
    _page(1, [
      _l([_w('SAMPLE', 40, 80, 20), _w('BANK', 85, 115, 20)]),
      _l([
        _w('01/10/2026', 40, 90, 40),
        _w('Account', 110, 150, 40),
        _w('Summary', 155, 195, 40),
        _w('*', 560, 566, 40),
      ]),
    ]),
    _page(2, [
      _l([
        _w('Computer', 40, 90, 20),
        _w('generated', 95, 145, 20),
        _w('statement', 150, 200, 20),
      ]),
    ]),
    _page(3, [
      _l([_w('Statement', 40, 90, 20), _w('Summary', 95, 135, 20)]),
      _l([
        _w('Opening', 40, 80, 35),
        _w('Balance:', 85, 125, 35),
        _w('1,000.00', 130, 170, 35),
      ]),
      _l([
        _w('Date', 40, 60, 70),
        _w('Description', 110, 170, 70),
        _w('Debit', 300, 330, 70),
        _w('Credit', 380, 410, 70),
        _w('Balance', 460, 500, 70),
      ]),
      _l([
        _w('02/10/2026', 40, 90, 85),
        _w('GROCERY', 110, 150, 85),
        _w('200.00', 300, 335, 85),
        _w('800.00', 460, 495, 85),
      ]),
      _l([
        _w('05/10/2026', 40, 90, 111),
        _w('SALARY', 110, 160, 111),
        _w('100.00', 380, 410, 111),
        _w('900.00', 460, 495, 111),
      ]),
      _l([
        _w('Closing', 40, 80, 160),
        _w('Balance:', 85, 125, 160),
        _w('900.00', 130, 165, 160),
      ]),
    ]),
  ],
);

Map<String, Object?> _answer(String headerLineId) => {
  'statementType': 'bank',
  'headerLineId': headerLineId,
  'columns': [
    {'field': 'date', 'left': 36, 'right': 95},
    {'field': 'narration', 'left': 100, 'right': 290},
    {'field': 'debit', 'left': 295, 'right': 340},
    {'field': 'credit', 'left': 375, 'right': 415},
    {'field': 'balance', 'left': 455, 'right': 505},
  ],
  'dateHasTime': false,
  'twoDigitYear': false,
  'newestFirst': false,
  'unsignedAmountMeans': 'none',
  'summaryLabels': [
    {'label': 'Opening Balance', 'field': 'openingBalance'},
    {'label': 'Closing Balance', 'field': 'closingBalance'},
  ],
};

LayoutProposal _validate(String headerLineId, {ExtractedDocument? against}) {
  final doc = _doc();
  return validateLayoutProposal(
    _answer(headerLineId),
    doc: against ?? doc,
    sent: layoutRequestFor(doc).sent,
  );
}

void _expectRejected(LayoutProposal proposal, LayoutRejection reason) {
  expect(proposal, isA<LayoutRejected>());
  expect((proposal as LayoutRejected).reason, reason);
}

void main() {
  group('layoutRequestFor one page', () {
    test('defaults to the suggested table page and sends only it', () {
      final request = layoutRequestFor(_doc());

      expect(request.sent.level, MaskLevel.structure);
      expect(request.sent.lines, hasLength(6));
      expect(request.sent.lines.length, lessThanOrEqualTo(60));
      expect(request.sent.lines.every((l) => l.id.startsWith('p3l')), isTrue);
      expect(request.sent.lines.first.id, 'p3l1');
      for (final line in request.payload.body.split('\n')) {
        expect(line, startsWith('p3l'));
      }
      // Cover text never leaves the device.
      expect(request.payload.body, isNot(contains('SAMPLE')));
      expect(request.payload.body, isNot(contains('GROCERY')));
    });

    test('an explicit page number sends that page only', () {
      final request = layoutRequestFor(_doc(), pageNumber: 2);

      expect(request.sent.lines, hasLength(1));
      expect(request.sent.lines.single.id, 'p2l1');
    });

    test('a page number not in the document is an ArgumentError', () {
      expect(
        () => layoutRequestFor(_doc(), pageNumber: 7),
        throwsArgumentError,
      );
    });

    test('at most 60 structure-masked lines of the chosen page', () {
      final long = ExtractedDocument(
        sourceName: 'synthetic.pdf',
        pages: [
          _page(1, [
            _l([_w('SAMPLE', 40, 80, 20)]),
          ]),
          _page(2, [
            for (var i = 0; i < 70; i++)
              _l([
                _w('0${i % 9 + 1}/10/2026', 40, 90, 10.0 + i * 11),
                _w('RAHUL', 110, 150, 10.0 + i * 11),
                _w('1,234.56', 300, 340, 10.0 + i * 11),
              ]),
          ]),
        ],
      );

      final request = layoutRequestFor(long);

      expect(request.sent.lines, hasLength(60));
      expect(request.sent.lines.every((l) => l.id.startsWith('p2l')), isTrue);
      expect(request.payload.body, isNot(contains('RAHUL')));
      expect(request.payload.body, isNot(contains('1,234.56')));
    });
  });

  group('validateLayoutProposal with a header on page 3', () {
    test('p3l3 is accepted; cover pages add no rows', () {
      final proposal = _validate('p3l3');

      expect(proposal, isA<LayoutAccepted>());
      final accepted = proposal as LayoutAccepted;
      expect(accepted.headerPageNumber, 3);
      expect(accepted.headerLineIndex, 2);
      final statement = accepted.statement;
      expect(statement.rows, hasLength(2));
      expect(statement.rows.every((r) => r.sourcePage == 3), isTrue);
      expect([
        ...statement.issues.map((i) => i.code),
        ...statement.rows.expand((r) => r.issues).map((i) => i.code),
      ], isNot(contains('misaligned_row')));
      expect(statement.metadata.openingBalance, const Money(100000));
      expect(statement.metadata.closingBalance, const Money(90000));

      // Why the table start matters: without it the cover line is a row.
      final whole = parseWithLayout(
        _doc(),
        accepted.layout,
        parserId: 'pdf-layout-ai/v1',
      );
      expect(
        whole.rows.expand((r) => r.issues).map((i) => i.code),
        contains('misaligned_row'),
      );
    });

    test('an id for a page that was not sent is a headerLine rejection', () {
      _expectRejected(_validate('p1l2'), LayoutRejection.headerLine);
    });

    test('malformed ids are headerLine rejections', () {
      for (final id in ['p03l1', 'p3l0', 'P3L1', 'p3l', 'p3l03', 'p3l1 ']) {
        _expectRejected(_validate(id), LayoutRejection.headerLine);
      }
    });

    test('a header below the first dated line of its page is rejected', () {
      _expectRejected(_validate('p3l5'), LayoutRejection.headerLine);
    });

    test('a header page missing from the document is rejected', () {
      final doc = _doc();
      final withoutPage3 = ExtractedDocument(
        sourceName: doc.sourceName,
        pages: doc.pages.take(2).toList(),
      );

      _expectRejected(
        _validate('p3l3', against: withoutPage3),
        LayoutRejection.headerLine,
      );
    });

    test('a header index past the document page length is rejected without '
        'throwing (NA-3b)', () {
      final doc = _doc();
      final shorterPage3 = ExtractedDocument(
        sourceName: doc.sourceName,
        pages: [
          doc.pages[0],
          doc.pages[1],
          _page(3, doc.pages[2].lines.take(2).toList()),
        ],
      );

      _expectRejected(
        _validate('p3l3', against: shorterPage3),
        LayoutRejection.headerLine,
      );
    });
  });
}
