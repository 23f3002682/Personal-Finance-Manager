import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/sheet_readers.dart';
import 'package:expense_manager/features/imports/domain/csv_mapping.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/header_vocabulary.dart';
import 'package:expense_manager/features/imports/parsing/mapped_sheet_parser.dart';
import 'package:expense_manager/features/imports/parsing/sheet_table.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _buildStyleCXlsx() {
  const stylesXml =
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<cellXfs count="2">'
      '<xf numFmtId="0"/>'
      '<xf numFmtId="22"/>'
      '</cellXfs>'
      '</styleSheet>';

  const rows = [
    ['Statement From:', '01/04/2025 00:00'],
    ['To', '30/04/2025 23:59'],
    ['Opening Balance', '40000.00'],
    ['Closing Balance', '52250.00'],
    ['Tran Date', 'Particulars', 'Amount', 'Cr/Dr', 'Balance'],
    ['01/04/2025 09:15:10', 'MORNING BAKERY', '245.50', 'DR', '39754.50'],
    ['04/04/2025 14:20', 'FREELANCE DESIGN DEMO', '22500.00', 'CR', '62254.50'],
    // 45754.375 = 2025-04-07 09:00 via Excel serial date style s="1"
    [45754.375, 'METRO RAIL PASS', 600, 'DR', 61654.5],
    ['10/04/2025 19:45:00', 'DEMO SUPERMARKET', '3,120.75', 'DR', '58,533.75'],
    ['14/04/2025 11:05', 'TELECOM RECHARGE', '799.00', 'DR', '57,734.75'],
    ['18/04/2025 16:30:12', 'INSURANCE PREMIUM DEMO', '4500', 'DR', '53234.75'],
    ['21/04/2025 08:50', 'MERCHANT CASHBACK', '250.50', 'CR', '53485.25'],
    ['25/04/2025 20:10:05', 'DINER INVENTED', '886.00', 'DR', '52599.25'],
    ['29/04/2025 12:00', 'BOOKSTORE DEMO', '349.25', 'DR', '52250.00'],
  ];

  String cellXml(int rowIndex, int colIndex, Object value) {
    final ref = '${String.fromCharCode(65 + colIndex)}${rowIndex + 1}';
    if (rowIndex == 7 && colIndex == 0) {
      return '<c r="$ref" s="1"><v>$value</v></c>';
    }
    if (value is num) {
      return '<c r="$ref"><v>$value</v></c>';
    }
    return '<c r="$ref" t="inlineStr"><is><t>$value</t></is></c>';
  }

  final sheetRows = [
    for (var r = 0; r < rows.length; r++)
      '<row r="${r + 1}">${[for (var c = 0; c < rows[r].length; c++) cellXml(r, c, rows[r][c])].join()}</row>',
  ].join();

  final entries = <String, String>{
    'xl/workbook.xml':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<workbookPr/><sheets><sheet name="Statement" sheetId="1" r:id="rId1"/></sheets>'
        '</workbook>',
    'xl/_rels/workbook.xml.rels':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
        'Target="worksheets/sheet1.xml"/>'
        '</Relationships>',
    'xl/styles.xml': stylesXml,
    'xl/worksheets/sheet1.xml':
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetData>$sheetRows</sheetData>'
        '</worksheet>',
  };

  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  group('synthetic bank fixtures end-to-end', () {
    test(
      'bank_style_a.csv parses with labels and reconciles with zero issues',
      () {
        final bytes = File('test/fixtures/synthetic/bank_style_a.csv')
            .readAsBytesSync();
        final table = readDelimitedText(bytes);
        final suggested = suggestMapping(table);
        expect(suggested, isNotNull);
        expect(suggested!.dateColumn, 'Date');
        expect(suggested.narrationColumn, 'Narration');
        expect(suggested.referenceColumn, 'Chq./Ref.No.');
        expect(suggested.debitColumn, 'Withdrawal Amt.');
        expect(suggested.creditColumn, 'Deposit Amt.');
        expect(suggested.balanceColumn, 'Closing Balance');

        final mapping = CsvMapping(
          dateColumn: suggested.dateColumn,
          narrationColumn: suggested.narrationColumn,
          debitColumn: suggested.debitColumn,
          creditColumn: suggested.creditColumn,
          referenceColumn: suggested.referenceColumn,
          balanceColumn: suggested.balanceColumn,
          metadataLabels: const {
            'Statement From': 'periodStart',
            'Statement To': 'periodEnd',
            'Opening Balance': 'openingBalance',
            'Closing Balance': 'closingBalance',
          },
        );

        final statement = parseMappedSheet(
          table,
          mapping,
          statementType: StatementType.bank,
          parserId: 'sheet-mapped/v1',
        );
        expect(statement.rows, hasLength(9));
        expect(statement.issues, isEmpty);
        expect(statement.metadata.openingBalance, const Money(2500000));
        expect(statement.metadata.closingBalance, const Money(6205050));
        expect(statement.metadata.periodStart, LocalDate(2025, 4, 1));
        expect(statement.metadata.periodEnd, LocalDate(2025, 4, 30));
        expect(statement.rows.first.reference, '00001001');
        expect(statement.rows.first.raw['sheet:Value Dt'], '01/04/2025');
        expect(statement.rows.first.sourcePage, isNull);
        expect(statement.rows.first.sourceLine, 7);

        final result = reconcileStatement(statement);
        expect(result.status, ReconciliationStatus.reconciled);
        expect(result.issues, isEmpty);
        expect(result.expectedClosing, const Money(6205050));
      },
    );

    test(
      'bank_style_b.csv parses newestFirst, derives metadata and reconciles',
      () {
        final bytes = File('test/fixtures/synthetic/bank_style_b.csv')
            .readAsBytesSync();
        final table = readDelimitedText(bytes);
        final suggested = suggestMapping(table);
        expect(suggested, isNotNull);
        expect(suggested!.dateColumn, 'Txn Date');
        expect(suggested.narrationColumn, 'Description');
        expect(suggested.referenceColumn, 'Ref No./Cheque No.');
        expect(suggested.debitColumn, 'Debit');
        expect(suggested.creditColumn, 'Credit');
        expect(suggested.balanceColumn, 'Balance');

        final mapping = CsvMapping(
          dateColumn: suggested.dateColumn,
          narrationColumn: suggested.narrationColumn,
          debitColumn: suggested.debitColumn,
          creditColumn: suggested.creditColumn,
          referenceColumn: suggested.referenceColumn,
          balanceColumn: suggested.balanceColumn,
          newestFirst: true,
        );

        final statement = parseMappedSheet(
          table,
          mapping,
          statementType: StatementType.bank,
          parserId: 'sheet-mapped/v1',
        );
        expect(statement.rows, hasLength(9));
        expect(statement.rows.first.date, LocalDate(2025, 4, 2));
        expect(statement.rows.last.date, LocalDate(2025, 4, 28));
        expect(statement.rows.first.sourceLine, 10);
        expect(statement.rows.last.sourceLine, 2);
        expect(statement.metadata.openingBalance, const Money(1000000));
        expect(statement.metadata.closingBalance, const Money(1837050));
        expect(statement.metadata.periodStart, LocalDate(2025, 4, 2));
        expect(statement.metadata.periodEnd, LocalDate(2025, 4, 28));
        expect(
          statement.issues.map((i) => i.code),
          unorderedEquals([
            'derived_openingBalance',
            'derived_closingBalance',
            'derived_periodStart',
            'derived_periodEnd',
          ]),
        );
        expect(statement.issues.every((i) => !i.blocking), isTrue);

        final result = reconcileStatement(statement);
        expect(result.status, ReconciliationStatus.reconciled);
        expect(result.issues, hasLength(4));
        expect(
          result.issues.every((i) => i.code.startsWith('derived_')),
          isTrue,
        );
        expect(result.issues.every((i) => !i.blocking), isTrue);
      },
    );

    test('bank_style_c.xlsx parses dates with time, labels above header and reconciles', () {
      final table = readXlsx(_buildStyleCXlsx());
      final suggested = suggestMapping(table);
      expect(suggested, isNotNull);
      expect(suggested!.dateColumn, 'Tran Date');
      expect(suggested.narrationColumn, 'Particulars');
      expect(suggested.amountColumn, 'Amount');
      expect(suggested.directionColumn, 'Cr/Dr');
      expect(suggested.balanceColumn, 'Balance');

      final mapping = CsvMapping(
        dateColumn: suggested.dateColumn,
        narrationColumn: suggested.narrationColumn,
        amountColumn: suggested.amountColumn,
        directionColumn: suggested.directionColumn,
        balanceColumn: suggested.balanceColumn,
        dateHasTime: true,
        metadataLabels: const {
          'Statement From': 'periodStart',
          'To': 'periodEnd',
          'Opening Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
        },
      );

      final statement = parseMappedSheet(
        table,
        mapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(statement.rows, hasLength(9));
      expect(statement.issues, isEmpty);
      expect(statement.rows[2].date, LocalDate(2025, 4, 7));
      expect(statement.metadata.openingBalance, const Money(4000000));
      expect(statement.metadata.closingBalance, const Money(5225000));
      expect(statement.metadata.periodStart, LocalDate(2025, 4, 1));
      expect(statement.metadata.periodEnd, LocalDate(2025, 4, 30));

      final result = reconcileStatement(statement);
      expect(result.status, ReconciliationStatus.reconciled);
      expect(result.issues, isEmpty);
    });
  });

  group('parseMappedSheet header, rows and raw evidence', () {
    const basicMapping = CsvMapping(
      dateColumn: 'Date',
      narrationColumn: 'Narration',
      amountColumn: 'Amount',
      unsignedAmountMeans: 'debit',
    );

    test(
      'emits header_not_found when required columns are missing or past row 50',
      () {
        final missing = SheetTable([
          ['Date', 'Narration'],
          ['01/04/2025', 'Coffee'],
        ]);
        final missingResult = parseMappedSheet(
          missing,
          basicMapping,
          statementType: StatementType.bank,
          parserId: 'sheet-mapped/v1',
        );
        expect(missingResult.rows, isEmpty);
        expect(missingResult.issues.single.code, 'header_not_found');
        expect(missingResult.issues.single.blocking, isTrue);

        final tooDeep = SheetTable([
          for (var i = 0; i < 50; i++) ['Meta $i'],
          ['Date', 'Narration', 'Amount'],
          ['01/04/2025', 'Coffee', '100'],
        ]);
        expect(
          parseMappedSheet(
            tooDeep,
            basicMapping,
            statementType: StatementType.bank,
            parserId: 'sheet-mapped/v1',
          ).issues.single.code,
          'header_not_found',
        );
      },
    );

    test('emits ambiguous_header when a mapped column appears twice', () {
      final table = SheetTable([
        ['Date', 'Narration', 'Amount', 'Amount'],
        ['01/04/2025', 'Coffee', '100', '200'],
      ]);
      final result = parseMappedSheet(
        table,
        basicMapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(result.rows, isEmpty);
      expect(result.issues.single.code, 'ambiguous_header');
      expect(result.issues.single.blocking, isTrue);
    });

    test('allows blank and duplicate unmapped headers, handles extra_cells and padding', () {
      final table = SheetTable([
        ['Date', 'Narration', 'Amount', '', 'Note', 'Note'],
        ['01/04/2025', 'Coffee', '100', 'k1', 'n1', 'n2', 'extra', ''],
        ['02/04/2025', 'Tea'],
      ]);
      final result = parseMappedSheet(
        table,
        basicMapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(result.rows, hasLength(2));
      expect(result.issues, isEmpty);

      final first = result.rows[0];
      expect(first.isValid, isTrue);
      expect(first.sourceLine, 2);
      expect(first.sourcePage, isNull);
      expect(first.raw, {
        'sheet:Date': '01/04/2025',
        'sheet:Narration': 'Coffee',
        'sheet:Amount': '100',
        'sheet:#3': 'k1',
        'sheet:#4': 'n1',
        'sheet:#5': 'n2',
        'sheet:#6': 'extra',
        'date': '01/04/2025',
        'narration': 'Coffee',
        'amount': '100',
      });
      expect(first.issues.single.code, 'extra_cells');
      expect(first.issues.single.blocking, isFalse);
      expect(first.issues.single.rowOrdinal, 0);

      final second = result.rows[1];
      expect(second.raw['sheet:#3'], '');
      expect(second.raw['sheet:#4'], '');
      expect(second.raw['sheet:#5'], '');
      expect(second.raw['amount'], '');
      expect(second.issues.any((i) => i.code == 'extra_cells'), isFalse);
      expect(second.issues.single.code, 'invalid_amount');
    });

    test('emits invalid non-empty row inside table, skips fully empty rows and ignores footer', () {
      final table = SheetTable([
        ['Account', 'XXXX1234'],
        ['Date', 'Narration', 'Amount'],
        ['01/04/2025', 'Valid First', '100'],
        ['', '', ''],
        ['not-a-date', 'Corrupted Middle Row', '200'],
        ['03/04/2025', 'Valid Last', '300'],
        ['Total disclaimer line', 'Not a transaction'],
        ['Closing Note', '1234'],
      ]);
      final result = parseMappedSheet(
        table,
        basicMapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(result.rows, hasLength(3));
      expect(result.rows[0].isValid, isTrue);
      expect(result.rows[1].isValid, isFalse);
      expect(result.rows[1].narration, 'Corrupted Middle Row');
      expect(result.rows[1].issues.single.code, 'invalid_date');
      expect(result.rows[1].issues.single.blocking, isTrue);
      expect(result.rows[2].isValid, isTrue);
    });

    test('no_rows emitted when header found without transaction rows; empty_statement reconciles when balanced', () {
      final table = SheetTable([
        ['Statement From', '01/04/2025'],
        ['Statement To', '30/04/2025'],
        ['Date', 'Narration', 'Amount'],
        ['Opening Balance', '1,000.00'],
        ['Closing Balance', '1,000.00'],
      ]);
      final statement = parseMappedSheet(
        table,
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          amountColumn: 'Amount',
          metadataLabels: {
            'Statement From': 'periodStart',
            'Statement To': 'periodEnd',
            'Opening Balance': 'openingBalance',
            'Closing Balance': 'closingBalance',
          },
        ),
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(statement.rows, isEmpty);
      expect(statement.issues.single.code, 'no_rows');
      expect(statement.issues.single.blocking, isTrue);

      final reconciled = reconcileStatement(statement);
      expect(reconciled.status, ReconciliationStatus.reconciled);
      expect(reconciled.issues.single.code, 'empty_statement');
    });

    test('requires both debitColumn and creditColumn and validates mapping options', () {
      final table = SheetTable([
        ['Date', 'Narration', 'Debit'],
        ['01/04/2025', 'Tea', '50'],
      ]);
      for (final bad in [
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          debitColumn: 'Debit',
        ),
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
          unsignedAmountMeans: 'debit',
        ),
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Date',
          amountColumn: 'Amount',
        ),
      ]) {
        final result = parseMappedSheet(
          table,
          bad,
          statementType: StatementType.bank,
          parserId: 'sheet-mapped/v1',
        );
        expect(result.rows, isEmpty);
        expect(result.issues.single.code, 'invalid_mapping');
      }
    });

    test('does not emit parser-level date_order; reconcileStatement decides warning vs mismatch', () {
      const mapping = CsvMapping(
        dateColumn: 'Date',
        narrationColumn: 'Narration',
        amountColumn: 'Amount',
        balanceColumn: 'Balance',
        unsignedAmountMeans: 'debit',
        metadataLabels: {
          'Statement From': 'periodStart',
          'Statement To': 'periodEnd',
          'Opening Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
        },
      );
      final validChain = SheetTable([
        ['Statement From: 01/04/2025'],
        ['Statement To: 30/04/2025'],
        ['Opening Balance: 1000.00'],
        ['Closing Balance: 700.00'],
        ['Date', 'Narration', 'Amount', 'Balance'],
        ['03/04/2025', 'Later Date First', '100', '900'],
        ['01/04/2025', 'Earlier Date Second', '200', '700'],
      ]);
      final parsedOk = parseMappedSheet(
        validChain,
        mapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(parsedOk.issues.any((i) => i.code == 'date_order'), isFalse);
      final recOk = reconcileStatement(parsedOk);
      expect(recOk.status, ReconciliationStatus.reconciled);
      final warn = recOk.issues.singleWhere((i) => i.code == 'date_order');
      expect(warn.blocking, isFalse);

      final brokenChain = SheetTable([
        ['Statement From: 01/04/2025'],
        ['Statement To: 30/04/2025'],
        ['Opening Balance: 1000.00'],
        ['Closing Balance: 701.00'],
        ['Date', 'Narration', 'Amount', 'Balance'],
        ['03/04/2025', 'Later Date First', '100', '900'],
        ['01/04/2025', 'Earlier Date Second', '200', '700'],
      ]);
      final parsedBad = parseMappedSheet(
        brokenChain,
        mapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(parsedBad.issues.any((i) => i.code == 'date_order'), isFalse);
      final recBad = reconcileStatement(parsedBad);
      expect(recBad.status, ReconciliationStatus.mismatch);
      expect(
        recBad.issues.singleWhere((i) => i.code == 'date_order').blocking,
        isTrue,
      );
    });
  });

  group('metadata priority, conflicts and derivation (D-039)', () {
    const labelMapping = CsvMapping(
      dateColumn: 'Date',
      narrationColumn: 'Narration',
      amountColumn: 'Amount',
      balanceColumn: 'Balance',
      unsignedAmountMeans: 'debit',
      metadataLabels: {
        'Opening Balance': 'openingBalance',
        'Closing Balance': 'closingBalance',
        'Statement From': 'periodStart',
        'Statement To': 'periodEnd',
        'Total Debits': 'totalDebits',
        'Total Credits': 'totalCredits',
      },
    );

    test('returns identical explicit instance when type matches and nothing added/derived', () {
      const explicit = StatementMetadata(
        type: StatementType.bank,
        openingBalance: Money(10000),
        closingBalance: Money(5000),
      );
      final table = SheetTable([
        ['Date', 'Narration', 'Amount'],
        ['01/04/2025', 'Shop', '50'],
      ]);
      final result = parseMappedSheet(
        table,
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          amountColumn: 'Amount',
          unsignedAmountMeans: 'debit',
        ),
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
        explicit: explicit,
      );
      expect(result.metadata, same(explicit));
    });

    test('conflicting explicit vs label blocks for both amounts and dates', () {
      final table = SheetTable([
        ['', 'Statement From :', '', '01/04/2025'],
        ['Statement To: 30/04/2025'],
        ['Opening Balance: 1,000.00'],
        ['Closing Balance', '900.00'],
        ['Date', 'Narration', 'Amount', 'Balance'],
        ['02/04/2025', 'Shop', '100', '900'],
      ]);
      final explicit = StatementMetadata(
        openingBalance: const Money(200000),
        closingBalance: const Money(90000),
        periodStart: LocalDate(2025, 4, 2),
        periodEnd: LocalDate(2025, 4, 30),
      );
      final result = parseMappedSheet(
        table,
        labelMapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
        explicit: explicit,
      );
      expect(result.metadata.openingBalance, const Money(200000));
      expect(result.metadata.periodStart, LocalDate(2025, 4, 2));
      expect(
        result.issues.where((i) => i.code == 'contradictory_metadata'),
        hasLength(2),
      );
      expect(result.issues.every((i) => i.blocking), isTrue);
    });

    test('conflicting and unparseable label rows block without leaking values or deriving', () {
      const secretVal = 'SECRET_999_BAD';
      final table = SheetTable([
        ['Opening Balance: 100.00'],
        ['Opening Balance: 200.00'],
        ['Statement From: $secretVal'],
        ['Total Debits: bad'],
        ['Date', 'Narration', 'Amount', 'Balance'],
        ['02/04/2025', 'Shop', '50', '50'],
      ]);
      final result = parseMappedSheet(
        table,
        labelMapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(result.metadata.openingBalance, isNull);
      expect(result.metadata.periodStart, isNull);
      expect(
        result.issues.any((i) => i.code == 'contradictory_metadata'),
        isTrue,
      );
      final invalidIssues = result.issues
          .where((i) => i.code == 'invalid_metadata')
          .toList();
      expect(invalidIssues, hasLength(2));
      expect(
        invalidIssues.map((i) => i.message),
        containsAll([contains('periodStart'), contains('totalDebits')]),
      );
      for (final issue in invalidIssues) {
        expect(issue.message, isNot(contains(secretVal)));
      }
      expect(
        result.issues.map((i) => i.code),
        containsAll(['derived_closingBalance', 'derived_periodEnd']),
      );
      expect(
        result.issues.map((i) => i.code),
        isNot(contains('derived_openingBalance')),
      );
      expect(
        result.issues.map((i) => i.code),
        isNot(contains('derived_periodStart')),
      );
    });

    test(
      'derives openingBalance using creditCard direction rules and reconciles',
      () {
        final table = SheetTable([
          ['Date', 'Narration', 'Amount', 'Cr/Dr', 'Balance'],
          ['01/04/2025', 'Purchase', '500.00', 'DR', '1500.00'],
          ['05/04/2025', 'Card Payment', '300.00', 'CR', '1200.00'],
          ['10/04/2025', 'Fee', '100.00', 'DR', '1300.00'],
        ]);
        final cardMapping = const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          amountColumn: 'Amount',
          directionColumn: 'Cr/Dr',
          balanceColumn: 'Balance',
        );
        final statement = parseMappedSheet(
          table,
          cardMapping,
          statementType: StatementType.creditCard,
          parserId: 'sheet-mapped/v1',
        );
        expect(statement.metadata.type, StatementType.creditCard);
        // 1500.00 outstanding after 500.00 purchase => previous outstanding = 1000.00
        expect(statement.metadata.openingBalance, const Money(100000));
        expect(statement.metadata.closingBalance, const Money(130000));
        expect(statement.metadata.periodStart, LocalDate(2025, 4, 1));
        expect(statement.metadata.periodEnd, LocalDate(2025, 4, 10));

        final reconciled = reconcileStatement(statement);
        expect(reconciled.status, ReconciliationStatus.reconciled);

        // First row credit reduces outstanding: 700 + 300 = 1000 opening.
        final creditFirst = SheetTable([
          ['Date', 'Narration', 'Amount', 'Cr/Dr', 'Balance'],
          ['01/04/2025', 'Payment', '300.00', 'CR', '700.00'],
        ]);
        final creditStatement = parseMappedSheet(
          creditFirst,
          cardMapping,
          statementType: StatementType.creditCard,
          parserId: 'sheet-mapped/v1',
        );
        expect(creditStatement.metadata.openingBalance, const Money(100000));
        expect(
          reconcileStatement(creditStatement).status,
          ReconciliationStatus.reconciled,
        );
      },
    );

    test('skips derivation completely when balanceColumn is absent', () {
      final table = SheetTable([
        ['Date', 'Narration', 'Amount'],
        ['01/04/2025', 'Shop', '100'],
      ]);
      final statement = parseMappedSheet(
        table,
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          amountColumn: 'Amount',
          unsignedAmountMeans: 'debit',
        ),
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(statement.metadata.openingBalance, isNull);
      expect(statement.metadata.closingBalance, isNull);
      expect(statement.metadata.periodStart, isNull);
      expect(statement.metadata.periodEnd, isNull);
      expect(statement.issues, isEmpty);
      expect(
        reconcileStatement(statement).status,
        ReconciliationStatus.incomplete,
      );
    });

    test('derives periodStart/periodEnd from min/max row dates and respects label sign', () {
      final table = SheetTable([
        ['Opening Balance: 500.00 DR'],
        ['Date', 'Narration', 'Amount', 'Balance'],
        ['05/04/2025', 'Second', '100', '-600'],
        ['02/04/2025', 'First', '200', '-800'],
      ]);
      final statement = parseMappedSheet(
        table,
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          amountColumn: 'Amount',
          balanceColumn: 'Balance',
          unsignedAmountMeans: 'debit',
          metadataLabels: {'Opening Balance': 'openingBalance'},
        ),
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(statement.metadata.openingBalance, const Money(-50000));
      expect(statement.metadata.closingBalance, const Money(-80000));
      expect(statement.metadata.periodStart, LocalDate(2025, 4, 2));
      expect(statement.metadata.periodEnd, LocalDate(2025, 4, 5));
      expect(
        statement.issues.map((i) => i.code),
        unorderedEquals([
          'derived_closingBalance',
          'derived_periodStart',
          'derived_periodEnd',
        ]),
      );
    });
  });

  group('suggestMapping and header vocabulary', () {
    test('proposes mapping for common Indian headers, ignores Value Date and preserves original text', () {
      final table = SheetTable([
        ['Account Summary'],
        [
          'Txn Date',
          'Value Date',
          'Transaction Remarks',
          'Withdrawal Amount (INR )',
          'Deposit Amount (INR )',
          'Balance (INR )',
        ],
        ['01/04/2025', '01/04/2025', 'Coffee', '50', '', '950'],
      ]);
      final suggested = suggestMapping(table);
      expect(suggested, isNotNull);
      expect(suggested!.dateColumn, 'Txn Date');
      expect(suggested.narrationColumn, 'Transaction Remarks');
      expect(suggested.debitColumn, 'Withdrawal Amount (INR )');
      expect(suggested.creditColumn, 'Deposit Amount (INR )');
      expect(suggested.balanceColumn, 'Balance (INR )');
      expect(suggested.amountColumn, isNull);
      expect(suggested.dateOrder, DateOrder.dayFirst);
      expect(suggested.metadataLabels, isEmpty);
    });

    test('returns null on ambiguity, partial separate columns, or missing required columns', () {
      // Duplicate mapped field (two date columns)
      expect(
        suggestMapping(
          SheetTable([
            ['Date', 'Txn Date', 'Narration', 'Amount'],
          ]),
        ),
        isNull,
      );
      // Both amount and debit/credit
      expect(
        suggestMapping(
          SheetTable([
            ['Date', 'Narration', 'Amount', 'Debit', 'Credit'],
          ]),
        ),
        isNull,
      );
      // Missing credit column
      expect(
        suggestMapping(
          SheetTable([
            ['Date', 'Narration', 'Debit'],
          ]),
        ),
        isNull,
      );
      // Missing date column (Value Date maps to ignore)
      expect(
        suggestMapping(
          SheetTable([
            ['Value Date', 'Narration', 'Amount'],
          ]),
        ),
        isNull,
      );
      // Header beyond row 50
      expect(
        suggestMapping(
          SheetTable([
            for (var i = 0; i < 50; i++) ['Preamble $i'],
            ['Date', 'Narration', 'Amount'],
          ]),
        ),
        isNull,
      );
    });

    test(
      'skips directionColumn when separate debit/credit columns are matched',
      () {
        final suggested = suggestMapping(
          SheetTable([
            ['Date', 'Narration', 'Debit', 'Credit', 'Dr / Cr'],
          ]),
        );
        expect(suggested, isNotNull);
        expect(suggested!.debitColumn, 'Debit');
        expect(suggested.creditColumn, 'Credit');
        expect(suggested.directionColumn, isNull);
      },
    );

    test('statementHeaderSynonyms values belong to allowed field set', () {
      const allowed = {
        'date',
        'narration',
        'reference',
        'debit',
        'credit',
        'amount',
        'direction',
        'balance',
        'ignore',
      };
      expect(statementHeaderSynonyms.values.every(allowed.contains), isTrue);
      expect(statementHeaderSynonyms['value date'], 'ignore');
      expect(statementHeaderSynonyms['cr/dr'], 'direction');
      expect(statementHeaderSynonyms['dr / cr'], 'direction');
    });
  });

  group('minus-style credit-card statement (D-056f, B-3)', () {
    // Synthetic: purchases 2,499.00 + 1,200.00 + 800.00 = 4,499.00 debits;
    // payment 5,000.00 + refund 250.00 = 5,250.00 credits.
    // 12,000.00 + 4,499.00 - 5,250.00 = 11,249.00.
    SheetTable cardTable() => SheetTable([
      ['SAMPLE BANK PLATINUM CREDIT CARD STATEMENT'],
      ['Statement From', '01/10/2026'],
      ['Statement To', '31/10/2026'],
      ['Previous Balance', 'Rs. 12,000.00'],
      ['Total Amount Due', '₹11,249.00'],
      ['Purchases & Debits', '4,499.00'],
      ['Payments & Credits', '5,250.00'],
      ['Date', 'Transaction Details', 'Amount (Rs.)'],
      ['03/10/2026', 'AMAZON SELLER SERVICES BANGALORE', '2,499.00'],
      ['07/10/2026', 'PAYMENT RECEIVED - THANK YOU', '-5,000.00'],
      ['12/10/2026', 'SWIGGY BANGALORE', '1,200.00'],
      ['15/10/2026', 'REFUND AMAZON', '(250.00)'],
      ['21/10/2026', 'IRCTC NEW DELHI', '800.00'],
    ]);
    const cardMapping = CsvMapping(
      dateColumn: 'Date',
      narrationColumn: 'Transaction Details',
      amountColumn: 'Amount (Rs.)',
      unsignedAmountMeans: 'debit',
      metadataLabels: {
        'Statement From': 'periodStart',
        'Statement To': 'periodEnd',
        'Previous Balance': 'openingBalance',
        'Total Amount Due': 'closingBalance',
        'Purchases & Debits': 'totalDebits',
        'Payments & Credits': 'totalCredits',
      },
    );

    test('payment and refund are credits and Gate 1 reconciles', () {
      final statement = parseMappedSheet(
        cardTable(),
        cardMapping,
        statementType: StatementType.creditCard,
        parserId: 'sheet-mapped/v1',
      );
      expect(statement.rows, hasLength(5));
      expect(statement.rows.every((r) => r.issues.isEmpty), isTrue);
      expect(
        [for (final r in statement.rows) r.direction],
        [
          EntryDirection.debit,
          EntryDirection.credit,
          EntryDirection.debit,
          EntryDirection.credit,
          EntryDirection.debit,
        ],
      );
      expect(statement.rows[1].amount, const Money(500000));
      expect(statement.rows[3].amount, const Money(25000));
      expect(statement.metadata.openingBalance, const Money(1200000));
      expect(statement.metadata.closingBalance, const Money(1124900));
      expect(
        reconcileStatement(statement).status,
        ReconciliationStatus.reconciled,
      );
    });

    test('the same rows on a bank statement stay debits', () {
      final statement = parseMappedSheet(
        cardTable(),
        cardMapping,
        statementType: StatementType.bank,
        parserId: 'sheet-mapped/v1',
      );
      expect(statement.rows[1].direction, EntryDirection.debit);
      expect(statement.rows[3].direction, EntryDirection.debit);
      expect(statement.rows[1].amount, const Money(500000));
    });
  });
}
