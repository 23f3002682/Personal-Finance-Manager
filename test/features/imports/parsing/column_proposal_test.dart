import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/parsing/column_proposal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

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

void main() {
  const extractor = PdfTextExtractor();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  group('proposeColumns', () {
    test('proposes expected left-to-right columns on a synthetic bank PDF', () async {
      final page = <PdfText>[
        const PdfText('SAMPLE BANK STATEMENT', 40, 24, size: 12),
        // Header row at index 1
        const PdfText('Txn Date', 40, 50),
        const PdfText('Particulars', 130, 50),
        const PdfText('Ref No', 290, 50),
        const PdfText('Debit', 405, 50, alignRight: true),
        const PdfText('Credit', 485, 50, alignRight: true),
        const PdfText('Balance', 565, 50, alignRight: true),
        // Data rows (right-aligned numbers extend left of headers)
        const PdfText('02/04/2025', 40, 72),
        const PdfText('UPI GROCERY SHOP', 130, 72),
        const PdfText('REF1001', 290, 72),
        const PdfText('1,250.50', 405, 72, alignRight: true),
        const PdfText('8,749.50', 565, 72, alignRight: true),
        const PdfText('05/04/2025', 40, 90),
        const PdfText('NEFT SALARY CREDIT', 130, 90),
        const PdfText('REF1002', 290, 90),
        const PdfText('50,000.00', 485, 90, alignRight: true),
        const PdfText('58,749.50', 565, 90, alignRight: true),
        // Wide footer line without leading date must be ignored
        const PdfText(
          'Generated automatically across entire page width note',
          40,
          780,
        ),
      ];

      final pdfBytes = await buildSyntheticPdf([page]);
      final doc = await extractor.extract(
        pdfBytes,
        sourceName: 'bank_prop.pdf',
      );
      final headerIndex = doc.pages.single.lines.indexWhere(
        (line) => line.text.contains('Txn Date'),
      );
      expect(headerIndex, greaterThanOrEqualTo(0));

      final proposed = proposeColumns(
        doc,
        pageNumber: 1,
        headerLineIndex: headerIndex,
      );

      expect(proposed.map((c) => c.field).toList(), [
        LayoutField.date,
        LayoutField.narration,
        LayoutField.reference,
        LayoutField.debit,
        LayoutField.credit,
        LayoutField.balance,
      ]);
      for (var i = 1; i < proposed.length; i++) {
        expect(proposed[i].left, greaterThanOrEqualTo(proposed[i - 1].right));
      }
      // Verify the right-aligned credit column expanded to include "50,000.00".
      final creditCol = proposed[4];
      expect(creditCol.right - creditCol.left, greaterThan(30));
    });

    test('uses longest phrase first, marks duplicates/unknowns as ignore, and obeys < 2pt merge threshold', () {
      final doc = ExtractedDocument(
        sourceName: 'rules.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 595,
            height: 842,
            lines: [
              _l([
                _w('Txn', 20, 35, 40, 49),
                _w(
                  'Date',
                  36.5,
                  58,
                  40,
                  49,
                ), // gap 1.5pt < 2.0 -> merges with 'Txn' => 'Txn Date' -> date
                _w('Value', 90, 114, 40, 49),
                _w('Date', 115.5, 136, 40, 49), // gap 1.5pt < 2.0 -> 'Value Date' (longest phrase) -> ignore!
                _w('Date', 138.0, 160, 40, 49), // gap EXACT 2.0pt >= 2.0 -> separate col; duplicate date -> ignore!
                _w('Description', 200, 260, 40, 49),
                _w('CustomCol', 300, 355, 40, 49), // unknown -> ignore
                _w('Debit', 400, 430, 40, 49),
                _w('Balance', 480, 520, 40, 49),
              ]),
              _l([
                _w('01/04/2025', 20, 58, 60, 69),
                _w('01/04/2025', 90, 136, 60, 69),
                _w('01/04/2025', 138, 160, 60, 69),
                _w('PURCHASE', 200, 250, 60, 69),
                _w('TAG', 300, 325, 60, 69),
                _w('100.00', 400, 430, 60, 69),
                _w('900.00', 480, 520, 60, 69),
              ]),
            ],
          ),
        ],
      );

      final proposed = proposeColumns(doc, pageNumber: 1, headerLineIndex: 0);
      expect(proposed.map((c) => c.field).toList(), [
        LayoutField.date,
        LayoutField.ignore, // Value Date
        LayoutField.ignore, // Duplicate Date
        LayoutField.narration,
        LayoutField.ignore, // CustomCol
        LayoutField.debit,
        LayoutField.balance,
      ]);

      // Value Date ends at 136 -> +1 = 137; Duplicate Date starts at 138 -> -1 = 137 (no overlap)
      expect(proposed[1].right, 137.0);
      expect(proposed[2].left, 137.0);
      for (var i = 1; i < proposed.length; i++) {
        expect(proposed[i].left, greaterThanOrEqualTo(proposed[i - 1].right));
      }
    });

    test('returns empty list without throwing on empty pages and odd inputs', () {
      final emptyDoc = ExtractedDocument(sourceName: 'empty.pdf', pages: []);
      expect(
        proposeColumns(emptyDoc, pageNumber: 1, headerLineIndex: 0),
        isEmpty,
      );

      final emptyPageDoc = ExtractedDocument(
        sourceName: 'empty_page.pdf',
        pages: [
          ExtractedPage(pageNumber: 1, width: 595, height: 842, lines: []),
        ],
      );
      expect(
        proposeColumns(emptyPageDoc, pageNumber: 1, headerLineIndex: 0),
        isEmpty,
      );
      expect(
        proposeColumns(emptyPageDoc, pageNumber: 9, headerLineIndex: 0),
        isEmpty,
      );

      final edgeCoordDoc = ExtractedDocument(
        sourceName: 'edge_bounds.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 14400,
            height: 842,
            lines: [
              _l([
                _w('Date', 0, 10, 10, 19),
                _w('MarginNote', 14380, 14400, 10, 19),
              ]),
              _l([
                _w('01-04-2025', 0, 40, 30, 39),
                _w('RightEdge', 14380, 14400, 30, 39),
              ]),
            ],
          ),
        ],
      );
      expect(
        proposeColumns(edgeCoordDoc, pageNumber: 1, headerLineIndex: -1),
        isEmpty,
      );
      expect(
        proposeColumns(edgeCoordDoc, pageNumber: 1, headerLineIndex: 5),
        isEmpty,
      );
      final edgeCols = proposeColumns(
        edgeCoordDoc,
        pageNumber: 1,
        headerLineIndex: 0,
      );
      expect(edgeCols, hasLength(2));
      expect(edgeCols.first.left, 0.0);
      expect(edgeCols.first.field, LayoutField.date);
      expect(edgeCols.last.right, 14400.0);
      expect(edgeCols.last.field, LayoutField.ignore);

      // Header on last line (no trailing date rows) proposes from header alone.
      expect(
        proposeColumns(edgeCoordDoc, pageNumber: 1, headerLineIndex: 1),
        isNotEmpty,
      );
    });
  });

  group('previewCells', () {
    test('assigns words including boundaries, joins cell words, drops outside words, and handles empty columns', () {
      final columns = [
        LayoutColumn(field: LayoutField.date, left: 40, right: 100),
        LayoutColumn(field: LayoutField.narration, left: 110, right: 260),
        LayoutColumn(field: LayoutField.reference, left: 270, right: 330),
        LayoutColumn(field: LayoutField.debit, left: 340, right: 400),
      ];
      final lines = [
        // Boundary centerX == 40.0 and centerX == 100.0, multi-word narration,
        // empty reference column, debit within 3pt tolerance (centerX = 338.0),
        // and stray word outside all columns (centerX = 460.0).
        _l([
          _w('01/04/2026', 35, 45, 10, 20), // centerX = 40.0
          _w('UPI', 110, 130, 10, 20),
          _w('SHOP', 135, 165, 10, 20),
          _w('100.00', 330, 346, 10, 20), // centerX = 338.0 (within 3pt of 340)
          _w('STRAY', 450, 470, 10, 20), // centerX = 460.0 (dropped)
        ]),
        // Line whose only word falls outside all columns -> empty cell strings.
        _l([_w('FOOTER', 450, 490, 30, 40)]),
      ];

      expect(previewCells(lines, columns), [
        ['01/04/2026', 'UPI SHOP', '', '100.00'],
        ['', '', '', ''],
      ]);

      expect(previewCells(lines, const []), [const [], const []]);
      expect(previewCells(const [], columns), isEmpty);
    });

    test('limits output to maxLines (default 8)', () {
      final columns = [
        LayoutColumn(field: LayoutField.date, left: 10, right: 60),
      ];
      final lines = [
        for (var i = 0; i < 12; i++)
          _l([_w('0${(i % 9) + 1}/04/2026', 15, 55, i * 15.0, i * 15.0 + 10)]),
      ];

      expect(previewCells(lines, columns), hasLength(8));
      expect(previewCells(lines, columns, maxLines: 3), hasLength(3));
      expect(previewCells(lines, columns, maxLines: 0), isEmpty);
    });
  });
}
