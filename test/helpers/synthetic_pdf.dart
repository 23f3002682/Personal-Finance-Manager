// Builds small synthetic PDFs for tests. Content is invented; no real data.
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Text placed at absolute coordinates (points, top-left origin).
class PdfText {
  const PdfText(
    this.text,
    this.x,
    this.y, {
    this.size = 9,
    this.alignRight = false,
  });
  final String text;
  final double x;
  final double y;
  final double size;
  final bool alignRight;
}

/// Builds an A4 PDF; each entry of [pages] is the text placed on one page.
Future<Uint8List> buildSyntheticPdf(List<List<PdfText>> pages) async {
  final doc = pw.Document();
  for (final page in pages) {
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.zero,
        build: (context) => pw.Stack(
          children: [
            for (final t in page)
              t.alignRight
                  ? pw.Positioned(
                      right: PdfPageFormat.a4.width - t.x,
                      top: t.y,
                      child: pw.Text(
                        t.text,
                        style: pw.TextStyle(fontSize: t.size),
                      ),
                    )
                  : pw.Positioned(
                      left: t.x,
                      top: t.y,
                      child: pw.Text(
                        t.text,
                        style: pw.TextStyle(fontSize: t.size),
                      ),
                    ),
          ],
        ),
      ),
    );
  }
  return doc.save();
}

/// Column x-positions used by the synthetic bank statement.
class SyntheticColumns {
  static const double date = 40;
  static const double description = 110;
  static const double reference = 300;
  static const double debit = 385;
  static const double credit = 445;
  static const double balance = 505;
}

/// One row of the synthetic bank statement.
class SyntheticRow {
  const SyntheticRow(
    this.date,
    this.description, {
    this.reference = '',
    this.debit = '',
    this.credit = '',
    this.balance = '',
  });
  final String date;
  final String description;
  final String reference;
  final String debit;
  final String credit;
  final String balance;
}

/// A generic bank-statement-like PDF (invented content) with a header,
/// column titles and [rows] split over pages of [rowsPerPage].
Future<Uint8List> buildSyntheticBankStatement(
  List<SyntheticRow> rows, {
  int rowsPerPage = 30,
}) {
  final pages = <List<PdfText>>[];
  for (var start = 0; start < rows.length || start == 0; start += rowsPerPage) {
    final chunk = rows.skip(start).take(rowsPerPage).toList();
    final items = <PdfText>[
      const PdfText('SAMPLE BANK LIMITED', 40, 30, size: 12),
      const PdfText('Account Statement XXXXXX1234', 40, 50),
      const PdfText('Date', SyntheticColumns.date, 90),
      const PdfText('Description', SyntheticColumns.description, 90),
      const PdfText('Ref No', SyntheticColumns.reference, 90),
      const PdfText('Debit', SyntheticColumns.debit, 90),
      const PdfText('Credit', SyntheticColumns.credit, 90),
      const PdfText('Balance', SyntheticColumns.balance, 90),
    ];
    var y = 110.0;
    for (final row in chunk) {
      items.add(PdfText(row.date, SyntheticColumns.date, y));
      items.add(PdfText(row.description, SyntheticColumns.description, y));
      if (row.reference.isNotEmpty) {
        items.add(PdfText(row.reference, SyntheticColumns.reference, y));
      }
      if (row.debit.isNotEmpty) {
        items.add(PdfText(row.debit, SyntheticColumns.debit, y));
      }
      if (row.credit.isNotEmpty) {
        items.add(PdfText(row.credit, SyntheticColumns.credit, y));
      }
      if (row.balance.isNotEmpty) {
        items.add(PdfText(row.balance, SyntheticColumns.balance, y));
      }
      y += 16;
    }
    pages.add(items);
    if (rows.isEmpty) break;
  }
  return buildSyntheticPdf(pages);
}

/// The rows of the canonical synthetic statement used across tests.
const List<SyntheticRow> kSyntheticRows = [
  SyntheticRow('01/04/2025', 'OPENING-CHECK', balance: '10,000.00'),
  SyntheticRow(
    '02/04/2025',
    'UPI/DR/500000000001/GROCERY MART',
    reference: 'UPI500000000001',
    debit: '1,250.50',
    balance: '8,749.50',
  ),
  SyntheticRow(
    '05/04/2025',
    'SALARY CREDIT SAMPLE CO',
    reference: 'NEFT0001',
    credit: '50,000.00',
    balance: '58,749.50',
  ),
  SyntheticRow(
    '09/04/2025',
    'ATM WDL SAMPLE ATM',
    reference: 'ATM0001',
    debit: '5,000.00',
    balance: '53,749.50',
  ),
];
