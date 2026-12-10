// Invented data only. Expected financial values are hand-authored below, not
// derived from the parser under test. Run from the project root with Dart.
import 'dart:convert';
import 'dart:io';

import '../test/helpers/synthetic_pdf.dart';

List<PdfText> header() => const [
  PdfText('SYNTHETIC GENERIC BANK - NOT SBI', 40, 30),
  PdfText('Date', 40, 90),
  PdfText('Description', 110, 90),
  PdfText('Ref No', 300, 90),
  PdfText('Debit', 385, 90),
  PdfText('Credit', 445, 90),
  PdfText('Balance', 505, 90),
];

Map<String, Object?> expectedRow(
  int ordinal,
  String? date,
  String narration,
  int? amount,
  String? direction, {
  String? reference,
  int? balance,
  required int page,
  List<String> issueCodes = const [],
}) => {
  'ordinal': ordinal,
  'date': date,
  'narration': narration,
  'amount': amount,
  'direction': direction,
  'reference': reference,
  'runningBalance': balance,
  'sourcePage': page,
  'issueCodes': issueCodes,
};

Map<String, Object?> expected(
  List<Map<String, Object?>> rows, {
  int? opening,
  int? closing,
  int? debit,
  int? credit,
  List<String> issueCodes = const [],
  bool selectable = true,
}) => {
  'parserId': 'generic-table/v1',
  'selectableWithAllowGeneric': selectable,
  'metadata': {
    'type': 'bank',
    'openingBalance': opening,
    'closingBalance': closing,
    'totalDebits': debit,
    'totalCredits': credit,
    'periodStart': null,
    'periodEnd': null,
  },
  'rows': rows,
  'issueCodes': issueCodes,
};

Future<void> main() async {
  const directory = 'test/fixtures/statements';
  if (!Directory(directory).existsSync()) {
    throw StateError(
      'Run from the project root; the fixture directory must exist.',
    );
  }
  Future<void> save(
    String name,
    List<List<PdfText>> pages,
    Map<String, Object?> expectation,
  ) async {
    await File('$directory/$name.pdf')
        .writeAsBytes(await buildSyntheticPdf(pages));
    await File('$directory/$name.expected.json').writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(expectation)}\n',
    );
  }

  await save(
    'generic_multipage',
    [
      [
        ...header(),
        const PdfText('Opening Balance', 110, 110),
        const PdfText('1,000.00', 505, 110),
        const PdfText('01/04/2025', 40, 130),
        const PdfText('INVENTED SHOP', 110, 130),
        const PdfText('0001', 300, 130),
        const PdfText('100.00', 385, 130),
        const PdfText('900.00', 505, 130),
        const PdfText('LOCAL STORE', 110, 145),
        const PdfText('Page 1 of 2', 40, 800),
      ],
      [
        ...header(),
        const PdfText('COUNTER', 110, 110),
        const PdfText('02/04/2025', 40, 130),
        const PdfText('INVENTED SALARY', 110, 130),
        const PdfText('0002', 300, 130),
        const PdfText('500.00', 445, 130),
        const PdfText('1,400.00', 505, 130),
        const PdfText('Closing Balance', 110, 150),
        const PdfText('1,400.00', 505, 150),
        const PdfText('Totals', 110, 170),
        const PdfText('100.00', 385, 170),
        const PdfText('500.00', 445, 170),
        const PdfText('Page 2 of 2', 40, 800),
      ],
    ],
    expected(
      [
        expectedRow(
          0,
          '2025-04-01',
          'INVENTED SHOP LOCAL STORE COUNTER',
          10000,
          'debit',
          reference: '0001',
          balance: 90000,
          page: 1,
        ),
        expectedRow(
          1,
          '2025-04-02',
          'INVENTED SALARY',
          50000,
          'credit',
          reference: '0002',
          balance: 140000,
          page: 2,
        ),
      ],
      opening: 100000,
      closing: 140000,
      debit: 10000,
      credit: 50000,
    ),
  );

  await save(
    'invalid_rows',
    [
      [
        ...header(),
        const PdfText('31/02/2025', 40, 110),
        const PdfText('INVALID DATE', 110, 110),
        const PdfText('100.00', 385, 110),
        const PdfText('02/04/2025', 40, 130),
        const PdfText('BOTH AMOUNTS', 110, 130),
        const PdfText('100.00', 385, 130),
        const PdfText('50.00', 445, 130),
        const PdfText('03/04/2025', 40, 150),
        const PdfText('BALANCE ONLY', 110, 150),
        const PdfText('900.00', 505, 150),
      ],
    ],
    expected([
      expectedRow(
        0,
        null,
        'INVALID DATE',
        10000,
        'debit',
        page: 1,
        issueCodes: ['invalid_date'],
      ),
      expectedRow(
        1,
        '2025-04-02',
        'BOTH AMOUNTS',
        null,
        null,
        page: 1,
        issueCodes: ['invalid_amount'],
      ),
      expectedRow(
        2,
        '2025-04-03',
        'BALANCE ONLY',
        null,
        null,
        balance: 90000,
        page: 1,
        issueCodes: ['invalid_amount'],
      ),
    ]),
  );
  await save(
    'unknown_format',
    [
      [const PdfText('INVENTED LETTER - THIS IS NOT A STATEMENT', 40, 40)],
    ],
    expected([], selectable: false, issueCodes: ['unknown_format', 'no_rows']),
  );
  await save('no_text_layer', [
    [],
  ], expected([], selectable: false, issueCodes: ['unsupported_scan']));
  stdout.writeln(
    'Wrote four invented PDF + expected JSON pairs. No provider is verified.',
  );
}
