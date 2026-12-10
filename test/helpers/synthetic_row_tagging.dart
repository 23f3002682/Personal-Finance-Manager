// Synthetic statements and correct pointer answers for AI tier 2 (TASK-037,
// shared with TASK-078). All statement content below is invented.

import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';

/// A pointer as the model would answer it.
typedef FixturePointer = ({String line, int word, int count});

/// JSON form of [p], as Gemini would send it.
Map<String, Object?> pointerJson(FixturePointer p) => <String, Object?>{
  'line': p.line,
  'word': p.word,
  'count': p.count,
};

/// One correct row of a fixture answer.
final class FixtureRow {
  const FixtureRow({
    required this.lines,
    required this.date,
    required this.amount,
    this.balance,
  });

  final List<String> lines;
  final FixturePointer date;
  final FixturePointer amount;
  final FixturePointer? balance;

  Map<String, Object?> toJson() => <String, Object?>{
    'lines': <Object?>[...lines],
    'date': pointerJson(date),
    'amount': pointerJson(amount),
    if (balance != null) 'balance': pointerJson(balance!),
  };
}

/// A synthetic document plus the correct pointer answer for it.
final class RowTaggingFixture {
  const RowTaggingFixture({
    required this.doc,
    required this.statementType,
    required this.rows,
    this.otherLines = const [],
    this.openingBalance,
    this.closingBalance,
    this.periodStart,
    this.periodEnd,
  });

  final ExtractedDocument doc;
  final StatementType statementType;

  /// In printed order.
  final List<FixtureRow> rows;
  final List<String> otherLines;
  final FixturePointer? openingBalance;
  final FixturePointer? closingBalance;
  final FixturePointer? periodStart;
  final FixturePointer? periodEnd;

  /// A fresh, mutable copy of the correct answer.
  Map<String, Object?> correctAnswer() => <String, Object?>{
    'rows': <Object?>[for (final row in rows) row.toJson()],
    'otherLines': <Object?>[...otherLines],
    if (openingBalance != null) 'openingBalance': pointerJson(openingBalance!),
    if (closingBalance != null) 'closingBalance': pointerJson(closingBalance!),
    if (periodStart != null) 'periodStart': pointerJson(periodStart!),
    if (periodEnd != null) 'periodEnd': pointerJson(periodEnd!),
  };
}

/// The real words [p] points at in [doc], joined by one space.
String pointedText(ExtractedDocument doc, FixturePointer p) {
  final match = RegExp(r'^p(\d+)l(\d+)$').firstMatch(p.line)!;
  final page = doc.pages.firstWhere(
    (pg) => pg.pageNumber == int.parse(match[1]!),
  );
  final line = page.lines[int.parse(match[2]!) - 1];
  return line.words
      .sublist(p.word, p.word + p.count)
      .map((w) => w.text)
      .join(' ');
}

/// A copy of [doc] where word [word] of line [lineIndex] (0-based) on page
/// [pageNumber] reads [text]; geometry unchanged.
ExtractedDocument withWordText(
  ExtractedDocument doc, {
  required int pageNumber,
  required int lineIndex,
  required int word,
  required String text,
}) => ExtractedDocument(
  sourceName: doc.sourceName,
  pages: [
    for (final page in doc.pages)
      if (page.pageNumber != pageNumber)
        page
      else
        ExtractedPage(
          pageNumber: page.pageNumber,
          width: page.width,
          height: page.height,
          lines: [
            for (var i = 0; i < page.lines.length; i++)
              if (i != lineIndex)
                page.lines[i]
              else
                ExtractedLine([
                  for (var k = 0; k < page.lines[i].words.length; k++)
                    k == word
                        ? ExtractedWord(
                            text: text,
                            left: page.lines[i].words[k].left,
                            top: page.lines[i].words[k].top,
                            right: page.lines[i].words[k].right,
                            bottom: page.lines[i].words[k].bottom,
                          )
                        : page.lines[i].words[k],
                ]),
          ],
        ),
  ],
);

/// One line as placed text cells: `(left x, text)`; a cell's text is split on
/// spaces into words.
typedef Cells = List<(double, String)>;

/// Builds pages line by line and reports line ids and cell word ranges.
final class StatementDocBuilder {
  StatementDocBuilder({
    this.pageWidth = 595,
    this.pageHeight = 842,
    this.lineGap = 14,
  });

  final double pageWidth;
  final double pageHeight;
  final double lineGap;
  final List<List<ExtractedLine>> _pages = [[]];

  /// Starts a new page.
  void nextPage() => _pages.add([]);

  /// Adds one line; returns its id and each cell's `(first word, count)`.
  (String, List<(int, int)>) line(Cells cells) {
    final lines = _pages.last;
    final top = 20 + lines.length * lineGap;
    final words = <ExtractedWord>[];
    final ranges = <(int, int)>[];
    for (final (x, text) in cells) {
      final parts = text.split(' ');
      ranges.add((words.length, parts.length));
      var left = x;
      for (final part in parts) {
        final right = left + 5.0 * part.length + 1;
        words.add(
          ExtractedWord(
            text: part,
            left: left,
            top: top,
            right: right,
            bottom: top + 9,
          ),
        );
        left = right + 4;
      }
    }
    lines.add(ExtractedLine(words));
    return ('p${_pages.length}l${lines.length}', ranges);
  }

  ExtractedDocument build() => ExtractedDocument(
    sourceName: 'synthetic.pdf',
    pages: [
      for (var i = 0; i < _pages.length; i++)
        ExtractedPage(
          pageNumber: i + 1,
          width: pageWidth,
          height: pageHeight,
          lines: _pages[i],
        ),
    ],
  );
}

FixturePointer _at(String line, (int, int) range) =>
    (line: line, word: range.$1, count: range.$2);

// Column x positions of the synthetic bank table.
const _xDate = 40.0;
const _xText = 110.0;
const _xDebit = 300.0;
const _xCredit = 380.0;
const _xAmount = 330.0;
const _xBalance = 450.0;

/// One bank row: date, narration, withdrawal or deposit, balance and an
/// optional wrapped narration line.
typedef _BankRow = ({
  String date,
  String narration,
  String amount,
  bool deposit,
  String balance,
  String? wrapped,
});

const List<_BankRow> _bankRows = [
  (
    date: '02/04/2026',
    narration: 'UPI/GROCERY MART',
    amount: '1,250.50',
    deposit: false,
    balance: '23,749.50',
    wrapped: null,
  ),
  (
    date: '05/04/2026',
    narration: 'NEFT SALARY ACME',
    amount: '50,000.00',
    deposit: true,
    balance: '73,749.50',
    wrapped: 'INFOTECH PVT LTD',
  ),
  (
    date: '10/04/2026',
    narration: 'ATM CASH WDL',
    amount: '5,000.00',
    deposit: false,
    balance: '68,749.50',
    wrapped: null,
  ),
  (
    date: '15/04/2026',
    narration: 'BILLPAY ELECTRICITY',
    amount: '2,345.00',
    deposit: false,
    balance: '66,404.50',
    wrapped: null,
  ),
  (
    date: '28/04/2026',
    narration: 'INTEREST CREDIT',
    amount: '123.45',
    deposit: true,
    balance: '66,527.95',
    wrapped: null,
  ),
];

/// Expected chronological values of [bankFixture]: (ISO date, paise, debit?).
const List<(String, int, bool)> bankExpected = [
  ('2026-04-02', 125050, true),
  ('2026-04-05', 5000000, false),
  ('2026-04-10', 500000, true),
  ('2026-04-15', 234500, true),
  ('2026-04-28', 12345, false),
];

/// A 3-page bank statement: a cover page (account number, period, closing
/// balance), then the table over pages 2 and 3 with a "balance brought
/// forward" line, a 2-line row and a totals line.
///
/// [newestFirst] prints the same rows in reverse. Without [withOpening] the
/// brought-forward line is listed in `otherLines` instead of pointed at.
/// With [markers] a single Amount column carries `Dr`/`Cr` and balances
/// carry `Cr`.
RowTaggingFixture bankFixture({
  bool newestFirst = false,
  bool withOpening = true,
  bool markers = false,
}) {
  final b = StatementDocBuilder();
  b.line([(40, 'SAMPLE COOPERATIVE BANK LTD')]);
  b.line([(40, 'Account No'), (120, '123456789012')]);
  final (periodLine, period) = b.line([
    (40, 'Statement Period'),
    (140, '01/04/2026'),
    (200, 'to'),
    (215, '30/04/2026'),
  ]);
  final (closingLine, closing) = b.line([
    (40, 'Closing Balance'),
    (140, '66,527.95'),
  ]);

  final rows = <FixtureRow>[];
  final otherLines = <String>[];
  FixturePointer? opening;

  void header() => b.line(
    markers
        ? [
            (_xDate, 'Date'),
            (_xText, 'Narration'),
            (_xAmount, 'Amount'),
            (_xBalance, 'Balance'),
          ]
        : [
            (_xDate, 'Date'),
            (_xText, 'Narration'),
            (_xDebit, 'Withdrawal'),
            (_xCredit, 'Deposit'),
            (_xBalance, 'Balance'),
          ],
  );

  void broughtForward() {
    final (id, cells) = b.line([
      (_xDate, '01/04/2026'),
      (_xText, 'BALANCE BROUGHT FORWARD'),
      (_xBalance, '25,000.00'),
    ]);
    if (withOpening) {
      opening = _at(id, cells[2]);
    } else {
      otherLines.add(id);
    }
  }

  void row(_BankRow r) {
    final (id, cells) = b.line([
      (_xDate, r.date),
      (_xText, r.narration),
      if (markers)
        (_xAmount, '${r.amount} ${r.deposit ? 'Cr' : 'Dr'}')
      else
        (r.deposit ? _xCredit : _xDebit, r.amount),
      (_xBalance, markers ? '${r.balance} Cr' : r.balance),
    ]);
    final lines = [id];
    if (r.wrapped != null) {
      lines.add(b.line([(_xText, r.wrapped!)]).$1);
    }
    rows.add(
      FixtureRow(
        lines: lines,
        date: _at(id, cells[0]),
        amount: _at(id, cells[2]),
        balance: _at(id, cells[3]),
      ),
    );
  }

  void totals() {
    final (id, _) = b.line([
      (_xDate, '30/04/2026'),
      (_xText, 'TOTAL'),
      (_xDebit, '8,595.50'),
      (_xCredit, '50,123.45'),
    ]);
    otherLines.add(id);
  }

  b.nextPage();
  header();
  if (newestFirst) {
    for (final r in _bankRows.reversed.take(3)) {
      row(r);
    }
    b.nextPage();
    header();
    for (final r in _bankRows.reversed.skip(3)) {
      row(r);
    }
    broughtForward();
  } else {
    broughtForward();
    for (final r in _bankRows.take(3)) {
      row(r);
    }
    b.nextPage();
    header();
    for (final r in _bankRows.skip(3)) {
      row(r);
    }
  }
  totals();

  return RowTaggingFixture(
    doc: b.build(),
    statementType: StatementType.bank,
    rows: rows,
    otherLines: otherLines,
    openingBalance: opening,
    closingBalance: _at(closingLine, closing[1]),
    periodStart: _at(periodLine, period[1]),
    periodEnd: _at(periodLine, period[3]),
  );
}

/// One card row: date, details, amount (unsigned purchase or credit) and
/// an optional wrapped details line.
typedef _CardRow = ({
  String date,
  String details,
  String amount,
  bool credit,
  String? wrapped,
});

const List<_CardRow> _cardRows = [
  (
    date: '06/03/2026',
    details: 'AMAZON RETAIL',
    amount: '2,499.00',
    credit: false,
    wrapped: null,
  ),
  (
    date: '10/03/2026',
    details: 'PAYMENT RECEIVED THANK YOU',
    amount: '12,000.00',
    credit: true,
    wrapped: null,
  ),
  (
    date: '15/03/2026',
    details: 'FUEL STATION',
    amount: '3,200.00',
    credit: false,
    wrapped: null,
  ),
  (
    date: '20/03/2026',
    details: 'REFUND MERCHANT',
    amount: '549.00',
    credit: true,
    wrapped: null,
  ),
  (
    date: '01/04/2026',
    details: 'RESTAURANT DINE',
    amount: '10,300.00',
    credit: false,
    wrapped: 'MUMBAI IN',
  ),
];

/// Expected values of [cardFixture] in printed (= chronological) order:
/// (ISO date, paise, debit?).
const List<(String, int, bool)> cardExpected = [
  ('2026-03-06', 249900, true),
  ('2026-03-10', 1200000, false),
  ('2026-03-15', 320000, true),
  ('2026-03-20', 54900, false),
  ('2026-04-01', 1030000, true),
];

/// A 2-page credit card statement: unsigned purchases, credits marked `Cr`
/// (or `-` with [minusCredits], D-058d), no running balance, opening and
/// closing printed as `Dr` on the cover. Without [withClosing] the closing
/// line is not printed; [closing] overrides the printed closing amount.
RowTaggingFixture cardFixture({
  bool minusCredits = false,
  bool withClosing = true,
  String closing = '15,450.00',
}) {
  final b = StatementDocBuilder();
  b.line([(40, 'SAMPLE BANK PLATINUM CREDIT CARD')]);
  b.line([(40, 'Card No 4111 XXXX XXXX 1234')]);
  final (periodLine, period) = b.line([
    (40, 'Statement Period'),
    (140, '05/03/2026'),
    (200, 'to'),
    (215, '04/04/2026'),
  ]);
  final (openingLine, opening) = b.line([
    (40, 'Previous Balance'),
    (140, '12,000.00 Dr'),
  ]);
  FixturePointer? closingPointer;
  if (withClosing) {
    final (closingLine, cells) = b.line([
      (40, 'Closing Balance'),
      (140, '$closing Dr'),
    ]);
    closingPointer = _at(closingLine, cells[1]);
  }
  b.line([(40, 'Payment Due Date'), (140, '24/04/2026')]);

  b.nextPage();
  b.line([(_xDate, 'Date'), (_xText, 'Transaction Details'), (400, 'Amount')]);
  final rows = <FixtureRow>[];
  for (final r in _cardRows) {
    final amount = !r.credit
        ? r.amount
        : minusCredits
        ? '-${r.amount}'
        : '${r.amount} Cr';
    final (id, cells) = b.line([
      (_xDate, r.date),
      (_xText, r.details),
      (400, amount),
    ]);
    final lines = [id];
    if (r.wrapped != null) lines.add(b.line([(_xText, r.wrapped!)]).$1);
    rows.add(
      FixtureRow(
        lines: lines,
        date: _at(id, cells[0]),
        amount: _at(id, cells[2]),
      ),
    );
  }

  return RowTaggingFixture(
    doc: b.build(),
    statementType: StatementType.creditCard,
    rows: rows,
    openingBalance: _at(openingLine, opening[1]),
    closingBalance: closingPointer,
    periodStart: _at(periodLine, period[1]),
    periodEnd: _at(periodLine, period[3]),
  );
}

/// One row of [tableFixture]: date, narration, amount text (may hold a
/// `Dr`/`Cr` word) and an optional balance text.
typedef TableRowSpec = ({
  String date,
  String narration,
  String amount,
  String? balance,
});

/// A one-page statement: title, optional opening and closing summary
/// lines, a period line, a header and [rows] in the given order.
RowTaggingFixture tableFixture({
  required StatementType type,
  required List<TableRowSpec> rows,
  String? opening,
  String? closing,
}) {
  final b = StatementDocBuilder();
  b.line([(40, 'SAMPLE BANK')]);
  FixturePointer? openingPointer;
  FixturePointer? closingPointer;
  if (opening != null) {
    final (id, cells) = b.line([(40, 'Opening Balance'), (140, opening)]);
    openingPointer = _at(id, cells[1]);
  }
  if (closing != null) {
    final (id, cells) = b.line([(40, 'Closing Balance'), (140, closing)]);
    closingPointer = _at(id, cells[1]);
  }
  final (periodLine, period) = b.line([
    (40, 'Statement Period'),
    (140, '01/05/2026'),
    (200, 'to'),
    (215, '31/05/2026'),
  ]);
  b.line([
    (_xDate, 'Date'),
    (_xText, 'Narration'),
    (_xAmount, 'Amount'),
    (_xBalance, 'Balance'),
  ]);
  final fixtureRows = <FixtureRow>[];
  for (final r in rows) {
    final (id, cells) = b.line([
      (_xDate, r.date),
      (_xText, r.narration),
      (_xAmount, r.amount),
      if (r.balance != null) (_xBalance, r.balance!),
    ]);
    fixtureRows.add(
      FixtureRow(
        lines: [id],
        date: _at(id, cells[0]),
        amount: _at(id, cells[2]),
        balance: r.balance == null ? null : _at(id, cells[3]),
      ),
    );
  }
  return RowTaggingFixture(
    doc: b.build(),
    statementType: type,
    rows: fixtureRows,
    openingBalance: openingPointer,
    closingBalance: closingPointer,
    periodStart: _at(periodLine, period[1]),
    periodEnd: _at(periodLine, period[3]),
  );
}

/// A document from plain text: one list of line texts per page; words are
/// split on spaces and placed left to right on a page [pageWidth] wide.
ExtractedDocument textDocument(
  List<List<String>> pages, {
  double pageWidth = 595,
}) {
  final b = StatementDocBuilder(
    pageWidth: pageWidth,
    pageHeight: 20 + 12.0 * 210,
    lineGap: 12,
  );
  for (var p = 0; p < pages.length; p++) {
    if (p > 0) b.nextPage();
    for (final text in pages[p]) {
      b.line([(10, text)]);
    }
  }
  return b.build();
}
