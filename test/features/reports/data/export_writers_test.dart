import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/data/csv_writer.dart';
import 'package:expense_manager/features/reports/data/export_writers.dart';
import 'package:expense_manager/features/reports/data/xlsx_writer.dart';
import 'package:expense_manager/features/reports/domain/report_table.dart';
import 'package:flutter_test/flutter_test.dart';

// Written out so the test does not rely on the writers' own arithmetic.
const _int64Max = 9223372036854775807;
const _int64Min = -9223372036854775807 - 1;

void main() {
  group('plainDecimal', () {
    final cases = <int, String>{
      0: '0.00',
      5: '0.05',
      -5: '-0.05',
      100: '1.00',
      -100: '-1.00',
      123450: '1234.50',
      10000000000: '100000000.00',
      _int64Max: '92233720368547758.07',
      _int64Min: '-92233720368547758.08',
    };
    cases.forEach((paise, expected) {
      test('$paise paise → $expected', () {
        expect(plainDecimal(Money(paise)), expected);
      });
    });

    test('zero is never written as -0.00', () {
      expect(plainDecimal(-Money.zero), '0.00');
    });
  });

  group('percentDecimal', () {
    final cases = <int, String>{
      0: '0.00',
      1: '0.01',
      -1: '-0.01',
      1234: '12.34',
      10000: '100.00',
      -250: '-2.50',
      _int64Min: '-92233720368547758.08',
    };
    cases.forEach((bp, expected) {
      test('$bp bp → $expected', () {
        expect(percentDecimal(bp), expected);
      });
    });
  });

  group('needsNeutralising', () {
    const risky = ['=1', '+1', '-1', '@x', '\tx', '\rx', '=', '+', '-', '@'];
    const risky1 = ['\t', '\r'];
    for (final text in [...risky, ...risky1]) {
      test('true for ${Uri.encodeComponent(text)}', () {
        expect(needsNeutralising(text), isTrue);
      });
    }

    const safe = ['', 'a=b', ' =x', '\n=x', '＝x', '1-2', '₹10'];
    for (final text in safe) {
      test('false for ${Uri.encodeComponent(text)}', () {
        expect(needsNeutralising(text), isFalse);
      });
    }
  });

  group('ExportFormat', () {
    test('extensions and MIME types', () {
      expect(ExportFormat.csv.extension, 'csv');
      expect(ExportFormat.csv.mimeType, 'text/csv');
      expect(ExportFormat.xlsx.extension, 'xlsx');
      expect(
        ExportFormat.xlsx.mimeType,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
    });
  });

  group('writeReport', () {
    final table = ReportTable(
      title: 'Income & Expenditure',
      notes: const ['=note'],
      columns: const ['Line', 'Amount', 'Share', 'Count', 'Date'],
      rows: [
        [
          const TextCell('-1'),
          const MoneyCell(Money(-100)),
          const PercentCell(1234),
          CountCell(3),
          DateCell(LocalDate(2026, 3, 31)),
        ],
      ],
    );

    test('csv dispatches to writeCsv', () {
      expect(writeReport(table, ExportFormat.csv), writeCsv(table));
    });

    test('xlsx dispatches to writeXlsx', () {
      expect(writeReport(table, ExportFormat.xlsx), writeXlsx(table));
    });
  });
}
