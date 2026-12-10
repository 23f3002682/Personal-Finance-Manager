import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/parsing/table_start.dart';
import 'package:flutter_test/flutter_test.dart';

// TASK-060 Decisions 1 and 4: cover pages before the transaction table.
// All statement content below is invented.

ExtractedWord _w(String text, double left, double top) => ExtractedWord(
  text: text,
  left: left,
  top: top,
  right: left + 4.0 * text.length,
  bottom: top + 9,
);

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

/// Free text starting in the date column.
ExtractedLine _text(double top, String text) =>
    ExtractedLine(_run(text, 40, top));

ExtractedLine _header(double top) => ExtractedLine([
  _w('Date', 40, top),
  _w('Narration', 102, top),
  _w('Debit', 390, top),
  _w('Credit', 450, top),
  _w('Balance', 515, top),
]);

ExtractedLine _tx(
  double top,
  String date,
  String narration, {
  String? debit,
  String? credit,
  required String balance,
}) => ExtractedLine([
  _w(date, 40, top),
  ..._run(narration, 102, top),
  if (debit != null) _w(debit, 390, top),
  if (credit != null) _w(credit, 450, top),
  _w(balance, 515, top),
]);

ExtractedPage _page(int number, List<ExtractedLine> lines) =>
    ExtractedPage(pageNumber: number, width: 595, height: 842, lines: lines);

ExtractedDocument _doc(List<ExtractedPage> pages) =>
    ExtractedDocument(sourceName: 'synthetic.pdf', pages: pages);

PdfLayout _layout() => PdfLayout(
  statementType: StatementType.bank,
  columns: [
    LayoutColumn(field: LayoutField.date, left: 36, right: 95),
    LayoutColumn(field: LayoutField.narration, left: 100, right: 300),
    LayoutColumn(field: LayoutField.debit, left: 375, right: 435),
    LayoutColumn(field: LayoutField.credit, left: 440, right: 500),
    LayoutColumn(field: LayoutField.balance, left: 505, right: 575),
  ],
  summaryLabels: {
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
  },
);

/// Page of [count] transaction rows under a header at line [headerIndex].
ExtractedPage _tablePage(int number, {int headerIndex = 0, int count = 2}) {
  final lines = <ExtractedLine>[
    for (var i = 0; i < headerIndex; i++)
      _text(20.0 + i * 12, 'Terms and conditions apply clause ${i + 1}'),
  ];
  var top = 20.0 + headerIndex * 12;
  lines.add(_header(top));
  for (var i = 0; i < count; i++) {
    top += 15;
    lines.add(
      _tx(
        top,
        '${(i + 1).toString().padLeft(2, '0')}/10/2026',
        'UPI/41234567890$i/SHOP',
        debit: '100.00',
        balance: '9,${900 - i * 100}.00',
      ),
    );
  }
  return _page(number, lines);
}

/// Cover page 1: an Account Summary block whose date line has a stray word
/// and whose "Available Funds" line carries an unlabelled amount.
ExtractedPage _coverPage() => _page(1, [
  _text(30, 'SAMPLE BANK LTD'),
  _text(50, 'Account Summary'),
  ExtractedLine([
    _w('01/10/2026', 40, 70),
    ..._run('Summary as on date', 102, 70),
    _w('*', 582, 70),
  ]),
  ExtractedLine(_run('Opening Balance: 10,000.00', 40, 85)),
  ExtractedLine([
    ..._run('Available Funds', 40, 100),
    _w('9,999.00', 515, 100),
  ]),
]);

ExtractedPage _disclaimerPage({bool empty = false}) => _page(
  2,
  empty
      ? const []
      : [
          _text(30, 'This is a computer generated statement'),
          _text(45, 'Please report any discrepancy within 30 days'),
        ],
);

ExtractedPage _statementPage() => _page(3, [
  _text(30, 'Statement of Account'),
  _header(50),
  _tx(
    65,
    '02/10/2026',
    'UPI/412345678901/GROCERY',
    debit: '1,000.00',
    balance: '9,000.00',
  ),
  _tx(
    80,
    '05/10/2026',
    'NEFT-SBIN0012345-PAYROLL',
    credit: '1,000.00',
    balance: '10,000.00',
  ),
  ExtractedLine(_run('Closing Balance: 10,000.00', 40, 110)),
]);

void main() {
  group('parseWithLayout tableStart', () {
    test('cover page rows are excluded; summary still read', () {
      final doc = _doc([_coverPage(), _disclaimerPage(), _statementPage()]);

      final legacy = parseWithLayout(doc, _layout(), parserId: 'pdf-layout/v1');
      final parsed = parseWithLayout(
        doc,
        _layout(),
        parserId: 'pdf-layout/v1',
        tableStart: const TableStart(pageNumber: 3, lineIndex: 1),
      );

      // Today (no table start) the summary date line becomes a stray row.
      expect(legacy.rows.any((r) => r.sourcePage == 1), isTrue);
      expect(
        legacy.rows.expand((r) => r.issues).map((i) => i.code),
        contains('misaligned_row'),
      );

      expect(parsed.rows, hasLength(2));
      expect(parsed.rows.every((r) => r.sourcePage == 3), isTrue);
      expect(
        parsed.rows.expand((r) => r.issues).map((i) => i.code),
        isNot(contains('misaligned_row')),
      );
      expect(parsed.metadata.openingBalance, const Money(1000000));
      expect(parsed.metadata.closingBalance, const Money(1000000));
      final edge = parsed.issues.where((i) => i.code == 'edge_amount_line');
      expect(edge.map((i) => i.message), [
        'Page 1: 1 line(s) outside the table carry amounts and were not read.',
      ]);
      expect(
        parsed.issues.map((i) => i.code),
        isNot(contains('unattached_line')),
      );
    });

    test('empty pages in the pre-table region still report empty_page', () {
      final doc = _doc([
        _coverPage(),
        _disclaimerPage(empty: true),
        _statementPage(),
      ]);

      final parsed = parseWithLayout(
        doc,
        _layout(),
        parserId: 'pdf-layout/v1',
        tableStart: const TableStart(pageNumber: 3, lineIndex: 1),
      );

      expect(
        parsed.issues.where((i) => i.code == 'empty_page').single.message,
        'Page 2 has no text lines.',
      );
      expect(parsed.rows, hasLength(2));
    });

    test('a dated line above the header never counts as the first row', () {
      final doc = _doc([
        _page(1, [
          ExtractedLine([
            _w('01/10/2026', 40, 20),
            ..._run('Summary as on date', 102, 20),
            _w('*', 582, 20),
          ]),
          _header(50),
          // Too far from the first row to lead it; before the first row it is
          // ignored, not an unattached line inside the table.
          ExtractedLine(_run('All amounts in INR', 102, 65)),
          _tx(
            95,
            '02/10/2026',
            'UPI/412345678901/GROCERY',
            debit: '1,000.00',
            balance: '9,000.00',
          ),
        ]),
      ]);

      final parsed = parseWithLayout(
        doc,
        _layout(),
        parserId: 'pdf-layout/v1',
        tableStart: const TableStart(pageNumber: 1, lineIndex: 1),
      );

      expect(parsed.rows.single.narration, 'UPI/412345678901/GROCERY');
      expect(
        parsed.issues.map((i) => i.code),
        isNot(contains('unattached_line')),
      );
    });

    test('a table start outside the document is a caller bug', () {
      final doc = _doc([_coverPage(), _disclaimerPage(), _statementPage()]);
      ParsedStatement parse(TableStart start) => parseWithLayout(
        doc,
        _layout(),
        parserId: 'pdf-layout/v1',
        tableStart: start,
      );

      expect(
        () => parse(const TableStart(pageNumber: 9, lineIndex: 0)),
        throwsArgumentError,
      );
      expect(
        () => parse(const TableStart(pageNumber: 3, lineIndex: -1)),
        throwsArgumentError,
      );
      expect(
        () => parse(const TableStart(pageNumber: 3, lineIndex: 5)),
        throwsArgumentError,
      );
      // The last valid line is fine.
      expect(
        parse(const TableStart(pageNumber: 3, lineIndex: 4)).rows,
        isEmpty,
      );
    });

    test('NA-4: the chosen heading line is never read as a summary line', () {
      // A sparse heading (fewer than 2 synonym hits) whose last cell is the
      // summary label "Closing Balance" but carries no amount.
      final heading = ExtractedLine([
        _w('Dt', 40, 50),
        _w('Details', 102, 50),
        _w('Chq', 310, 50),
        _w('Out', 390, 50),
        _w('In', 450, 50),
        ..._run('Closing Balance', 508, 50),
      ]);
      final doc = _doc([
        _page(1, [
          _text(20, 'Statement of Account'),
          ExtractedLine(_run('Closing Balance: 9,000.00', 40, 35)),
          heading,
          _tx(
            65,
            '02/10/2026',
            'UPI/412345678901/GROCERY',
            debit: '1,000.00',
            balance: '9,000.00',
          ),
        ]),
      ]);

      final parsed = parseWithLayout(
        doc,
        _layout(),
        parserId: 'pdf-layout/v1',
        tableStart: const TableStart(pageNumber: 1, lineIndex: 2),
      );

      expect(
        parsed.issues.map((i) => i.code),
        isNot(contains('invalid_metadata')),
      );
      expect(parsed.metadata.closingBalance, const Money(900000));
      expect(parsed.rows.single.narration, 'UPI/412345678901/GROCERY');
      expect(
        parsed.issues.map((i) => i.code),
        isNot(contains('edge_amount_line')),
      );
    });

    test('TableStart equality covers both fields', () {
      const a = TableStart(pageNumber: 3, lineIndex: 1);
      expect(a, const TableStart(pageNumber: 3, lineIndex: 1));
      expect(
        a.hashCode,
        const TableStart(pageNumber: 3, lineIndex: 1).hashCode,
      );
      expect(a, isNot(const TableStart(pageNumber: 3, lineIndex: 2)));
      expect(a, isNot(const TableStart(pageNumber: 2, lineIndex: 1)));
    });
  });

  group('suggestTableStartPage', () {
    test('single page', () {
      expect(suggestTableStartPage(_doc([_tablePage(1)])), 1);
    });

    test('5 pages: earliest header-plus-rows page, not the busiest', () {
      final doc = _doc([
        _coverPage(),
        _disclaimerPage(),
        _tablePage(3, headerIndex: 22, count: 2),
        _tablePage(4, count: 8),
        _page(5, [_text(30, 'End of statement')]),
      ]);

      expect(suggestTableStartPage(doc), 3);
    });

    test('a header-like line with no transaction line after it is skipped', () {
      final doc = _doc([
        _page(1, [
          _text(30, 'Balance as on 01/10/2026 is 10,000.00'),
          _text(60, 'Date Description Debit Credit Balance'),
        ]),
        _tablePage(2),
      ]);

      expect(suggestTableStartPage(doc), 2);
    });

    test('no header-like line: earliest page with a transaction line', () {
      final doc = _doc([
        _page(1, [_text(30, 'SAMPLE BANK LTD')]),
        _page(2, [_text(30, '02/10/2026 UPI/412345678901/SHOP 100.00')]),
        _page(3, [_text(30, '03/10/2026 UPI/412345678902/SHOP 200.00')]),
      ]);

      expect(suggestTableStartPage(doc), 2);
    });

    test('no transaction lines and page 1 empty: earliest non-empty page', () {
      final doc = _doc([
        _page(1, const []),
        _page(2, [_text(30, 'SAMPLE BANK LTD')]),
      ]);

      expect(suggestTableStartPage(doc), 2);
    });

    test('all pages empty: the first page number', () {
      final doc = _doc([_page(1, const []), _page(2, const [])]);

      expect(suggestTableStartPage(doc), 1);
    });

    test('no pages is an ArgumentError', () {
      expect(() => suggestTableStartPage(_doc(const [])), throwsArgumentError);
    });

    test('page numbers starting at 4 are returned as they are', () {
      final doc = _doc([
        _page(4, [_text(30, 'SAMPLE BANK LTD')]),
        _tablePage(5),
        _tablePage(6),
      ]);

      expect(suggestTableStartPage(doc), 5);
    });
  });

  group('looksLikeTransactionLine', () {
    test('needs a date and a decimal or grouped amount', () {
      expect(
        looksLikeTransactionLine(_text(30, '02 Apr 2025 GROCERY 1,250.50')),
        isTrue,
      );
      expect(
        looksLikeTransactionLine(_text(30, '02/04/25 SHOP 99.00')),
        isTrue,
      );
      expect(
        looksLikeTransactionLine(_text(30, '02/04/2025 SHOP 100')),
        isFalse,
      );
      expect(looksLikeTransactionLine(_text(30, 'GROCERY 1,250.50')), isFalse);
    });

    test('order: monthFirst accepts a month-first date; the default does '
        'not', () {
      final line = _text(30, '12/25/2026 BOOKSTORE 1,000.00');
      expect(
        looksLikeTransactionLine(line, order: DateOrder.monthFirst),
        isTrue,
      );
      expect(looksLikeTransactionLine(line), isFalse);
      expect(
        looksLikeTransactionLine(
          _text(30, '25/12/2026 BOOKSTORE 1,000.00'),
          order: DateOrder.monthFirst,
        ),
        isFalse,
      );
    });
  });
}
