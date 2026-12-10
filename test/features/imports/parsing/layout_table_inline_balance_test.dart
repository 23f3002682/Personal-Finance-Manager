import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:flutter_test/flutter_test.dart';

// TASK-060 Decision 3: `Opening Balance on DD-MM-YY: <amount>`.
// All statement content below is invented.

ExtractedWord _w(String text, double left, double top) => ExtractedWord(
  text: text,
  left: left,
  top: top,
  right: left + 4.0 * text.length,
  bottom: top + 9,
);

/// Words of [text] laid out left to right from the date column.
ExtractedLine _text(double top, String text) {
  final words = <ExtractedWord>[];
  var x = 40.0;
  for (final part in text.split(' ')) {
    final word = _w(part, x, top);
    words.add(word);
    x = word.right + 3;
  }
  return ExtractedLine(words);
}

PdfLayout _layout({
  StatementType type = StatementType.bank,
  int? twoDigitYearCentury = 2000,
  Map<String, String> labels = const {
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
  },
}) => PdfLayout(
  statementType: type,
  columns: [
    LayoutColumn(field: LayoutField.date, left: 36, right: 95),
    LayoutColumn(field: LayoutField.narration, left: 100, right: 300),
    LayoutColumn(field: LayoutField.debit, left: 375, right: 435),
    LayoutColumn(field: LayoutField.credit, left: 440, right: 500),
    LayoutColumn(field: LayoutField.balance, left: 505, right: 575),
  ],
  twoDigitYearCentury: twoDigitYearCentury,
  summaryLabels: labels,
);

/// [above] lines, the header, one debit row dated 15/10/2026 taking
/// 12,345.00 down to 10,000.00, then [below] lines.
ExtractedDocument _doc(List<String> above, {List<String> below = const []}) {
  var top = 20.0;
  ExtractedLine next(String text) {
    final line = _text(top, text);
    top += 15;
    return line;
  }

  final lines = [for (final text in above) next(text)];
  lines.add(
    ExtractedLine([
      _w('Date', 40, top),
      _w('Narration', 102, top),
      _w('Debit', 390, top),
      _w('Credit', 450, top),
      _w('Balance', 515, top),
    ]),
  );
  top += 15;
  lines.add(
    ExtractedLine([
      _w('15/10/2026', 40, top),
      _w('UPI/412345678901/RENT', 102, top),
      _w('2,345.00', 390, top),
      _w('10,000.00', 515, top),
    ]),
  );
  top += 15;
  lines.addAll([for (final text in below) next(text)]);
  return ExtractedDocument(
    sourceName: 'synthetic.pdf',
    pages: [
      ExtractedPage(pageNumber: 1, width: 595, height: 842, lines: lines),
    ],
  );
}

ParsedStatement _parse(
  ExtractedDocument doc, {
  PdfLayout? layout,
  StatementMetadata explicit = const StatementMetadata(),
}) => parseWithLayout(
  doc,
  layout ?? _layout(),
  parserId: 'pdf-layout/v1',
  explicit: explicit,
);

List<String> _codes(ParsedStatement s) => [for (final i in s.issues) i.code];

const _opening = 'Opening Balance on 01-10-26: 12,345.00';
const _closing = 'Closing Balance on 31-10-26: 10,000.00';

void main() {
  group('inline dated opening/closing balances', () {
    test('amounts read and period derived, with derived_* issues', () {
      final parsed = _parse(_doc([_opening], below: [_closing]));

      expect(parsed.metadata.openingBalance, const Money(1234500));
      expect(parsed.metadata.closingBalance, const Money(1000000));
      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 1));
      expect(parsed.metadata.periodEnd, LocalDate(2026, 10, 31));
      final derived = parsed.issues.where((i) => i.code.startsWith('derived_'));
      expect(derived.map((i) => i.code), [
        'derived_periodStart',
        'derived_periodEnd',
      ]);
      expect(derived.every((i) => !i.blocking), isTrue);
      expect(_codes(parsed), isNot(contains('invalid_metadata')));
      expect(
        reconcileStatement(parsed).status,
        ReconciliationStatus.reconciled,
      );
    });

    test('printed period wins over inline dates without conflict', () {
      final parsed = _parse(
        _doc(
          ['Statement From: 02/10/2026', 'Statement To: 30/10/2026', _opening],
          below: [_closing],
        ),
        layout: _layout(
          labels: const {
            'Statement From': 'periodStart',
            'Statement To': 'periodEnd',
            'Opening Balance': 'openingBalance',
            'Closing Balance': 'closingBalance',
          },
        ),
      );

      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 2));
      expect(parsed.metadata.periodEnd, LocalDate(2026, 10, 30));
      expect(_codes(parsed), isNot(contains('derived_periodStart')));
      expect(_codes(parsed), isNot(contains('derived_periodEnd')));
      expect(_codes(parsed), isNot(contains('contradictory_metadata')));
    });

    test('explicit period wins over inline dates', () {
      final parsed = _parse(
        _doc([_opening], below: [_closing]),
        explicit: StatementMetadata(
          periodStart: LocalDate(2026, 10, 3),
          periodEnd: LocalDate(2026, 10, 29),
        ),
      );

      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 3));
      expect(parsed.metadata.periodEnd, LocalDate(2026, 10, 29));
      expect(_codes(parsed), isNot(contains('derived_periodStart')));
      expect(_codes(parsed), isNot(contains('derived_periodEnd')));
      expect(_codes(parsed), isNot(contains('contradictory_metadata')));
    });

    test('an attempted but invalid printed period label blocks derivation', () {
      final parsed = _parse(
        _doc(['Statement From: N/A', _opening], below: [_closing]),
        layout: _layout(
          labels: const {
            'Statement From': 'periodStart',
            'Opening Balance': 'openingBalance',
            'Closing Balance': 'closingBalance',
          },
        ),
      );

      expect(parsed.metadata.periodStart, isNull);
      expect(parsed.metadata.periodEnd, LocalDate(2026, 10, 31));
      expect(_codes(parsed), contains('invalid_metadata'));
      expect(_codes(parsed), isNot(contains('derived_periodStart')));
      expect(_codes(parsed), contains('derived_periodEnd'));
    });

    test('two openings with different inline dates derive no start', () {
      final parsed = _parse(
        _doc(
          [_opening, 'Opening Balance on 02-10-26: 12,345.00'],
          below: [_closing],
        ),
      );

      expect(parsed.metadata.openingBalance, const Money(1234500));
      expect(parsed.metadata.periodStart, isNull);
      expect(_codes(parsed), isNot(contains('derived_periodStart')));
      expect(
        reconcileStatement(parsed).issues.map((i) => i.code),
        contains('missing_period'),
      );
    });

    test('two-digit year without a century stays a loud failure', () {
      final parsed = _parse(
        _doc([_opening], below: [_closing]),
        layout: _layout(twoDigitYearCentury: null),
      );

      expect(parsed.metadata.openingBalance, isNull);
      expect(parsed.metadata.closingBalance, isNull);
      expect(parsed.metadata.periodStart, isNull);
      expect(parsed.metadata.periodEnd, isNull);
      expect(
        _codes(parsed).where((c) => c == 'invalid_metadata'),
        hasLength(2),
      );
      expect(_codes(parsed), isNot(contains('derived_periodStart')));
    });

    test('a three-word date is skipped whole (not read as 1.00)', () {
      final parsed = _parse(_doc(['Opening Balance on 01 Oct 2026: 5,000.00']));

      expect(parsed.metadata.openingBalance, const Money(500000));
      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 1));
    });

    test('a colon as its own token after the date', () {
      final parsed = _parse(_doc(['Opening Balance on 01-10-26 : 500.00']));

      expect(parsed.metadata.openingBalance, const Money(50000));
      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 1));
    });

    test('no inline date: unchanged, nothing derived', () {
      final parsed = _parse(_doc(['Opening Balance: 1,000.00']));

      expect(parsed.metadata.openingBalance, const Money(100000));
      expect(parsed.metadata.periodStart, isNull);
      expect(_codes(parsed), isNot(contains('derived_periodStart')));
      expect(_codes(parsed), isNot(contains('invalid_metadata')));
    });

    test('leap day parses; 29 Feb of a common year is not a date', () {
      final leap = _parse(_doc(['Opening Balance on 29-02-24: 700.00']));
      final common = _parse(_doc(['Opening Balance on 29-02-25: 700.00']));

      expect(leap.metadata.openingBalance, const Money(70000));
      expect(leap.metadata.periodStart, LocalDate(2024, 2, 29));
      expect(common.metadata.openingBalance, isNull);
      expect(common.metadata.periodStart, isNull);
      expect(_codes(common), contains('invalid_metadata'));
    });

    test('financial-year boundary: March to April period', () {
      final parsed = _parse(
        _doc(
          ['Opening Balance on 25-03-26: 12,345.00'],
          below: ['Closing Balance on 24-04-26: 10,000.00'],
        ),
      );

      expect(parsed.metadata.periodStart, LocalDate(2026, 3, 25));
      expect(parsed.metadata.periodEnd, LocalDate(2026, 4, 24));
    });

    test('only one date is skipped: a second date ends the scan', () {
      final parsed = _parse(
        _doc(['Opening Balance on 01-10-26 to 31-10-26: 9.00']),
      );

      expect(parsed.metadata.openingBalance, isNull);
      expect(parsed.metadata.periodStart, isNull);
      expect(_codes(parsed), contains('invalid_metadata'));
    });

    test('credit card: dated previous balance with Dr is outstanding', () {
      final parsed = _parse(
        _doc(['Previous Balance on 01-10-26: 1,000.00 Dr']),
        layout: _layout(
          type: StatementType.creditCard,
          labels: const {'Previous Balance': 'openingBalance'},
        ),
      );

      expect(parsed.metadata.openingBalance, const Money(100000));
      expect(parsed.metadata.periodStart, LocalDate(2026, 10, 1));
      expect(_codes(parsed), contains('derived_periodStart'));
    });

    test('a dated total due reads the amount but derives no due date', () {
      final parsed = _parse(
        _doc(['Total Due on 15-11-26: 2,000.00']),
        layout: _layout(
          type: StatementType.creditCard,
          labels: const {'Total Due': 'totalDue'},
        ),
      );

      expect(parsed.cardDue?.totalDue, const Money(200000));
      expect(parsed.cardDue?.dueDate, isNull);
      expect(parsed.metadata.periodStart, isNull);
      expect(parsed.metadata.periodEnd, isNull);
      expect(_codes(parsed), isNot(contains('invalid_metadata')));
    });

    // NA-5: an undated opening line never cancels a dated one (either order).
    const undatedOpening = 'Opening Balance: 12,345.00';
    for (final order in [
      [undatedOpening, _opening],
      [_opening, undatedOpening],
    ]) {
      test(
        'NA-5: undated + dated opening derive the start (${order.first})',
        () {
          final parsed = _parse(_doc(order, below: [_closing]));

          expect(parsed.metadata.openingBalance, const Money(1234500));
          expect(parsed.metadata.periodStart, LocalDate(2026, 10, 1));
          expect(_codes(parsed), contains('derived_periodStart'));
          expect(_codes(parsed), isNot(contains('contradictory_metadata')));
          expect(_codes(parsed), isNot(contains('invalid_metadata')));
          expect(
            reconcileStatement(parsed).status,
            ReconciliationStatus.reconciled,
          );
        },
      );
    }
  });
}
