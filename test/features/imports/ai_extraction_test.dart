import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../helpers/synthetic_pdf.dart';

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

/// Page 1 of a small bank statement. Line indexes: 0 title, 1 opening,
/// 2 masked-label line, then [beforeHeader], the header, row 1, [afterRow1],
/// row 2, [afterRow2], closing.
ExtractedDocument _doc({
  List<ExtractedLine> beforeHeader = const [],
  List<ExtractedLine> afterRow1 = const [],
  List<ExtractedLine> afterRow2 = const [],
  List<String> row1Narration = const ['GROCERY'],
}) {
  var x = 110.0;
  final narrationWords = <ExtractedWord>[];
  for (final word in row1Narration) {
    final width = word.length * 5.0;
    narrationWords.add(_w(word, x, x + width, 85));
    x += width + 4;
  }
  return ExtractedDocument(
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
          _l([
            _w('Date', 40, 60, 70),
            _w('Description', 110, 170, 70),
            _w('Debit', 300, 330, 70),
            _w('Credit', 380, 410, 70),
            _w('Balance', 460, 500, 70),
          ]),
          _l([
            _w('02/04/2025', 40, 90, 85),
            ...narrationWords,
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
          ...afterRow2,
          _l([
            _w('Closing', 40, 80, 160),
            _w('Balance:', 85, 125, 160),
            _w('900.00', 130, 165, 160),
          ]),
        ],
      ),
    ],
  );
}

List<Map<String, Object?>> _columns() => [
  {'field': 'date', 'left': 36, 'right': 95},
  {'field': 'narration', 'left': 100, 'right': 290},
  {'field': 'debit', 'left': 295, 'right': 340},
  {'field': 'credit', 'left': 375, 'right': 415},
  {'field': 'balance', 'left': 455, 'right': 505},
];

Map<String, Object?> _answer({
  String headerLineId = 'p1l4',
  List<Map<String, Object?>>? columns,
  List<Map<String, Object?>>? labels,
}) => {
  'statementType': 'bank',
  'headerLineId': headerLineId,
  'columns': columns ?? _columns(),
  'dateHasTime': false,
  'twoDigitYear': false,
  'newestFirst': false,
  'unsignedAmountMeans': 'none',
  'summaryLabels':
      labels ??
      [
        {'label': 'Opening Balance', 'field': 'openingBalance'},
        {'label': 'Closing Balance', 'field': 'closingBalance'},
      ],
};

Map<String, Object?> _with(String key, Object? value) =>
    {..._answer()}..[key] = value;

List<Map<String, Object?>> _columnsWith(int index, String key, Object? value) {
  final columns = _columns();
  columns[index] = {...columns[index]}..[key] = value;
  return columns;
}

MaskedDocument _sent(ExtractedDocument doc) => MaskingService.document(
  doc,
  level: MaskLevel.structure,
  maxPages: 1,
  maxLinesPerPage: 60,
);

LayoutProposal _validate(Map<String, Object?> answer, [ExtractedDocument? d]) {
  final doc = d ?? _doc();
  return validateLayoutProposal(answer, doc: doc, sent: _sent(doc));
}

void _expectRejected(LayoutProposal proposal, LayoutRejection reason) {
  expect(proposal, isA<LayoutRejected>());
  expect((proposal as LayoutRejected).reason, reason);
}

void main() {
  group('accepted proposals', () {
    test('a correct answer is accepted; every value comes from the doc', () {
      final proposal = _validate(_answer());
      expect(proposal, isA<LayoutAccepted>());
      final accepted = proposal as LayoutAccepted;
      expect(accepted.headerLineIndex, 3);
      expect(accepted.statement.parserId, 'pdf-layout-ai/v1');
      expect(accepted.layout.headerSynonyms, isEmpty);
      expect(accepted.layout.dateOrder, DateOrder.dayFirst);
      expect(accepted.layout.twoDigitYearCentury, isNull);
      expect(accepted.layout.unsignedAmountMeans, isNull);
      expect(accepted.layout.summaryLabels, {
        'Opening Balance': 'openingBalance',
        'Closing Balance': 'closingBalance',
      });
      final rows = accepted.statement.rows;
      expect(rows, hasLength(2));
      expect(rows[0].date, LocalDate(2025, 4, 2));
      expect(rows[0].amount, const Money(20000));
      expect(rows[0].direction, EntryDirection.debit);
      expect(rows[1].amount, const Money(10000));
      expect(rows[1].direction, EntryDirection.credit);
      expect(accepted.statement.metadata.openingBalance, const Money(100000));
      expect(accepted.statement.metadata.closingBalance, const Money(90000));
    });

    test('columns are sorted by left and flags map onto the layout', () {
      final answer = _answer(columns: _columns().reversed.toList())
        ..['twoDigitYear'] = true
        ..['dateHasTime'] = true
        ..['newestFirst'] = true;
      final accepted = _validate(answer) as LayoutAccepted;
      final lefts = [for (final c in accepted.layout.columns) c.left];
      expect(lefts, [36, 100, 295, 375, 455]);
      expect(accepted.layout.twoDigitYearCentury, 2000);
      expect(accepted.layout.dateHasTime, isTrue);
      expect(accepted.layout.newestFirst, isTrue);
    });

    test('different column ranges give the same values (values are not from '
        'the answer)', () {
      final wide = _answer(
        columns: [
          {'field': 'date', 'left': 30.5, 'right': 99.5},
          {'field': 'narration', 'left': 99.5, 'right': 292},
          {'field': 'debit', 'left': 292, 'right': 350.25},
          {'field': 'credit', 'left': 360, 'right': 420},
          {'field': 'balance', 'left': 440, 'right': 520},
        ],
      );
      final a = (_validate(_answer()) as LayoutAccepted).statement;
      final b = (_validate(wide) as LayoutAccepted).statement;
      expect(
        [for (final r in b.rows) r.amount],
        [for (final r in a.rows) r.amount],
      );
      expect(
        [for (final r in b.rows) r.date],
        [for (final r in a.rows) r.date],
      );
    });

    test('a dated amount line above the table or below it is not an '
        'uncovered line (range is first..last row-start, 0-based)', () {
      final doc = _doc(
        beforeHeader: [
          _l([_w('01/04/2025', 200, 250, 58), _w('1,000.00', 260, 300, 58)]),
        ],
        afterRow2: [
          _l([_w('30/04/2025', 200, 250, 140), _w('1,234.00', 260, 300, 140)]),
        ],
      );
      final proposal = _validate(_answer(headerLineId: 'p1l5'), doc);
      expect(proposal, isA<LayoutAccepted>());
      expect((proposal as LayoutAccepted).headerLineIndex, 4);
    });
  });

  group('synthetic PDFs (TASK-027 fixtures)', () {
    const extractor = PdfTextExtractor();

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await pdfrxInitialize();
    });

    String headerId(ExtractedDocument doc) {
      final index = doc.pages.first.lines.indexWhere(
        (l) => l.text.contains('Description'),
      );
      expect(index, greaterThanOrEqualTo(0));
      return 'p1l${index + 1}';
    }

    test('bank PDF: accepted and reconciles', () async {
      final page1 = <PdfText>[
        const PdfText('SAMPLE BANK SAVINGS ACCOUNT', 40, 30, size: 12),
        const PdfText('Statement From: 01/04/2025', 40, 52),
        const PdfText('Statement To: 30/04/2025', 260, 52),
        const PdfText('Opening Balance: Rs. 10,000.00', 40, 70),
        const PdfText('Date', 40, 100),
        const PdfText('Value Date', 104, 100),
        const PdfText('Description', 162, 100),
        const PdfText('Debit', 400, 100, alignRight: true),
        const PdfText('Credit', 485, 100, alignRight: true),
        const PdfText('Closing Balance', 570, 100, alignRight: true),
        const PdfText('02/04/2025', 40, 122),
        const PdfText('02/04/2025', 104, 122),
        const PdfText('UPI/GROCERY MART', 162, 122),
        const PdfText('1,250.50', 402, 122, alignRight: true),
        const PdfText('8,749.50', 570, 122, alignRight: true),
        const PdfText('REF SECTOR 21 BENGALURU', 162, 134),
        const PdfText('05/04/2025', 40, 152),
        const PdfText('05/04/2025', 104, 152),
        const PdfText('SALARY CREDIT SAMPLE CO', 162, 152),
        const PdfText('50,000.00', 485, 152, alignRight: true),
        const PdfText('58,749.50', 570, 152, alignRight: true),
        const PdfText('Page 1 End Footer Note', 40, 780),
      ];
      final page2 = <PdfText>[
        const PdfText('Date', 40, 60),
        const PdfText('Value Date', 104, 60),
        const PdfText('Description', 162, 60),
        const PdfText('Debit', 400, 60, alignRight: true),
        const PdfText('Credit', 485, 60, alignRight: true),
        const PdfText('Closing Balance', 570, 60, alignRight: true),
        const PdfText('12/04/2025', 40, 82),
        const PdfText('12/04/2025', 104, 82),
        const PdfText('ATM CASH WITHDRAWAL', 162, 82),
        const PdfText('5,000.00', 402, 82, alignRight: true),
        const PdfText('53,749.50', 570, 82, alignRight: true),
        const PdfText('TERMINAL ID 9001', 162, 94),
        const PdfText('Closing Balance: Rs. 53,749.50', 40, 130),
        const PdfText('Generated offline - do not treat as row', 40, 150),
      ];
      final doc = await extractor.extract(
        await buildSyntheticPdf([page1, page2]),
        sourceName: 'bank.pdf',
      );
      final answer = {
        'statementType': 'bank',
        'headerLineId': headerId(doc),
        'columns': [
          {'field': 'date', 'left': 36, 'right': 98},
          {'field': 'valueDate', 'left': 100, 'right': 155},
          {'field': 'narration', 'left': 158, 'right': 325},
          {'field': 'debit', 'left': 330, 'right': 410},
          {'field': 'credit', 'left': 415, 'right': 495},
          {'field': 'balance', 'left': 500, 'right': 575},
        ],
        'dateHasTime': false,
        'twoDigitYear': false,
        'newestFirst': false,
        'unsignedAmountMeans': 'none',
        'summaryLabels': [
          {'label': 'Statement From', 'field': 'periodStart'},
          {'label': 'Statement To', 'field': 'periodEnd'},
          {'label': 'Opening Balance', 'field': 'openingBalance'},
          {'label': 'Closing Balance', 'field': 'closingBalance'},
        ],
      };
      final proposal = validateLayoutProposal(
        answer,
        doc: doc,
        sent: _sent(doc),
      );
      expect(proposal, isA<LayoutAccepted>());
      final statement = (proposal as LayoutAccepted).statement;
      expect(statement.rows, hasLength(3));
      expect(statement.rows[2].sourcePage, 2);
      expect(statement.metadata.closingBalance, const Money(5374950));
      expect(reconcileStatement(statement).isReconciled, isTrue);
    });

    test('card PDF: accepted and reconciles', () async {
      final cardPage = <PdfText>[
        const PdfText('CARD STATEMENT SUMMARY', 40, 30, size: 12),
        const PdfText('Statement From: 01/05/2025', 40, 50),
        const PdfText('Statement Date: 31/05/2025', 260, 50),
        const PdfText('Previous Balance: Rs. 4,000.00', 40, 68),
        const PdfText('Total Amount Due: Rs. 7,250.00', 40, 84),
        const PdfText('Minimum Amount Due: Rs. 365.00', 260, 84),
        const PdfText('Payment Due Date: 20/06/2025', 40, 100),
        const PdfText('Date', 40, 130),
        const PdfText('Description', 110, 130),
        const PdfText('Ref No', 350, 130),
        const PdfText('Amount', 560, 130, alignRight: true),
        const PdfText('18/05/2025', 40, 152),
        const PdfText('ONLINE MARKETPLACE', 110, 152),
        const PdfText('TXN1001', 350, 152),
        const PdfText('2,500.00', 560, 152, alignRight: true),
        const PdfText('TXN1001B', 350, 164),
        const PdfText('22/05/2025', 40, 182),
        const PdfText('AUTOPAY PAYMENT RECEIVED', 110, 182),
        const PdfText('1,000.00 Cr', 560, 182, alignRight: true),
        const PdfText('ADDON MEMBER SPEND SUMMARY', 110, 210),
        const PdfText('10/05/2025', 40, 232),
        const PdfText('PHARMACY STORE', 110, 232),
        const PdfText('1,750.00', 560, 232, alignRight: true),
      ];
      final doc = await extractor.extract(
        await buildSyntheticPdf([cardPage]),
        sourceName: 'card.pdf',
      );
      final answer = {
        'statementType': 'creditCard',
        'headerLineId': headerId(doc),
        'columns': [
          {'field': 'date', 'left': 36, 'right': 98},
          {'field': 'narration', 'left': 105, 'right': 340},
          {'field': 'reference', 'left': 345, 'right': 430},
          {'field': 'amount', 'left': 435, 'right': 565},
        ],
        'dateHasTime': false,
        'twoDigitYear': false,
        'newestFirst': false,
        'unsignedAmountMeans': 'debit',
        'summaryLabels': [
          {'label': 'Statement From', 'field': 'periodStart'},
          {'label': 'Statement Date', 'field': 'periodEnd'},
          {'label': 'Previous Balance', 'field': 'openingBalance'},
          {'label': 'Total Amount Due', 'field': 'closingBalance'},
          {'label': 'Minimum Amount Due', 'field': 'minimumDue'},
          {'label': 'Payment Due Date', 'field': 'dueDate'},
        ],
      };
      final proposal = validateLayoutProposal(
        answer,
        doc: doc,
        sent: _sent(doc),
      );
      expect(proposal, isA<LayoutAccepted>());
      final accepted = proposal as LayoutAccepted;
      expect(accepted.layout.statementType, StatementType.creditCard);
      expect(accepted.layout.unsignedAmountMeans, 'debit');
      expect(accepted.statement.rows, hasLength(3));
      expect(accepted.statement.cardDue?.minimumDue, const Money(36500));
      expect(reconcileStatement(accepted.statement).isReconciled, isTrue);
    });
  });

  group('rejection: schema', () {
    test('unknown key', () {
      _expectRejected(
        _validate({..._answer(), 'note': 'x'}),
        LayoutRejection.schema,
      );
    });

    test('missing key', () {
      _expectRejected(
        _validate({..._answer()}..remove('newestFirst')),
        LayoutRejection.schema,
      );
    });

    test('wrong types', () {
      for (final answer in [
        _with('dateHasTime', 'true'),
        _with('twoDigitYear', 1),
        _with('newestFirst', null),
        _with('headerLineId', 4),
        _with('statementType', 'savings'),
        _with('unsignedAmountMeans', 'both'),
        _with('columns', 'date'),
        _with('summaryLabels', {'label': 'Opening Balance'}),
        _answer(columns: _columnsWith(0, 'field', 'when')),
        _answer(columns: _columnsWith(0, 'field', 'Date')),
        _answer(
          labels: [
            {'label': 'Opening Balance', 'field': 'balance'},
          ],
        ),
      ]) {
        _expectRejected(_validate(answer), LayoutRejection.schema);
      }
    });

    test('left >= right, negative left, right beyond 2000', () {
      for (final columns in [
        _columnsWith(1, 'left', 290),
        _columnsWith(1, 'left', 300),
        _columnsWith(0, 'left', -1),
        _columnsWith(4, 'right', 2000.5),
      ]) {
        _expectRejected(
          _validate(_answer(columns: columns)),
          LayoutRejection.schema,
        );
      }
    });

    test('13 columns, 1 column, 13 labels', () {
      final thirteen = [
        for (var i = 0; i < 13; i++)
          {'field': 'ignore', 'left': i * 100, 'right': i * 100 + 50},
      ];
      _expectRejected(
        _validate(_answer(columns: thirteen)),
        LayoutRejection.schema,
      );
      _expectRejected(
        _validate(_answer(columns: [_columns().first])),
        LayoutRejection.schema,
      );
      final labels = [
        for (var i = 0; i < 13; i++)
          {'label': 'Opening Balance $i', 'field': 'openingBalance'},
      ];
      _expectRejected(
        _validate(_answer(labels: labels)),
        LayoutRejection.schema,
      );
    });

    test('label length outside 2..60 and duplicate normalised labels', () {
      for (final labels in [
        [
          {'label': 'O', 'field': 'openingBalance'},
        ],
        [
          {'label': 'Opening Balance ${'x' * 50}', 'field': 'openingBalance'},
        ],
        [
          {'label': 'Opening Balance', 'field': 'openingBalance'},
          {'label': ' opening   BALANCE ', 'field': 'closingBalance'},
        ],
      ]) {
        _expectRejected(
          _validate(_answer(labels: labels)),
          LayoutRejection.schema,
        );
      }
    });
  });

  group('rejection: other checks', () {
    test('a name line above the table (fewer than 2 kept words) is not a '
        'header', () {
      final doc = _doc(
        beforeHeader: [
          _l([_w('SAHDEV', 40, 60, 60), _w('MEHTA', 65, 100, 60)]),
        ],
      );
      _expectRejected(
        _validate(_answer(headerLineId: 'p1l4'), doc),
        LayoutRejection.headerLine,
      );
      // The title line has one kept word at most.
      _expectRejected(
        _validate(_answer(headerLineId: 'p1l1'), doc),
        LayoutRejection.headerLine,
      );
      final control = _validate(_answer(headerLineId: 'p1l5'), doc);
      expect(control, isA<LayoutAccepted>());
      expect((control as LayoutAccepted).headerLineIndex, 4);
    });

    test('a header-like line below the first dated row is not a header', () {
      final doc = _doc(
        afterRow1: [
          _l([
            _w('Date', 40, 60, 98),
            _w('Description', 110, 170, 98),
            _w('Debit', 300, 330, 98),
            _w('Credit', 380, 410, 98),
            _w('Balance', 460, 500, 98),
          ]),
        ],
      );
      expect(_validate(_answer(), doc), isA<LayoutAccepted>());
      _expectRejected(
        _validate(_answer(headerLineId: 'p1l6'), doc),
        LayoutRejection.headerLine,
      );
      // A dated row itself is never the header.
      _expectRejected(
        _validate(_answer(headerLineId: 'p1l5'), doc),
        LayoutRejection.headerLine,
      );
    });

    test('header id not sent', () {
      for (final id in ['p1l99', 'p2l1', 'P1L4', 'p1l04', 'p1l0', '', 'x']) {
        _expectRejected(
          _validate(_answer(headerLineId: id)),
          LayoutRejection.headerLine,
        );
      }
    });

    test('header id beyond the 60 sent lines', () {
      final filler = [
        for (var i = 0; i < 70; i++) _l([_w('NOTE', 200, 230, 20.0 + i)]),
      ];
      final doc = ExtractedDocument(
        sourceName: 'long.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [...filler, ..._doc().pages.single.lines],
          ),
        ],
      );
      _expectRejected(
        _validate(_answer(headerLineId: 'p1l74'), doc),
        LayoutRejection.headerLine,
      );
    });

    test('label not on the page', () {
      _expectRejected(
        _validate(
          _answer(
            labels: [
              {'label': 'Minimum Due', 'field': 'minimumDue'},
            ],
          ),
        ),
        LayoutRejection.labelNotFound,
      );
    });

    test('label made of a masked run is refused', () {
      for (final label in ['Xxxxxxx Balance', 'xxxxxxx balance', 'Xxxxxxx']) {
        _expectRejected(
          _validate(
            _answer(
              labels: [
                {'label': label, 'field': 'openingBalance'},
              ],
            ),
          ),
          LayoutRejection.labelNotFound,
        );
      }
    });

    test('overlapping columns, no date, no narration, two dates, unsigned '
        'without amount, no amount columns', () {
      final noAmounts = _columnsWith(2, 'field', 'ignore');
      noAmounts[3] = {...noAmounts[3]}..['field'] = 'ignore';
      for (final answer in [
        _answer(columns: _columnsWith(1, 'right', 300)),
        _answer(columns: _columnsWith(0, 'field', 'valueDate')),
        _answer(columns: _columnsWith(1, 'field', 'reference')),
        _answer(columns: _columnsWith(1, 'field', 'date')),
        _answer()..['unsignedAmountMeans'] = 'debit',
        _answer(columns: noAmounts),
      ]) {
        _expectRejected(_validate(answer), LayoutRejection.layout);
      }
    });

    test('a layout that yields no rows', () {
      // The date range covers no date words, so no line starts a row.
      final columns = _columns()
        ..[0] = {'field': 'date', 'left': 510, 'right': 590};
      _expectRejected(
        _validate(_answer(columns: columns)),
        LayoutRejection.noRows,
      );
    });

    test('columns shifted so an amount is stray', () {
      final columns = _columns()
        ..[2] = {'field': 'debit', 'left': 340, 'right': 370};
      _expectRejected(
        _validate(_answer(columns: columns)),
        LayoutRejection.misaligned,
      );
    });

    test('a layout that turns a transaction line into a continuation', () {
      final doc = _doc(
        afterRow1: [
          _l([
            _w('03/04/2025', 110, 160, 98),
            _w('COFFEE', 165, 200, 98),
            _w('50.00', 540, 570, 98),
          ]),
        ],
      );
      final columns = [
        ..._columns(),
        {'field': 'ignore', 'left': 530, 'right': 580},
      ];
      _expectRejected(
        _validate(_answer(columns: columns), doc),
        LayoutRejection.uncoveredLine,
      );
    });

    test('a continuation line with a date split over three words', () {
      final doc = _doc(
        afterRow1: [
          _l([
            _w('02', 110, 120, 98),
            _w('Apr', 123, 140, 98),
            _w('2025', 143, 165, 98),
            _w('UPI', 170, 185, 98),
            _w('SOMETHING', 190, 240, 98),
            _w('1,234.50', 540, 575, 98),
          ]),
        ],
      );
      final columns = [
        ..._columns(),
        {'field': 'ignore', 'left': 530, 'right': 580},
      ];
      _expectRejected(
        _validate(_answer(columns: columns), doc),
        LayoutRejection.uncoveredLine,
      );
    });

    test('a month and year without a day is not a date', () {
      final doc = _doc(
        afterRow1: [
          _l([
            _w('Apr', 123, 140, 98),
            _w('2025', 143, 165, 98),
            _w('UPI', 170, 185, 98),
            _w('SOMETHING', 190, 240, 98),
            _w('1,234.50', 540, 575, 98),
          ]),
        ],
      );
      final columns = [
        ..._columns(),
        {'field': 'ignore', 'left': 530, 'right': 580},
      ];
      expect(_validate(_answer(columns: columns), doc), isA<LayoutAccepted>());
    });
  });

  group('hostile answers never throw', () {
    test('empty map, nulls, nested garbage, long label, numbers as strings, '
        'NaN and infinite coordinates', () {
      final cases = <Map<String, Object?>>[
        {},
        {for (final key in _answer().keys) key: null},
        _with('columns', [
          [1, 2],
          [3],
        ]),
        _with('columns', [
          {
            'field': {
              'a': [1],
            },
            'left': 1,
            'right': 2,
          },
          {1: 'date'},
        ]),
        _with('summaryLabels', [
          {'label': 'x' * 10000, 'field': 'openingBalance'},
        ]),
        _answer(columns: _columnsWith(0, 'left', '36')),
        _answer(columns: _columnsWith(0, 'right', double.nan)),
        _answer(columns: _columnsWith(0, 'left', double.negativeInfinity)),
        _answer(columns: _columnsWith(0, 'right', double.infinity)),
      ];
      for (final answer in cases) {
        _expectRejected(_validate(answer), LayoutRejection.schema);
      }
    });

    test('every key with every garbage value returns a proposal', () {
      final garbage = <Object?>[
        null,
        0,
        -1.5,
        double.nan,
        double.infinity,
        '',
        'p1l1',
        true,
        <Object?>[],
        <String, Object?>{},
        [null],
        [<String, Object?>{}],
        {'a': 1},
        List.filled(20, <String, Object?>{}),
        [
          {'field': 'date', 'left': 0, 'right': 1, 'extra': 2},
        ],
      ];
      for (final key in _answer().keys) {
        for (final value in garbage) {
          expect(
            () => _validate(_with(key, value)),
            returnsNormally,
            reason: key,
          );
        }
      }
    });
  });

  group('AiEvidence', () {
    final hash = 'a' * 64;

    test('round-trips exactly four fields', () {
      final evidence = AiEvidence(
        route: 'layout',
        promptVersion: AiPrompt.statementLayoutV1.version,
        model: 'gemini-test',
        payloadSha256: hash,
      );
      final json = evidence.toJson();
      expect(
        json.keys,
        unorderedEquals(['route', 'promptVersion', 'model', 'payloadSha256']),
      );
      final back = AiEvidence.fromJson(json);
      expect(back.route, 'layout');
      expect(back.promptVersion, 'layout-v1');
      expect(back.model, 'gemini-test');
      expect(back.payloadSha256, hash);
    });

    test('fromJson rejects missing, extra, blank, non-string and bad hash', () {
      final good = {
        'route': 'layout',
        'promptVersion': 'layout-v1',
        'model': 'm',
        'payloadSha256': hash,
      };
      for (final bad in <Map<String, Object?>>[
        {...good}..remove('model'),
        {...good, 'answer': 'x'},
        {...good, 'route': ' '},
        {...good, 'model': 3},
        {...good, 'payloadSha256': 'A' * 64},
        {...good, 'payloadSha256': 'g' * 64},
        {...good, 'payloadSha256': 'a' * 63},
      ]) {
        expect(() => AiEvidence.fromJson(bad), throwsFormatException);
      }
    });
  });
}
