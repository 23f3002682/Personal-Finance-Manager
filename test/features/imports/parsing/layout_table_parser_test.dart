import 'dart:io';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../../../tool/layout_probe.dart' as probe;
import '../../../helpers/synthetic_pdf.dart';

ExtractedWord _w(
  String text,
  double left,
  double right,
  double top,
  double bottom,
) => ExtractedWord(
  text: text,
  left: left,
  top: top,
  right: right,
  bottom: bottom,
);

ExtractedLine _l(List<ExtractedWord> words) => ExtractedLine(words);

PdfLayout _bankLayout() => PdfLayout(
  statementType: StatementType.bank,
  columns: [
    LayoutColumn(field: LayoutField.valueDate, left: 100, right: 155),
    LayoutColumn(field: LayoutField.date, left: 36, right: 98),
    LayoutColumn(field: LayoutField.narration, left: 158, right: 325),
    LayoutColumn(field: LayoutField.debit, left: 330, right: 410),
    LayoutColumn(field: LayoutField.credit, left: 415, right: 495),
    LayoutColumn(field: LayoutField.balance, left: 500, right: 575),
  ],
  summaryLabels: {
    'Statement From': 'periodStart',
    'Statement To': 'periodEnd',
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
  },
  headerSynonyms: {'value date': LayoutField.valueDate},
);

void main() {
  const extractor = PdfTextExtractor();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  group('parseWithLayout end-to-end synthetic PDFs', () {
    test('parses 2-page bank statement + empty image page with multi-line narrations and right-aligned amounts', () async {
      // Debit header sits at [378..400], while right-aligned "1,250.50" at x=402
      // starts well left of the header word (~366), matching real bank PDFs.
      final page1 = <PdfText>[
        const PdfText('SAMPLE BANK SAVINGS ACCOUNT', 40, 30, size: 12),
        const PdfText('Statement From: 01/04/2025', 40, 52),
        const PdfText('Statement To: 30/04/2025', 260, 52),
        const PdfText('Opening Balance: Rs. 10,000.00', 40, 70),
        // Table header (also checks "Closing Balance" header is skipped before summary scan)
        const PdfText('Date', 40, 100),
        const PdfText('Value Date', 104, 100),
        const PdfText('Description', 162, 100),
        const PdfText('Debit', 400, 100, alignRight: true),
        const PdfText('Credit', 485, 100, alignRight: true),
        const PdfText('Closing Balance', 570, 100, alignRight: true),
        // Row 1 + continuation narration
        const PdfText('02/04/2025', 40, 122),
        const PdfText('02/04/2025', 104, 122),
        const PdfText('UPI/GROCERY MART', 162, 122),
        const PdfText('1,250.50', 402, 122, alignRight: true),
        const PdfText('8,749.50', 570, 122, alignRight: true),
        const PdfText('REF SECTOR 21 BENGALURU', 162, 134),
        // Row 2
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
        // Row 3 + trailing continuation after lastTxIndex
        const PdfText('12/04/2025', 40, 82),
        const PdfText('12/04/2025', 104, 82),
        const PdfText('ATM CASH WITHDRAWAL', 162, 82),
        const PdfText('5,000.00', 402, 82, alignRight: true),
        const PdfText('53,749.50', 570, 82, alignRight: true),
        const PdfText('TERMINAL ID 9001', 162, 94),
        // Summary block below table
        const PdfText('Closing Balance: Rs. 53,749.50', 40, 130),
        const PdfText('Generated offline - do not treat as row', 40, 150),
      ];

      // Page 3: image-only / no text layer on this page
      final pdfBytes = await buildSyntheticPdf([page1, page2, const []]);
      final doc = await extractor.extract(pdfBytes, sourceName: 'bank.pdf');
      final parsed = parseWithLayout(
        doc,
        _bankLayout(),
        parserId: 'pdf-layout/v1',
      );
      final reconciliation = reconcileStatement(parsed);

      expect(parsed.metadata.type, StatementType.bank);
      expect(parsed.metadata.openingBalance, const Money(1000000));
      expect(parsed.metadata.closingBalance, const Money(5374950));
      expect(parsed.metadata.periodStart, LocalDate(2025, 4, 1));
      expect(parsed.metadata.periodEnd, LocalDate(2025, 4, 30));
      expect(parsed.cardDue, isNull);

      expect(parsed.rows, hasLength(3));
      expect(
        parsed.rows[0].narration,
        'UPI/GROCERY MART REF SECTOR 21 BENGALURU',
      );
      expect(parsed.rows[0].amount, const Money(125050));
      expect(parsed.rows[0].direction, EntryDirection.debit);
      expect(parsed.rows[0].runningBalance, const Money(874950));
      expect(parsed.rows[0].raw['text'], contains('\n'));

      expect(parsed.rows[1].amount, const Money(5000000));
      expect(parsed.rows[1].direction, EntryDirection.credit);

      expect(parsed.rows[2].narration, 'ATM CASH WITHDRAWAL TERMINAL ID 9001');
      expect(parsed.rows[2].sourcePage, 2);

      final emptyPageIssues = parsed.issues.where(
        (i) => i.code == 'empty_page',
      );
      expect(emptyPageIssues, hasLength(1));
      expect(emptyPageIssues.single.blocking, isFalse);
      expect(emptyPageIssues.single.message, contains('3'));

      expect(reconciliation.status, ReconciliationStatus.reconciled);
      expect(reconciliation.isReconciled, isTrue);
    });

    test('parses grouped credit card statement with Cr credits and reconciles with non-blocking date_order warning', () async {
      final cardLayout = PdfLayout(
        statementType: StatementType.creditCard,
        unsignedAmountMeans: 'debit',
        columns: [
          LayoutColumn(field: LayoutField.date, left: 36, right: 98),
          LayoutColumn(field: LayoutField.narration, left: 105, right: 340),
          LayoutColumn(field: LayoutField.reference, left: 345, right: 430),
          LayoutColumn(field: LayoutField.amount, left: 435, right: 565),
        ],
        summaryLabels: {
          'Billing From': 'periodStart',
          'Statement Date': 'periodEnd',
          'Previous Balance': 'openingBalance',
          'Total Amount Due': 'closingBalance',
          'Minimum Amount Due': 'minimumDue',
          'Payment Due Date': 'dueDate',
        },
      );

      final cardPage = <PdfText>[
        const PdfText('CARD STATEMENT SUMMARY', 40, 30, size: 12),
        const PdfText('Billing From: 01/05/2025', 40, 50),
        const PdfText('Statement Date: 31/05/2025', 260, 50),
        const PdfText('Previous Balance: Rs. 4,000.00', 40, 68),
        const PdfText('Total Amount Due: Rs. 7,250.00', 40, 84),
        const PdfText('Minimum Amount Due: Rs. 365.00', 260, 84),
        const PdfText('Payment Due Date: 20/06/2025', 40, 100),
        // Table header
        const PdfText('Date', 40, 130),
        const PdfText('Description', 110, 130),
        const PdfText('Ref No', 350, 130),
        const PdfText('Amount', 560, 130, alignRight: true),
        // Primary card member rows (dates later in month)
        const PdfText('18/05/2025', 40, 152),
        const PdfText('ONLINE MARKETPLACE', 110, 152),
        const PdfText('TXN1001', 350, 152),
        const PdfText('2,500.00', 560, 152, alignRight: true),
        const PdfText('TXN1001B', 350, 164),
        const PdfText('22/05/2025', 40, 182),
        const PdfText('AUTOPAY PAYMENT RECEIVED', 110, 182),
        const PdfText('1,000.00 Cr', 560, 182, alignRight: true),
        // Section sub-header inside narration column only (not a stray/financial row)
        const PdfText('ADDON MEMBER SPEND SUMMARY', 110, 210),
        // Add-on card member row (earlier date -> out of chronological order)
        const PdfText('10/05/2025', 40, 232),
        const PdfText('PHARMACY STORE', 110, 232),
        const PdfText('1,750.00', 560, 232, alignRight: true),
      ];

      final pdfBytes = await buildSyntheticPdf([cardPage]);
      final doc = await extractor.extract(pdfBytes, sourceName: 'card.pdf');
      final parsed = parseWithLayout(
        doc,
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      final reconciliation = reconcileStatement(parsed);

      expect(parsed.metadata.type, StatementType.creditCard);
      expect(parsed.metadata.openingBalance, const Money(400000));
      expect(parsed.metadata.closingBalance, const Money(725000));
      expect(parsed.cardDue?.totalDue, const Money(725000));
      expect(parsed.cardDue?.minimumDue, const Money(36500));
      expect(parsed.cardDue?.dueDate, LocalDate(2025, 6, 20));
      expect(parsed.issues.where((i) => i.code == 'date_order'), isEmpty);

      expect(parsed.rows, hasLength(3));
      expect(parsed.rows[0].direction, EntryDirection.debit);
      expect(parsed.rows[0].reference, 'TXN1001 TXN1001B');
      expect(parsed.rows[1].direction, EntryDirection.credit);
      expect(parsed.rows[2].date, LocalDate(2025, 5, 10));

      expect(reconciliation.status, ReconciliationStatus.reconciled);
      expect(reconciliation.isReconciled, isTrue);
      final dateOrder = reconciliation.issues.where(
        (i) => i.code == 'date_order',
      );
      expect(dateOrder, hasLength(1));
      expect(dateOrder.single.blocking, isFalse);
    });
  });

  group('parseWithLayout unit rules & edge cases', () {
    test(
      'handles dateHasTime, twoDigitYearCentury, and newestFirst reordering',
      () {
        final layout = PdfLayout(
          statementType: StatementType.bank,
          dateHasTime: true,
          twoDigitYearCentury: 2000,
          newestFirst: true,
          columns: [
            LayoutColumn(field: LayoutField.date, left: 30, right: 125),
            LayoutColumn(field: LayoutField.narration, left: 130, right: 320),
            LayoutColumn(field: LayoutField.debit, left: 330, right: 410),
            LayoutColumn(field: LayoutField.credit, left: 420, right: 500),
            LayoutColumn(field: LayoutField.ignore, left: 510, right: 570),
          ],
        );

        final doc = ExtractedDocument(
          sourceName: 'timed.pdf',
          pages: [
            ExtractedPage(
              pageNumber: 1,
              width: 595,
              height: 842,
              lines: [
                _l([
                  _w('Date', 35, 60, 40, 49),
                  _w('Narration', 135, 180, 40, 49),
                  _w('Debit', 350, 380, 40, 49),
                  _w('Credit', 440, 470, 40, 49),
                ]),
                _l([
                  _w('15/04/25', 35, 75, 60, 69),
                  _w('14:32', 80, 108, 60, 69),
                  _w('LATER', 135, 170, 60, 69),
                  _w('250.00', 360, 395, 60, 69),
                  _w('TAG2', 520, 550, 60, 69),
                ]),
                _l([
                  _w('02/04/25', 35, 75, 80, 89),
                  _w('09:10', 80, 108, 80, 89),
                  _w('EARLIER', 135, 175, 80, 89),
                  _w('1000.00', 440, 485, 80, 89),
                  _w('TAG1', 520, 550, 80, 89),
                ]),
              ],
            ),
          ],
        );

        final parsed = parseWithLayout(doc, layout, parserId: 'pdf-layout/v1');
        expect(parsed.rows, hasLength(2));
        expect(parsed.rows[0].date, LocalDate(2025, 4, 2));
        expect(parsed.rows[0].ordinal, 0);
        expect(parsed.rows[0].narration, 'EARLIER');
        expect(parsed.rows[0].raw['pdf:ignore#4'], 'TAG1');
        expect(parsed.rows[1].date, LocalDate(2025, 4, 15));
        expect(parsed.rows[1].ordinal, 1);
        expect(parsed.rows[1].sourceLine, 2);
      },
    );

    test('preserves evidence lines inside table (invalid date, stray words) and ignores outside text', () {
      final doc = ExtractedDocument(
        sourceName: 'edge.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              // Text above table (even with numbers) must NOT become a row
              _l([
                _w('ACCOUNT', 40, 90, 20, 29),
                _w('999.00', 350, 390, 20, 29),
              ]),
              _l([
                _w('Date', 40, 60, 40, 49),
                _w('Particulars', 165, 220, 40, 49),
                _w('Debit', 360, 390, 40, 49),
                _w('Credit', 440, 470, 40, 49),
                _w('Balance', 520, 560, 40, 49),
              ]),
              // Valid tx 1 (also checks <= 3pt edge tolerance: right=410, center=412.5 -> 2.5pt <= 3pt)
              _l([
                _w('01/04/2025', 40, 90, 60, 69),
                _w('FIRST TX', 165, 210, 60, 69),
                _w(
                  '100.00',
                  395,
                  430,
                  60,
                  69,
                ), // wait: use debit [330,410], center=412.5 -> 400..425
              ]),
              // Line with invalid date but financial amount between tx1 and tx2 -> invalid_date row
              _l([
                _w('99/99/2025', 40, 90, 80, 89),
                _w('BROKEN DATE TX', 165, 250, 80, 89),
                _w('200.00', 350, 390, 80, 89),
              ]),
              // Stray word (between 98 and 158, e.g. center=125 outside 3pt tolerance, or > 3pt from 325/330)
              // Let's put stray word at [326..328] -> wait between 325..330 is only 5pt, use layout without valueDate at [100..155]
              _l([
                _w('STRAY', 110, 145, 100, 109),
                _w('TEXT', 165, 195, 100, 109),
              ]),
              // Valid tx 2
              _l([
                _w('03/04/2025', 40, 90, 120, 129),
                _w('SECOND TX', 165, 215, 120, 129),
                _w('50.00', 350, 390, 120, 129),
              ]),
              // Text below table with stray words must NOT become a row
              _l([_w('FOOTER NOTE', 110, 150, 150, 159)]),
            ],
          ),
        ],
      );

      final layout = PdfLayout(
        statementType: StatementType.bank,
        columns: [
          LayoutColumn(field: LayoutField.date, left: 36, right: 98),
          LayoutColumn(field: LayoutField.narration, left: 158, right: 325),
          LayoutColumn(field: LayoutField.debit, left: 330, right: 410),
          LayoutColumn(field: LayoutField.credit, left: 420, right: 500),
          LayoutColumn(field: LayoutField.balance, left: 505, right: 575),
        ],
      );

      // Adjust row 0's amount center to 412.5 (outside [330,410] by 2.5pt <= 3pt, closer to 410 than 420!)
      final tweakedDoc = ExtractedDocument(
        sourceName: doc.sourceName,
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              doc.pages.single.lines[0],
              doc.pages.single.lines[1],
              _l([
                _w('01/04/2025', 40, 90, 60, 69),
                _w('FIRST TX', 165, 210, 60, 69),
                _w('100.00', 400, 425, 60, 69), // center 412.5 -> 2.5pt from 410 (debit), 7.5pt from 420 (credit)
              ]),
              doc.pages.single.lines[3],
              doc.pages.single.lines[4],
              doc.pages.single.lines[5],
              doc.pages.single.lines[6],
            ],
          ),
        ],
      );

      final parsed = parseWithLayout(
        tweakedDoc,
        layout,
        parserId: 'pdf-layout/v1',
      );

      expect(parsed.rows, hasLength(4));
      expect(parsed.rows[0].amount, const Money(10000));
      expect(parsed.rows[0].direction, EntryDirection.debit);
      expect(parsed.rows[0].issues, isEmpty);

      expect(
        parsed.rows[1].issues.any(
          (i) => i.code == 'invalid_date' && i.blocking,
        ),
        isTrue,
      );
      expect(parsed.rows[1].amount, const Money(20000));

      expect(
        parsed.rows[2].issues.any(
          (i) => i.code == 'misaligned_row' && i.blocking,
        ),
        isTrue,
      );
      expect(parsed.rows[3].narration, 'SECOND TX');
    });

    test('flags explicit vs printed conflicts, unparseable summary labels, unsupported_scan, and no_rows', () {
      final layout = PdfLayout(
        statementType: StatementType.creditCard,
        columns: [
          LayoutColumn(field: LayoutField.date, left: 30, right: 100),
          LayoutColumn(field: LayoutField.narration, left: 105, right: 395),
          LayoutColumn(field: LayoutField.amount, left: 400, right: 500),
        ],
        summaryLabels: {
          'Opening Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
          'Total Amount Due': 'totalDue',
          'Minimum Amount Due': 'minimumDue',
          'Payment Due Date': 'dueDate',
        },
      );

      final conflictDoc = ExtractedDocument(
        sourceName: 'conflict.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([_w('Opening Balance: 100.00', 40, 200, 20, 29)]),
              _l([_w('Closing Balance: 300.00', 40, 200, 35, 44)]),
              _l([_w('Total Amount Due: N/A', 40, 200, 50, 59)]),
              _l([_w('Payment Due Date: TBD', 40, 200, 65, 74)]),
              _l([
                _w('05/05/2025', 35, 90, 90, 99),
                _w('200.00', 410, 450, 90, 99),
              ]),
            ],
          ),
        ],
      );

      final parsedConflict = parseWithLayout(
        conflictDoc,
        layout,
        parserId: 'pdf-layout/v1',
        explicit: const StatementMetadata(closingBalance: Money(99900)),
      );

      // Explicit closing wins over printed closing, and conflict blocks.
      expect(parsedConflict.metadata.closingBalance, const Money(99900));
      expect(
        parsedConflict.issues.any(
          (i) => i.code == 'contradictory_metadata' && i.blocking,
        ),
        isTrue,
      );
      final invalidMeta = parsedConflict.issues
          .where((i) => i.code == 'invalid_metadata' && i.blocking)
          .toList();
      expect(invalidMeta, hasLength(2));
      expect(invalidMeta.map((i) => i.message).join(' '), contains('totalDue'));
      expect(invalidMeta.map((i) => i.message).join(' '), contains('dueDate'));
      // Because 'totalDue' was separately labelled (even though invalid),
      // closingBalance must NOT silently overwrite cardDue.totalDue.
      expect(parsedConflict.cardDue, isNull);
      // Layout type always comes from layout.statementType even when explicit differs.
      expect(parsedConflict.metadata.type, StatementType.creditCard);

      // Separate valid totalDue overrides closingBalance copy into cardDue.totalDue.
      final distinctDueDoc = ExtractedDocument(
        sourceName: 'distinct_due.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([_w('Closing Balance: 5,000.00', 40, 200, 20, 29)]),
              _l([_w('Total Amount Due: 4,200.00', 40, 200, 35, 44)]),
              _l([
                _w('05/05/2025', 35, 90, 90, 99),
                _w('PURCHASE', 115, 190, 90, 99),
                _w('200.00', 410, 450, 90, 99),
              ]),
            ],
          ),
        ],
      );
      final parsedDistinctDue = parseWithLayout(
        distinctDueDoc,
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(parsedDistinctDue.metadata.closingBalance, const Money(500000));
      expect(parsedDistinctDue.cardDue?.totalDue, const Money(420000));

      // unsupported_scan
      final scanDoc = ExtractedDocument(sourceName: 'scan.pdf', pages: []);
      final parsedScan = parseWithLayout(
        scanDoc,
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(
        parsedScan.issues.any(
          (i) => i.code == 'unsupported_scan' && i.blocking,
        ),
        isTrue,
      );

      // no_rows (has >= 20 characters so ExtractedDocument.hasTextLayer is true)
      final noRowsDoc = ExtractedDocument(
        sourceName: 'empty_rows.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([
                _w('Transaction Date', 35, 95, 40, 49),
                _w('Narration Details', 110, 220, 40, 49),
                _w('Amount (INR)', 410, 480, 40, 49),
              ]),
            ],
          ),
        ],
      );
      final parsedNoRows = parseWithLayout(
        noRowsDoc,
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(
        parsedNoRows.issues.any((i) => i.code == 'no_rows' && i.blocking),
        isTrue,
      );
    });

    test('CardDueInfo JSON serialization round-trips', () {
      final info = CardDueInfo(
        totalDue: const Money(125050),
        minimumDue: const Money(6500),
        dueDate: LocalDate(2025, 6, 20),
      );
      final restored = CardDueInfo.fromJson(info.toJson());
      expect(restored.totalDue, const Money(125050));
      expect(restored.minimumDue, const Money(6500));
      expect(restored.dueDate, LocalDate(2025, 6, 20));
    });

    test('parses credit card Dr/Cr summary amounts and keeps bank layout convention unchanged', () {
      final cardLayout = PdfLayout(
        statementType: StatementType.creditCard,
        unsignedAmountMeans: 'debit',
        columns: [
          LayoutColumn(field: LayoutField.date, left: 30, right: 100),
          LayoutColumn(field: LayoutField.narration, left: 105, right: 395),
          LayoutColumn(field: LayoutField.amount, left: 400, right: 500),
        ],
        summaryLabels: {
          'Previous Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
          'Total Amount Due': 'totalDue',
          'Minimum Amount Due': 'minimumDue',
        },
      );

      ExtractedDocument summaryDoc(List<String> lines) => ExtractedDocument(
        sourceName: 'card_sum.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              for (var i = 0; i < lines.length; i++)
                _l([_w(lines[i], 40, 300, 20.0 + i * 16, 29.0 + i * 16)]),
              _l([
                _w('05/05/2025', 35, 90, 150, 159),
                _w('PURCHASE', 115, 190, 150, 159),
                _w('100.00', 410, 450, 150, 159),
              ]),
            ],
          ),
        ],
      );

      // Previous Balance 500.00 Cr -> -500.00; Total Amount Due 1,500.00 Dr -> +1,500.00.
      final drCr = parseWithLayout(
        summaryDoc([
          'Previous Balance 500.00 Cr',
          'Total Amount Due 1,500.00 Dr',
          'Minimum Amount Due 500.00',
        ]),
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      expect(drCr.metadata.openingBalance, const Money(-50000));
      expect(drCr.cardDue?.totalDue, const Money(150000));
      expect(drCr.cardDue?.minimumDue, const Money(50000));

      // Marker first: Cr 500.00 -> -500.00; parentheses (500.00) -> -500.00; unmarked 1,500.00 -> +1,500.00.
      final markerFirstAndParens = parseWithLayout(
        summaryDoc([
          'Previous Balance Cr 500.00',
          'Closing Balance 1,500.00',
          'Minimum Amount Due (500.00)',
        ]),
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      expect(markerFirstAndParens.metadata.openingBalance, const Money(-50000));
      expect(markerFirstAndParens.metadata.closingBalance, const Money(150000));
      expect(markerFirstAndParens.cardDue?.minimumDue, const Money(-50000));

      // -500.00 Cr -> invalid_metadata (signed rest with Cr marker).
      final signedWithMarker = parseWithLayout(
        summaryDoc(['Previous Balance -500.00 Cr']),
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      expect(signedWithMarker.metadata.openingBalance, isNull);
      expect(
        signedWithMarker.issues.any(
          (i) => i.code == 'invalid_metadata' && i.blocking,
        ),
        isTrue,
      );

      // Bank layout: 5,000.00 Dr stays -5,000.00.
      final bankParsed = parseWithLayout(
        summaryDoc(['Opening Balance 5,000.00 Dr']),
        _bankLayout(),
        parserId: 'pdf-layout/v1',
      );
      expect(bankParsed.metadata.openingBalance, const Money(-500000));
    });

    test(
      'card statement with credit opening balance reconciles end-to-end',
      () {
        final cardLayout = PdfLayout(
          statementType: StatementType.creditCard,
          unsignedAmountMeans: 'debit',
          columns: [
            LayoutColumn(field: LayoutField.date, left: 30, right: 100),
            LayoutColumn(field: LayoutField.narration, left: 105, right: 395),
            LayoutColumn(field: LayoutField.amount, left: 400, right: 500),
          ],
          summaryLabels: {
            'Statement From': 'periodStart',
            'Statement To': 'periodEnd',
            'Previous Balance': 'openingBalance',
            'Total Amount Due': 'closingBalance',
          },
        );
        final doc = ExtractedDocument(
          sourceName: 'card_credit_open.pdf',
          pages: [
            ExtractedPage(
              pageNumber: 1,
              width: 595,
              height: 842,
              lines: [
                _l([_w('Statement From: 01/05/2025', 40, 220, 20, 29)]),
                _l([_w('Statement To: 31/05/2025', 40, 220, 35, 44)]),
                _l([_w('Previous Balance: 500.00 Cr', 40, 240, 50, 59)]),
                _l([_w('Total Amount Due: 700.00 Dr', 40, 240, 65, 74)]),
                _l([
                  _w('10/05/2025', 35, 90, 100, 109),
                  _w('STORE PURCHASE', 115, 220, 100, 109),
                  _w('1,200.00', 410, 460, 100, 109),
                ]),
              ],
            ),
          ],
        );

        final parsed = parseWithLayout(
          doc,
          cardLayout,
          parserId: 'pdf-layout/v1',
        );
        final recon = reconcileStatement(parsed);
        expect(parsed.metadata.openingBalance, const Money(-50000));
        expect(parsed.metadata.closingBalance, const Money(70000));
        expect(recon.status, ReconciliationStatus.reconciled);
        expect(recon.expectedClosing, const Money(70000));
      },
    );

    test('counts unattached text-only lines inside table per page without leaking line text', () {
      final layout = PdfLayout(
        statementType: StatementType.bank,
        columns: [
          LayoutColumn(field: LayoutField.date, left: 30, right: 100),
          LayoutColumn(field: LayoutField.narration, left: 105, right: 350),
          LayoutColumn(field: LayoutField.debit, left: 355, right: 440),
          LayoutColumn(field: LayoutField.credit, left: 445, right: 530),
        ],
      );

      ExtractedDocument docWithUnattached(int count) => ExtractedDocument(
        sourceName: 'unattached.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([
                _w('01/05/2025', 35, 95, 100, 110),
                _w('FIRST ROW', 110, 180, 100, 110),
                _w('100.00', 360, 410, 100, 110),
              ]),
              // Gap > 1.5 * 10 = 15pt below previous bottom (110) -> cannot continue.
              for (var i = 0; i < count; i++)
                _l([
                  _w(
                    'SECRET_UNATTACHED_$i',
                    110,
                    260,
                    130.0 + i * 30,
                    140.0 + i * 30,
                  ),
                ]),
              _l([
                _w('05/05/2025', 35, 95, 220, 230),
                _w('SECOND ROW', 110, 190, 220, 230),
                _w('200.00', 360, 410, 220, 230),
              ]),
            ],
          ),
        ],
      );

      final one = parseWithLayout(
        docWithUnattached(1),
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(one.rows, hasLength(2));
      final oneIssues = one.issues.where((i) => i.code == 'unattached_line');
      expect(oneIssues, hasLength(1));
      expect(oneIssues.single.blocking, isFalse);
      expect(
        oneIssues.single.message,
        'Page 1: 1 line(s) inside the table belong to no row.',
      );
      expect(oneIssues.single.message, isNot(contains('SECRET_UNATTACHED')));

      final two = parseWithLayout(
        docWithUnattached(2),
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(two.rows, hasLength(2));
      final twoIssues = two.issues.where((i) => i.code == 'unattached_line');
      expect(twoIssues, hasLength(1));
      expect(
        twoIssues.single.message,
        'Page 1: 2 line(s) inside the table belong to no row.',
      );

      final zero = parseWithLayout(
        docWithUnattached(0),
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(zero.rows, hasLength(2));
      expect(zero.issues.where((i) => i.code == 'unattached_line'), isEmpty);
    });

    test('B-1(a): undated mid-table line with header words and amount becomes invalid_date row; real repeated header stays header', () async {
      final page1 = <PdfText>[
        const PdfText('SAMPLE BANK SAVINGS ACCOUNT', 40, 30, size: 12),
        const PdfText('Statement From: 01/04/2025', 40, 52),
        const PdfText('Statement To: 30/04/2025', 260, 52),
        const PdfText('Opening Balance: Rs. 10,000.00', 40, 70),
        // Table header
        const PdfText('Date', 40, 100),
        const PdfText('Value Date', 104, 100),
        const PdfText('Description', 162, 100),
        const PdfText('Debit', 400, 100, alignRight: true),
        const PdfText('Credit', 485, 100, alignRight: true),
        const PdfText('Closing Balance', 570, 100, alignRight: true),
        // Row 1
        const PdfText('02/04/2025', 40, 122),
        const PdfText('02/04/2025', 104, 122),
        const PdfText('UPI/GROCERY MART', 162, 122),
        const PdfText('1,000.00', 402, 122, alignRight: true),
        const PdfText('9,000.00', 570, 122, alignRight: true),
        // Undated mid-table line carrying header words ("DEBIT", "CREDIT") AND an amount
        const PdfText(
          'DEBIT CARD ANNUAL FEE REVERSAL CREDIT',
          162,
          142,
          size: 7.5,
        ),
        const PdfText('500.00', 485, 142, alignRight: true),
        // Undated mid-table line carrying header words AND a malformed amount (digit in financial col)
        const PdfText('DEBIT CREDIT ADJUSTMENT', 162, 162),
        const PdfText('500.00XYZ', 485, 162, alignRight: true),
        // Row 2
        const PdfText('10/04/2025', 40, 182),
        const PdfText('10/04/2025', 104, 182),
        const PdfText('METRO CARD RECHARGE', 162, 182),
        const PdfText('200.00', 402, 182, alignRight: true),
        const PdfText('9,300.00', 570, 182, alignRight: true),
      ];

      final page2 = <PdfText>[
        // Repeated real header on page 2 (no amounts) -> must still be skipped as header
        const PdfText('Date', 40, 60),
        const PdfText('Value Date', 104, 60),
        const PdfText('Description', 162, 60),
        const PdfText('Debit', 400, 60, alignRight: true),
        const PdfText('Credit', 485, 60, alignRight: true),
        const PdfText('Closing Balance', 570, 60, alignRight: true),
        const PdfText('15/04/2025', 40, 82),
        const PdfText('15/04/2025', 104, 82),
        const PdfText('SALARY CREDIT', 162, 82),
        const PdfText('1,000.00', 485, 82, alignRight: true),
        const PdfText('10,300.00', 570, 82, alignRight: true),
        const PdfText('Closing Balance: Rs. 10,300.00', 40, 120),
      ];

      final pdfBytes = await buildSyntheticPdf([page1, page2]);
      final doc = await extractor.extract(pdfBytes, sourceName: 'b1a.pdf');
      final parsed = parseWithLayout(
        doc,
        _bankLayout(),
        parserId: 'pdf-layout/v1',
      );

      // 3 valid rows + 2 undated mid-table amount rows; repeated header is NOT a row.
      expect(parsed.rows, hasLength(5));
      final reversal = parsed.rows[1];
      expect(reversal.narration, 'DEBIT CARD ANNUAL FEE REVERSAL CREDIT');
      expect(reversal.amount, const Money(50000));
      expect(reversal.direction, EntryDirection.credit);
      expect(
        reversal.issues.any((i) => i.code == 'invalid_date' && i.blocking),
        isTrue,
      );

      final malformed = parsed.rows[2];
      expect(malformed.narration, 'DEBIT CREDIT ADJUSTMENT');
      expect(
        malformed.issues.any((i) => i.code == 'invalid_date' && i.blocking),
        isTrue,
      );
      expect(
        malformed.issues.any((i) => i.code == 'invalid_amount' && i.blocking),
        isTrue,
      );

      expect(parsed.rows[4].sourcePage, 2);
      expect(parsed.rows[4].narration, 'SALARY CREDIT');
      expect(parsed.issues.where((i) => i.code == 'edge_amount_line'), isEmpty);
      expect(parsed.issues.where((i) => i.code == 'invalid_metadata'), isEmpty);
    });

    test('B-1(b): page-edge lines with unlabelled amounts emit edge_amount_line; summary labels, continuations, and page footers do not', () {
      final layout = _bankLayout();

      // 1) Unlabelled credit amount below last row + footer "Page 1 of 2" in balance column
      //    + valid continuation line right below last row.
      final docWithEdge = ExtractedDocument(
        sourceName: 'edge_amounts.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([
                _w('Date', 40, 70, 40, 50),
                _w('Description', 162, 240, 40, 50),
                _w('Debit', 360, 400, 40, 50),
                _w('Credit', 445, 485, 40, 50),
                _w('Closing', 505, 535, 40, 50),
                _w('Balance', 538, 570, 40, 50),
              ]),
              _l([
                _w('02/04/2025', 40, 95, 70, 80),
                _w('GROCERY MART', 162, 260, 70, 80),
                _w('1,000.00', 350, 402, 70, 80),
                _w('9,000.00', 515, 570, 70, 80),
              ]),
              // Continuation line after last row (within gap, narration only) -> attached, NOT counted.
              _l([_w('BRANCH BENGALURU NORTH', 162, 300, 86, 96)]),
              // Unlabelled line below last row carrying an amount in the credit column -> counted!
              _l([
                _w('SECRET_UNLABELLED_CREDIT', 162, 310, 130, 140),
                _w('500.00', 445, 490, 130, 140),
              ]),
              // Footer "Page 1 of 2" landing inside balance column -> NOT a parseable amount, NOT counted.
              _l([
                _w('Page', 502, 520, 780, 790),
                _w('1', 523, 530, 780, 790),
                _w('of', 533, 545, 780, 790),
                _w('2', 548, 556, 780, 790),
              ]),
            ],
          ),
        ],
      );

      final parsedEdge = parseWithLayout(
        docWithEdge,
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(parsedEdge.rows, hasLength(1));
      expect(
        parsedEdge.rows.single.narration,
        'GROCERY MART BRANCH BENGALURU NORTH',
      );
      final edgeIssues = parsedEdge.issues
          .where((i) => i.code == 'edge_amount_line')
          .toList();
      expect(edgeIssues, hasLength(1));
      expect(edgeIssues.single.blocking, isFalse);
      expect(
        edgeIssues.single.message,
        'Page 1: 1 line(s) outside the table carry amounts and were not read.',
      );
      expect(
        edgeIssues.single.message,
        isNot(contains('SECRET_UNLABELLED_CREDIT')),
      );
      expect(edgeIssues.single.message, isNot(contains('500.00')));

      // 2) Same amount line below last row matching a configured summary label -> no edge_amount_line.
      final docWithSummary = ExtractedDocument(
        sourceName: 'edge_summary.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([
                _w('02/04/2025', 40, 95, 70, 80),
                _w('GROCERY MART', 162, 260, 70, 80),
                _w('1,000.00', 350, 402, 70, 80),
                _w('9,000.00', 515, 570, 70, 80),
              ]),
              _l([
                _w('Closing', 162, 200, 130, 140),
                _w('Balance', 205, 250, 130, 140),
                _w('9,000.00', 445, 490, 130, 140),
              ]),
            ],
          ),
        ],
      );
      final parsedSummary = parseWithLayout(
        docWithSummary,
        layout,
        parserId: 'pdf-layout/v1',
      );
      expect(parsedSummary.metadata.closingBalance, const Money(900000));
      expect(
        parsedSummary.issues.where((i) => i.code == 'edge_amount_line'),
        isEmpty,
      );

      // 3) Card layout page-edge line with card marker amount "500.00 (Cr)" is counted,
      //    and lines both above first row and below last row sum per page.
      final cardLayout = PdfLayout(
        statementType: StatementType.creditCard,
        unsignedAmountMeans: 'debit',
        columns: [
          LayoutColumn(field: LayoutField.date, left: 36, right: 98),
          LayoutColumn(field: LayoutField.narration, left: 105, right: 390),
          LayoutColumn(field: LayoutField.amount, left: 400, right: 560),
        ],
      );
      final cardEdgeDoc = ExtractedDocument(
        sourceName: 'card_edge.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              // Above first row with card Cr marker
              _l([
                _w('CARRIED FORWARD', 110, 240, 30, 40),
                _w('500.00', 440, 480, 30, 40),
                _w('(Cr)', 485, 510, 30, 40),
              ]),
              _l([
                _w('10/05/2025', 40, 95, 70, 80),
                _w('BOOK STORE', 110, 200, 70, 80),
                _w('1,200.00', 440, 490, 70, 80),
              ]),
              // Below last row with plain amount
              _l([
                _w('UNLABELLED FEE', 110, 220, 120, 130),
                _w('250.00', 440, 480, 120, 130),
              ]),
            ],
          ),
        ],
      );
      final parsedCardEdge = parseWithLayout(
        cardEdgeDoc,
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      final cardEdgeIssues = parsedCardEdge.issues
          .where((i) => i.code == 'edge_amount_line')
          .toList();
      expect(cardEdgeIssues, hasLength(1));
      expect(
        cardEdgeIssues.single.message,
        'Page 1: 2 line(s) outside the table carry amounts and were not read.',
      );
    });

    test('B-4: reads first amount/date on side-by-side summary lines, card Cr/Dr marker forms, and rejects stuck suffixes', () {
      final cardLayout = PdfLayout(
        statementType: StatementType.creditCard,
        unsignedAmountMeans: 'debit',
        columns: [
          LayoutColumn(field: LayoutField.date, left: 30, right: 100),
          LayoutColumn(field: LayoutField.narration, left: 105, right: 395),
          LayoutColumn(field: LayoutField.amount, left: 400, right: 500),
        ],
        summaryLabels: {
          'Previous Balance': 'openingBalance',
          'Total Amount Due': 'closingBalance',
          'Payment Due Date': 'dueDate',
        },
      );

      ExtractedDocument makeDoc(List<String> headerLines) => ExtractedDocument(
        sourceName: 'b4.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              for (var i = 0; i < headerLines.length; i++)
                _l([
                  for (final entry in headerLines[i].split(' ').asMap().entries)
                    _w(
                      entry.value,
                      40.0 + entry.key * 28,
                      40.0 + entry.key * 28 + 24,
                      20.0 + i * 16,
                      29.0 + i * 16,
                    ),
                ]),
              _l([
                _w('10/05/2025', 35, 90, 160, 169),
                _w('ONLINE STORE', 115, 210, 160, 169),
                _w('100.00', 410, 450, 160, 169),
              ]),
            ],
          ),
        ],
      );

      // Side-by-side amounts & dates where only the first label is configured.
      final sideBySide = parseWithLayout(
        makeDoc([
          'Total Amount Due Rs. 15,000.00 Minimum Amount Due Rs. 750.00',
          'Payment Due Date 20/06/2025 Statement Date 31/05/2025',
        ]),
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      expect(sideBySide.metadata.closingBalance, const Money(1500000));
      expect(sideBySide.cardDue?.totalDue, const Money(1500000));
      expect(sideBySide.cardDue?.dueDate, LocalDate(2025, 6, 20));
      expect(
        sideBySide.issues.where((i) => i.code == 'invalid_metadata'),
        isEmpty,
      );

      // Card marker forms before or after, any case: Cr, Cr., (Cr), Dr, Dr., (Dr).
      for (final crText in [
        'Previous Balance 500.00 (Cr)',
        'Previous Balance 500.00 Cr.',
        'Previous Balance Cr 500.00',
        'Previous Balance (cr) 500.00',
        'Previous Balance cr. Rs. 500.00',
        'Previous Balance Rs. 500.00 (CR)',
        'Previous Balance (Cr)Rs. 500.00',
      ]) {
        final parsed = parseWithLayout(
          makeDoc([crText]),
          cardLayout,
          parserId: 'pdf-layout/v1',
        );
        expect(
          parsed.metadata.openingBalance,
          const Money(-50000),
          reason: crText,
        );
      }

      for (final drText in [
        'Total Amount Due 500.00 Dr.',
        'Total Amount Due 500.00 (Dr)',
        'Total Amount Due Dr. 500.00',
        'Total Amount Due (dr) 500.00',
      ]) {
        final parsed = parseWithLayout(
          makeDoc([drText]),
          cardLayout,
          parserId: 'pdf-layout/v1',
        );
        expect(
          parsed.metadata.closingBalance,
          const Money(50000),
          reason: drText,
        );
      }

      // blockDrCrFallback must reject signed amounts combined with any marker form.
      for (final badSigned in [
        'Previous Balance -500.00 (Cr)',
        'Previous Balance -500.00 Cr.',
        'Previous Balance Cr. -500.00',
        'Previous Balance (Cr) -500.00',
        'Previous Balance (500.00) (Dr)',
      ]) {
        final parsed = parseWithLayout(
          makeDoc([badSigned]),
          cardLayout,
          parserId: 'pdf-layout/v1',
        );
        expect(parsed.metadata.openingBalance, isNull, reason: badSigned);
        expect(
          parsed.issues.any((i) => i.code == 'invalid_metadata' && i.blocking),
          isTrue,
          reason: badSigned,
        );
      }

      // Stuck suffix / invalid first digit token raises invalid_metadata (no silent skip).
      final stuckBank = parseWithLayout(
        makeDoc([
          'Opening Balance 500.00XYZ',
          'Closing Balance: Rs. 12,345.67',
        ]),
        _bankLayout(),
        parserId: 'pdf-layout/v1',
      );
      expect(stuckBank.metadata.openingBalance, isNull);
      expect(stuckBank.metadata.closingBalance, const Money(1234567));
      expect(
        stuckBank.issues.any(
          (i) =>
              i.code == 'invalid_metadata' &&
              i.blocking &&
              i.message.contains('openingBalance'),
        ),
        isTrue,
      );

      final noSkipAmount = parseWithLayout(
        makeDoc(['Opening Balance Rs. 500.00XYZ Other 900.00']),
        _bankLayout(),
        parserId: 'pdf-layout/v1',
      );
      expect(noSkipAmount.metadata.openingBalance, isNull);
      expect(
        noSkipAmount.issues.any((i) => i.code == 'invalid_metadata'),
        isTrue,
      );

      final noSkipDate = parseWithLayout(
        makeDoc(['Payment Due Date 31/02/2025 Statement Date 31/05/2025']),
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      expect(noSkipDate.cardDue?.dueDate, isNull);
      expect(
        noSkipDate.issues.any(
          (i) =>
              i.code == 'invalid_metadata' &&
              i.blocking &&
              i.message.contains('dueDate'),
        ),
        isTrue,
      );

      final noSkipCardAmount = parseWithLayout(
        makeDoc([
          'Total Amount Due Rs. 500.00XYZ Minimum Amount Due Rs. 750.00',
        ]),
        cardLayout,
        parserId: 'pdf-layout/v1',
      );
      expect(noSkipCardAmount.metadata.closingBalance, isNull);
      expect(
        noSkipCardAmount.issues.any(
          (i) =>
              i.code == 'invalid_metadata' &&
              i.blocking &&
              i.message.contains('closingBalance'),
        ),
        isTrue,
      );
    });

    test('B-8: dated OPENING BALANCE row with balance only reconciles and defaults to skipUser', () async {
      final page = <PdfText>[
        const PdfText('SAMPLE BANK SAVINGS ACCOUNT', 40, 30, size: 12),
        const PdfText('Statement From: 01/04/2025', 40, 52),
        const PdfText('Statement To: 30/04/2025', 260, 52),
        const PdfText('Opening Balance: Rs. 50,000.00', 40, 70),
        const PdfText('Date', 40, 100),
        const PdfText('Value Date', 104, 100),
        const PdfText('Description', 162, 100),
        const PdfText('Debit', 400, 100, alignRight: true),
        const PdfText('Credit', 485, 100, alignRight: true),
        const PdfText('Closing Balance', 570, 100, alignRight: true),
        // Dated balance-only row
        const PdfText('01/04/2025', 40, 122),
        const PdfText('OPENING BALANCE', 162, 122),
        const PdfText('50,000.00', 570, 122, alignRight: true),
        // Real debit row
        const PdfText('05/04/2025', 40, 144),
        const PdfText('05/04/2025', 104, 144),
        const PdfText('UPI/SUPERMARKET', 162, 144),
        const PdfText('1,500.00', 402, 144, alignRight: true),
        const PdfText('48,500.00', 570, 144, alignRight: true),
        const PdfText('Closing Balance: Rs. 48,500.00', 40, 180),
      ];

      final pdfBytes = await buildSyntheticPdf([page]);
      final doc = await extractor.extract(pdfBytes, sourceName: 'b8.pdf');
      final parsed = parseWithLayout(
        doc,
        _bankLayout(),
        parserId: 'pdf-layout/v1',
      );

      expect(parsed.rows, hasLength(2));
      final infoRow = parsed.rows[0];
      expect(infoRow.narration, 'OPENING BALANCE');
      expect(infoRow.amount, isNull);
      expect(infoRow.direction, isNull);
      expect(infoRow.runningBalance, const Money(5000000));
      expect(infoRow.issues, hasLength(1));
      expect(infoRow.issues.single.code, 'balance_only');
      expect(infoRow.issues.single.blocking, isFalse);
      expect(RowDecision.defaultFor(infoRow).action, RowAction.skipUser);
      expect(RowDecision.defaultFor(parsed.rows[1]).action, RowAction.create);

      final recon = reconcileStatement(parsed);
      expect(recon.status, ReconciliationStatus.reconciled);
      expect(recon.expectedClosing, const Money(4850000));
    });
  });

  group('layout_probe path guard and output privacy', () {
    test('allows only files under test/fixtures/private/ or outside repo', () {
      final tempDir = Directory.systemTemp.createTempSync(
        'layout_probe_guard_',
      );
      try {
        final repoRoot = p.join(tempDir.path, 'repo');
        final outsideDir = p.join(tempDir.path, 'outside');
        Directory(p.join(repoRoot, 'test', 'fixtures', 'private'))
            .createSync(recursive: true);
        Directory(p.join(repoRoot, 'test', 'fixtures', 'private_other'))
            .createSync(recursive: true);
        Directory(outsideDir).createSync(recursive: true);
        File(p.join(repoRoot, '.git')).writeAsStringSync('gitdir: /tmp/mock');

        expect(
          probe.findRepoRoot(p.join(repoRoot, 'lib')),
          p.normalize(repoRoot),
        );
        expect(
          probe.isAllowedProbePath(
            'test/fixtures/private/secret.pdf',
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isTrue,
        );
        expect(
          probe.isAllowedProbePath(
            p.join(outsideDir, 'real_statement.pdf'),
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isTrue,
        );

        // Must refuse repo paths outside test/fixtures/private/, prefix tricks, and traversal
        expect(
          probe.isAllowedProbePath(
            'test/fixtures/public.pdf',
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isFalse,
        );
        expect(
          probe.isAllowedProbePath(
            'test/fixtures/private_other/evil.pdf',
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isFalse,
        );
        expect(
          probe.isAllowedProbePath(
            'test/fixtures/private/../../lib/main.dart',
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isFalse,
        );
        expect(
          probe.isAllowedProbePath(
            'test/fixtures/private',
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isFalse,
        );
        expect(
          probe.isAllowedProbePath(
            repoRoot,
            repoRoot: repoRoot,
            workingDirectory: repoRoot,
          ),
          isFalse,
        );
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'formatLayoutProbeReport omits narrations, amounts, dates, and values',
      () {
        final statement = ParsedStatement(
          parserId: 'pdf-layout/v1',
          metadata: StatementMetadata(
            type: StatementType.creditCard,
            openingBalance: const Money(123456),
            closingBalance: const Money(234567),
            periodStart: LocalDate(2025, 5, 1),
            periodEnd: LocalDate(2025, 5, 31),
          ),
          cardDue: CardDueInfo(
            totalDue: const Money(234567),
            minimumDue: const Money(11728),
            dueDate: LocalDate(2025, 6, 18),
          ),
          rows: [
            ParsedRow(
              ordinal: 0,
              raw: const {'text': 'PRIVATE MERCHANT NAME 9999'},
              date: LocalDate(2025, 5, 12),
              narration: 'PRIVATE MERCHANT NAME 9999',
              reference: 'REF888777',
              amount: const Money(111111),
              direction: EntryDirection.debit,
            ),
          ],
          issues: const [
            ImportIssue(
              'empty_page',
              'Page 2 has no text lines.',
              blocking: false,
            ),
          ],
        );
        final reconciliation = reconcileStatement(statement);
        final report = probe.formatLayoutProbeReport(
          statement,
          reconciliation,
          pageCount: 2,
        );

        expect(report, contains('pages: 2'));
        expect(report, contains('rows: 1'));
        expect(report, contains('empty_page:1'));
        expect(report, contains('reconciliation: reconciled'));
        expect(report, contains('opening=yes closing=yes period=yes'));
        expect(report, contains('totalDue=yes minimumDue=yes dueDate=yes'));

        // Verify zero sensitive leakage
        for (final forbidden in [
          'PRIVATE',
          'MERCHANT',
          '9999',
          'REF888777',
          '1234',
          '2345',
          '1111',
          '2025-05',
          '2025-06',
        ]) {
          expect(report, isNot(contains(forbidden)));
        }
      },
    );
  });

  group('minus-style credit-card statement as positioned lines (D-056f)', () {
    // Synthetic: 12,000.00 + 4,499.00 debits - 5,250.00 credits = 11,249.00.
    PdfLayout layoutFor(StatementType type) => PdfLayout(
      statementType: type,
      unsignedAmountMeans: 'debit',
      columns: [
        LayoutColumn(field: LayoutField.date, left: 30, right: 100),
        LayoutColumn(field: LayoutField.narration, left: 105, right: 395),
        LayoutColumn(field: LayoutField.amount, left: 400, right: 500),
      ],
      summaryLabels: {
        'Statement From': 'periodStart',
        'Statement To': 'periodEnd',
        'Previous Balance': 'openingBalance',
        'Total Amount Due': 'closingBalance',
      },
    );
    ExtractedLine row(double top, String date, String text, String amount) =>
        _l([
          _w(date, 35, 90, top, top + 9),
          _w(text, 115, 330, top, top + 9),
          _w(amount, 410, 470, top, top + 9),
        ]);
    final doc = ExtractedDocument(
      sourceName: 'card_minus.pdf',
      pages: [
        ExtractedPage(
          pageNumber: 1,
          width: 595,
          height: 842,
          lines: [
            _l([_w('Statement From: 01/10/2026', 40, 220, 20, 29)]),
            _l([_w('Statement To: 31/10/2026', 40, 220, 35, 44)]),
            _l([_w('Previous Balance: Rs. 12,000.00', 40, 260, 50, 59)]),
            _l([_w('Total Amount Due: Rs. 11,249.00', 40, 260, 65, 74)]),
            row(100, '03/10/2026', 'AMAZON SELLER SERVICES', '2,499.00'),
            row(115, '07/10/2026', 'PAYMENT RECEIVED - THANK YOU', '-5,000.00'),
            row(130, '12/10/2026', 'SWIGGY BANGALORE', '1,200.00'),
            row(145, '15/10/2026', 'REFUND AMAZON', '(250.00)'),
            row(160, '21/10/2026', 'IRCTC NEW DELHI', '800.00'),
          ],
        ),
      ],
    );

    test('credit-card layout reads minus and parentheses as credits', () {
      final parsed = parseWithLayout(
        doc,
        layoutFor(StatementType.creditCard),
        parserId: 'pdf-layout/v1',
      );
      expect(parsed.rows, hasLength(5));
      expect(
        [for (final r in parsed.rows) r.direction],
        [
          EntryDirection.debit,
          EntryDirection.credit,
          EntryDirection.debit,
          EntryDirection.credit,
          EntryDirection.debit,
        ],
      );
      expect(parsed.rows[1].amount, const Money(500000));
      expect(parsed.rows[3].amount, const Money(25000));
      final recon = reconcileStatement(parsed);
      expect(recon.status, ReconciliationStatus.reconciled);
      expect(recon.expectedClosing, const Money(1124900));
    });

    test('the identical text on a bank layout stays debits', () {
      final parsed = parseWithLayout(
        doc,
        layoutFor(StatementType.bank),
        parserId: 'pdf-layout/v1',
      );
      expect(parsed.rows, hasLength(5));
      expect(parsed.rows[1].direction, EntryDirection.debit);
      expect(parsed.rows[3].direction, EntryDirection.debit);
      expect(parsed.rows[1].amount, const Money(500000));
      expect(parsed.rows[3].amount, const Money(25000));
    });
  });
}
