import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/imports/parsing/table_start.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

// TASK-060 Decision 2 (review B-7): narration lines that sit just above their
// row's date/amount line. All statement content below is invented.

const _h = 9.0;

ExtractedWord _w(String text, double left, double top) => ExtractedWord(
  text: text,
  left: left,
  top: top,
  right: left + 4.0 * text.length,
  bottom: top + _h,
);

/// Words of [text] laid out left to right from [left].
List<ExtractedWord> _run(String text, double left, double top) {
  final words = <ExtractedWord>[];
  var x = left;
  for (final part in text.split(' ')) {
    final word = _w(part, x, top);
    words.add(word);
    x = word.right + 3;
  }
  return words;
}

PdfLayout _layout() => PdfLayout(
  statementType: StatementType.bank,
  columns: [
    LayoutColumn(field: LayoutField.date, left: 36, right: 95),
    LayoutColumn(field: LayoutField.narration, left: 100, right: 300),
    LayoutColumn(field: LayoutField.reference, left: 305, right: 370),
    LayoutColumn(field: LayoutField.debit, left: 375, right: 435),
    LayoutColumn(field: LayoutField.credit, left: 440, right: 500),
    LayoutColumn(field: LayoutField.balance, left: 505, right: 575),
  ],
  summaryLabels: {
    'Statement From': 'periodStart',
    'Statement To': 'periodEnd',
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
  },
);

ExtractedLine _header(double top) => ExtractedLine([
  _w('Date', 40, top),
  _w('Narration', 102, top),
  _w('Reference', 307, top),
  _w('Debit', 390, top),
  _w('Credit', 450, top),
  _w('Balance', 515, top),
]);

ExtractedLine _tx(
  double top,
  String date, {
  String? narration,
  String? debit,
  String? credit,
  required String balance,
}) => ExtractedLine([
  _w(date, 40, top),
  if (narration != null) ..._run(narration, 102, top),
  if (debit != null) _w(debit, 390, top),
  if (credit != null) _w(credit, 450, top),
  _w(balance, 515, top),
]);

/// A line with words in the narration column only.
ExtractedLine _narr(double top, String text) =>
    ExtractedLine(_run(text, 102, top));

/// The real `Ref.No.  -` line, in the reference column only.
ExtractedLine _ref(double top) =>
    ExtractedLine([_w('Ref.No.', 307, top), _w('-', 340, top)]);

/// Free text starting in the date column.
ExtractedLine _text(double top, String text) =>
    ExtractedLine(_run(text, 40, top));

ExtractedPage _page(int number, List<ExtractedLine> lines) =>
    ExtractedPage(pageNumber: number, width: 595, height: 842, lines: lines);

ExtractedDocument _doc(List<ExtractedPage> pages) =>
    ExtractedDocument(sourceName: 'synthetic.pdf', pages: pages);

ParsedStatement _parse(ExtractedDocument doc, {TableStart? tableStart}) =>
    parseWithLayout(
      doc,
      _layout(),
      parserId: 'pdf-layout/v1',
      tableStart: tableStart,
    );

List<String> _codes(ParsedStatement statement) => [
  for (final issue in statement.issues) issue.code,
  for (final row in statement.rows)
    for (final issue in row.issues) issue.code,
];

/// The real 2026-11-24 shape: narration 3 pt above the date line, `Ref.No.`
/// line 3 pt below it.
List<ExtractedLine> _realShapeRows() => [
  _narr(97, 'UPI/412345678901/GROCERY MART'),
  _tx(100, '01/10/2026', debit: '1,250.00', balance: '8,750.00'),
  _ref(103),
  _narr(127, 'NEFT-SBIN0012345-SAMPLE CO PAYROLL'),
  _tx(130, '05/10/2026', credit: '50,000.00', balance: '58,750.00'),
  _ref(133),
  _narr(157, 'UPI/498765432109/CITY POWER'),
  _tx(160, '09/10/2026', debit: '750.50', balance: '57,999.50'),
  _ref(163),
];

void main() {
  group('B-7 leading narration lines', () {
    test('real shape: each row gets its own narration and Ref.No. line', () {
      final doc = _doc([
        _page(1, [
          _text(30, 'SAMPLE BANK LTD'),
          _text(45, 'Opening Balance: 10,000.00'),
          _header(70),
          ..._realShapeRows().take(6),
          _text(190, 'Closing Balance: 58,750.00'),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(parsed.rows, hasLength(2));
      expect(parsed.rows[0].narration, 'UPI/412345678901/GROCERY MART');
      expect(parsed.rows[0].reference, 'Ref.No. -');
      expect(parsed.rows[0].amount, const Money(125000));
      expect(parsed.rows[0].direction, EntryDirection.debit);
      expect(parsed.rows[1].narration, 'NEFT-SBIN0012345-SAMPLE CO PAYROLL');
      expect(parsed.rows[1].reference, 'Ref.No. -');
      expect(parsed.rows[1].direction, EntryDirection.credit);
      expect(_codes(parsed), isNot(contains('invalid_narration')));
      expect(_codes(parsed), isNot(contains('unattached_line')));
      expect(parsed.rows.every((r) => r.isValid), isTrue);
    });

    test('two tight leading lines go to the next row, top to bottom', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'ATM/CASH WDL/SECTOR 17',
            debit: '2,000.00',
            balance: '8,000.00',
          ),
          _narr(110, 'TERMINAL S1AW0042'),
          _narr(125, 'NEFT-HDFCN52026100112345'),
          _narr(135, 'SAMPLE TRADERS PVT LTD'),
          _tx(145, '03/10/2026', credit: '5,000.00', balance: '13,000.00'),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(parsed.rows, hasLength(2));
      expect(
        parsed.rows[0].narration,
        'ATM/CASH WDL/SECTOR 17 TERMINAL S1AW0042',
      );
      expect(
        parsed.rows[1].narration,
        'NEFT-HDFCN52026100112345 SAMPLE TRADERS PVT LTD',
      );
      expect(_codes(parsed), isNot(contains('unattached_line')));
    });

    test('uniformly spaced classic layout is unchanged (ties stay above)', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
          _narr(112, 'SECTOR 21 BENGALURU'),
          _narr(124, 'REF 6021'),
          _tx(
            136,
            '05/10/2026',
            narration: 'NEFT-SBIN0012345-SAMPLE CO',
            credit: '50,000.00',
            balance: '58,750.00',
          ),
          _narr(148, 'PAYROLL OCT'),
          _tx(
            160,
            '09/10/2026',
            narration: 'UPI/498765432109/CITY POWER',
            debit: '750.50',
            balance: '57,999.50',
          ),
        ]),
      ]);

      final parsed = _parse(doc);
      final withStart = _parse(
        doc,
        tableStart: const TableStart(pageNumber: 1, lineIndex: 0),
      );

      expect(parsed.rows.map((r) => r.narration).toList(), [
        'UPI/412345678901/GROCERY MART SECTOR 21 BENGALURU REF 6021',
        'NEFT-SBIN0012345-SAMPLE CO PAYROLL OCT',
        'UPI/498765432109/CITY POWER',
      ]);
      expect(
        parsed.rows[0].raw['text'],
        '01/10/2026 UPI/412345678901/GROCERY MART 1,250.00 8,750.00'
        '\nSECTOR 21 BENGALURU\nREF 6021',
      );
      expect(
        withStart.rows.map((r) => r.toJson()).toList(),
        parsed.rows.map((r) => r.toJson()).toList(),
      );
      expect(_codes(parsed), isEmpty);
    });

    test('equal largest gaps above the run: the later one splits', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'UPI/CR/412345678901/SALARY',
            credit: '40,000.00',
            balance: '50,000.00',
          ),
          _narr(119, 'SAMPLE CO PAYROLL'),
          _narr(138, 'POS 4123XXXXXXXX9876 FUEL'),
          _tx(148, '04/10/2026', debit: '3,000.00', balance: '47,000.00'),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(
        parsed.rows[0].narration,
        'UPI/CR/412345678901/SALARY SAMPLE CO PAYROLL',
      );
      expect(parsed.rows[1].narration, 'POS 4123XXXXXXXX9876 FUEL');
    });

    test('near-equal gaps: less than 0.25 x height margin, nothing leads', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
          // Gap above: 5 pt; gap below to the next date line: 3 pt.
          _narr(114, 'SECTOR 21 BENGALURU'),
          _tx(
            126,
            '05/10/2026',
            narration: 'NEFT-SBIN0012345-SAMPLE CO',
            credit: '50,000.00',
            balance: '58,750.00',
          ),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(
        parsed.rows[0].narration,
        'UPI/412345678901/GROCERY MART SECTOR 21 BENGALURU',
      );
      expect(parsed.rows[1].narration, 'NEFT-SBIN0012345-SAMPLE CO');
    });

    test('first row right after the header takes its leading line', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _narr(95, 'IMPS/P2A/612345678901/RENT'),
          _tx(98, '01/10/2026', debit: '15,000.00', balance: '5,000.00'),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(parsed.rows.single.narration, 'IMPS/P2A/612345678901/RENT');
      expect(_codes(parsed), isNot(contains('invalid_narration')));
    });

    test('a run too far above the date line is not leading (mid-table)', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
          // 31 pt below row 1, 14 pt (> 1.5 x 9) above row 2.
          _narr(140, 'STRAY FOOTNOTE TEXT'),
          _tx(
            163,
            '05/10/2026',
            narration: 'NEFT-SBIN0012345-SAMPLE CO',
            credit: '50,000.00',
            balance: '58,750.00',
          ),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(parsed.rows[0].narration, 'UPI/412345678901/GROCERY MART');
      expect(parsed.rows[1].narration, 'NEFT-SBIN0012345-SAMPLE CO');
      final unattached = parsed.issues.where(
        (i) => i.code == 'unattached_line',
      );
      expect(unattached.single.message, contains('Page 1: 1 line(s)'));
    });

    test('a run too far above the first row is ignored as today', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _narr(90, 'ALL AMOUNTS IN INR'),
          // 14 pt (> 1.5 x 9) gap to the first date line.
          _tx(
            113,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(parsed.rows.single.narration, 'UPI/412345678901/GROCERY MART');
      expect(_codes(parsed), isNot(contains('unattached_line')));
      expect(_codes(parsed), isNot(contains('edge_amount_line')));
    });

    test('a summary label line above the first row is never leading', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _narr(95, 'Opening Balance 12,345.00'),
          _tx(
            98,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '11,095.00',
          ),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(parsed.metadata.openingBalance, const Money(1234500));
      expect(parsed.rows.single.narration, 'UPI/412345678901/GROCERY MART');
    });

    test('a line with stray words above a date line keeps today behaviour', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
          ExtractedLine([..._run('CARRIED OVER', 102, 112), _w('*', 582, 112)]),
          _tx(
            122,
            '05/10/2026',
            narration: 'NEFT-SBIN0012345-SAMPLE CO',
            credit: '50,000.00',
            balance: '58,750.00',
          ),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(_codes(parsed), contains('misaligned_row'));
      expect(parsed.rows, hasLength(3));
      expect(
        parsed.rows.firstWhere((r) => r.sourceLine == 4).narration,
        'NEFT-SBIN0012345-SAMPLE CO',
      );
    });

    test('evidence: text is leading, date line, continuation', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _narr(95, 'UPI/412345678901/PAYMENT'),
          _tx(98, '01/10/2026', debit: '1,250.00', balance: '8,750.00'),
          _narr(109, 'SAMPLE STORE'),
        ]),
      ]);

      final row = _parse(doc).rows.single;

      expect(
        row.raw['text'],
        'UPI/412345678901/PAYMENT\n01/10/2026 1,250.00 8,750.00\nSAMPLE STORE',
      );
      expect(row.narration, 'UPI/412345678901/PAYMENT SAMPLE STORE');
      expect(row.sourcePage, 1);
      expect(row.sourceLine, 3);
    });

    test('page 2: first row takes its leading line, page 1 keeps trailing', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _tx(
            100,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
          _narr(110, 'SECTOR 21 BENGALURU'),
        ]),
        _page(2, [
          _header(40),
          _narr(65, 'NEFT-SBIN0012345-SAMPLE CO'),
          _tx(68, '05/10/2026', credit: '50,000.00', balance: '58,750.00'),
        ]),
      ]);

      final parsed = _parse(doc);

      expect(
        parsed.rows[0].narration,
        'UPI/412345678901/GROCERY MART SECTOR 21 BENGALURU',
      );
      expect(parsed.rows[1].narration, 'NEFT-SBIN0012345-SAMPLE CO');
      expect(parsed.rows[1].sourcePage, 2);
      expect(parsed.rows[1].sourceLine, 3);
    });

    test('a leading run never reaches into the pre-table region', () {
      final doc = _doc([
        _page(1, [
          _header(70),
          _narr(95, 'ACCOUNT STATEMENT DETAILS'),
          _tx(
            98,
            '01/10/2026',
            narration: 'UPI/412345678901/GROCERY MART',
            debit: '1,250.00',
            balance: '8,750.00',
          ),
        ]),
      ]);

      final withoutStart = _parse(doc);
      final withStart = _parse(
        doc,
        tableStart: const TableStart(pageNumber: 1, lineIndex: 1),
      );

      expect(
        withoutStart.rows.single.narration,
        'ACCOUNT STATEMENT DETAILS UPI/412345678901/GROCERY MART',
      );
      expect(withStart.rows.single.narration, 'UPI/412345678901/GROCERY MART');
    });

    test('a full 3-row statement in the real shape reconciles', () {
      final doc = _doc([
        _page(1, [
          _text(30, 'SAMPLE BANK LTD'),
          _text(45, 'Statement From: 01/10/2026'),
          _text(57, 'Statement To: 31/10/2026'),
          _text(69, 'Opening Balance: 10,000.00'),
          _header(80),
          ..._realShapeRows(),
          _text(190, 'Closing Balance: 57,999.50'),
        ]),
      ]);

      final parsed = _parse(doc);
      final result = reconcileStatement(parsed);

      expect(parsed.rows, hasLength(3));
      expect(parsed.rows[2].narration, 'UPI/498765432109/CITY POWER');
      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 1));
      expect(parsed.metadata.periodEnd, LocalDate(2026, 10, 31));
      expect(result.status, ReconciliationStatus.reconciled);
    });
  });
}
