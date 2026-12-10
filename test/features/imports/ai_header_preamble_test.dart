// P2-9 part 1: a dated preamble line without an amount above the table no
// longer bounds the AI-proposed header line.
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:flutter_test/flutter_test.dart';

// All statement content below is invented.

ExtractedWord _w(String text, double left, double right, double top) =>
    ExtractedWord(
      text: text,
      left: left,
      top: top,
      right: right,
      bottom: top + 10,
    );

ExtractedLine _l(List<ExtractedWord> words) => ExtractedLine(words);

ExtractedLine _headerLine(double top) => _l([
  _w('Date', 40, 60, top),
  _w('Description', 110, 170, top),
  _w('Debit', 300, 330, top),
  _w('Credit', 380, 410, top),
  _w('Balance', 460, 500, top),
]);

/// Line indexes: 0 title, 1 opening, 2 account line, then [beforeHeader],
/// the header, row 1, [afterRow1], row 2, closing.
ExtractedDocument _doc({
  List<ExtractedLine> beforeHeader = const [],
  List<ExtractedLine> afterRow1 = const [],
}) => ExtractedDocument(
  sourceName: 'synthetic.pdf',
  pages: [
    ExtractedPage(
      pageNumber: 1,
      width: 595,
      height: 842,
      lines: [
        _l([_w('SAMPLE', 40, 80, 20), _w('BANK', 85, 115, 20)]),
        _l([
          _w('Opening', 40, 80, 35),
          _w('Balance:', 85, 125, 35),
          _w('1,000.00', 130, 170, 35),
        ]),
        _l([
          _w('Account', 40, 80, 50),
          _w('Balance:', 85, 125, 50),
          _w('1,000.00', 130, 170, 50),
        ]),
        ...beforeHeader,
        _headerLine(70),
        _l([
          _w('02/04/2025', 40, 90, 85),
          _w('GROCERY', 110, 145, 85),
          _w('200.00', 300, 335, 85),
          _w('800.00', 460, 495, 85),
        ]),
        ...afterRow1,
        _l([
          _w('05/04/2025', 40, 90, 111),
          _w('SALARY', 110, 160, 111),
          _w('100.00', 380, 410, 111),
          _w('900.00', 460, 495, 111),
        ]),
        _l([
          _w('Closing', 40, 80, 160),
          _w('Balance:', 85, 125, 160),
          _w('900.00', 130, 165, 160),
        ]),
      ],
    ),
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

LayoutProposal _validate(String headerLineId, ExtractedDocument doc) =>
    validateLayoutProposal(
      _answer(headerLineId),
      doc: doc,
      sent: MaskingService.document(
        doc,
        level: MaskLevel.structure,
        maxPages: 1,
        maxLinesPerPage: 60,
      ),
    );

void _expectRejected(LayoutProposal proposal, LayoutRejection reason) {
  expect(proposal, isA<LayoutRejected>());
  expect((proposal as LayoutRejected).reason, reason);
}

/// `Statement Date: 01/04/2025`: the label sits left of every column and the
/// date word inside the proposed date column (36..95).
ExtractedLine _preamble({bool withBalance = false}) => _l([
  _w('Statement', 0, 18, 58),
  _w('Date:', 20, 30, 58),
  _w('01/04/2025', 40, 90, 58),
  if (withBalance) _w('1,000.00', 460, 495, 58),
]);

void main() {
  test('a dated preamble line without an amount above the header is '
      'accepted with that header', () {
    final doc = _doc(beforeHeader: [_preamble()]);
    final proposal = _validate('p1l5', doc);
    expect(proposal, isA<LayoutAccepted>());
    final accepted = proposal as LayoutAccepted;
    expect(accepted.headerLineIndex, 4);
    expect(accepted.statement.rows, hasLength(2));
  });

  test('the same preamble line with an amount in the balance column still '
      'bounds the header', () {
    final doc = _doc(beforeHeader: [_preamble(withBalance: true)]);
    _expectRejected(_validate('p1l5', doc), LayoutRejection.headerLine);
  });

  test('a header below the first real transaction row is still rejected', () {
    final doc = _doc(beforeHeader: [_preamble()], afterRow1: [_headerLine(98)]);
    _expectRejected(_validate('p1l7', doc), LayoutRejection.headerLine);
  });
}
