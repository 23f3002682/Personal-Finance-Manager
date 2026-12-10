import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/data/csv_writer.dart';
import 'package:expense_manager/features/reports/domain/report_table.dart';
import 'package:flutter_test/flutter_test.dart';

/// Decoded CSV text without the BOM (checked separately).
String _text(ReportTable table) {
  final bytes = writeCsv(table);
  expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
  return utf8.decode(bytes.sublist(3));
}

/// The data record of a one-column, one-row table holding [cell].
String _oneCell(ReportCell cell) {
  final text = _text(
    ReportTable(
      title: 'T',
      columns: const ['C'],
      rows: [
        [cell],
      ],
    ),
  );
  const prefix = 'T\r\n\r\nC\r\n';
  expect(text, startsWith(prefix));
  expect(text, endsWith('\r\n'));
  return text.substring(prefix.length, text.length - 2);
}

void main() {
  test('starts with the UTF-8 BOM', () {
    final bytes = writeCsv(
      ReportTable(title: 'T', columns: const ['C'], rows: const []),
    );
    expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
  });

  test('full layout: title, notes, spacer, header and every cell type', () {
    final table = ReportTable(
      title: 'Income & Expenditure',
      notes: const ['Period: FY 2025-26', 'Some data is incomplete'],
      columns: const ['Line', 'Amount', 'Share'],
      rows: [
        [
          const TextCell('Salary'),
          const MoneyCell(Money(123450)),
          const PercentCell(1234),
        ],
        [CountCell(7), DateCell(LocalDate(2026, 3, 31)), const BlankCell()],
      ],
    );
    expect(
      _text(table),
      'Income & Expenditure\r\n'
      'Period: FY 2025-26\r\n'
      'Some data is incomplete\r\n'
      '\r\n'
      'Line,Amount,Share\r\n'
      'Salary,1234.50,12.34\r\n'
      '7,2026-03-31,\r\n',
    );
  });

  test('zero notes: the spacer comes straight after the title', () {
    final table = ReportTable(
      title: 'Spending',
      columns: const ['Category', 'Amount'],
      rows: [
        [const TextCell('Food'), const MoneyCell(Money(5))],
      ],
    );
    expect(_text(table), 'Spending\r\n\r\nCategory,Amount\r\nFood,0.05\r\n');
  });

  test('zero rows: the file ends after the header record', () {
    final table = ReportTable(
      title: 'Cash flow',
      notes: const ['n'],
      columns: const ['A', 'B'],
      rows: const [],
    );
    expect(_text(table), 'Cash flow\r\nn\r\n\r\nA,B\r\n');
  });

  group('formula neutralising of text cells', () {
    test('=HYPERLINK is prefixed and quoted', () {
      expect(
        _oneCell(const TextCell('=HYPERLINK("http://x","y")')),
        '"\'=HYPERLINK(""http://x"",""y"")"',
      );
    });

    test('+1 → \'+1', () {
      expect(_oneCell(const TextCell('+1')), "'+1");
    });

    test('-1 → \'-1', () {
      expect(_oneCell(const TextCell('-1')), "'-1");
    });

    test('@x → \'@x', () {
      expect(_oneCell(const TextCell('@x')), "'@x");
    });

    test('tab x → \'tab x, unquoted', () {
      expect(_oneCell(const TextCell('\tx')), "'\tx");
    });

    test('CR x → quoted \'CR x', () {
      expect(_oneCell(const TextCell('\rx')), '"\'\rx"');
    });

    test('safe text is untouched', () {
      expect(_oneCell(const TextCell('a=b')), 'a=b');
      expect(_oneCell(const TextCell(' =x')), ' =x');
      expect(_oneCell(const TextCell('1-2')), '1-2');
    });

    test('title, note and header starting with = are neutralised', () {
      final table = ReportTable(
        title: '=title',
        notes: const ['=note'],
        columns: const ['=header', 'ok'],
        rows: const [],
      );
      expect(_text(table), "'=title\r\n'=note\r\n\r\n'=header,ok\r\n");
    });
  });

  group('non-text cells are never prefixed', () {
    test('MoneyCell(-100) → -1.00 with no apostrophe', () {
      expect(_oneCell(const MoneyCell(Money(-100))), '-1.00');
    });

    test('negative percent → -0.01 with no apostrophe', () {
      expect(_oneCell(const PercentCell(-1)), '-0.01');
    });

    test('int64 min money is exact', () {
      expect(
        _oneCell(const MoneyCell(Money(-9223372036854775807 - 1))),
        '-92233720368547758.08',
      );
    });

    test('count and date', () {
      expect(_oneCell(CountCell(0)), '0');
      expect(_oneCell(DateCell(LocalDate(2024, 2, 29))), '2024-02-29');
    });
  });

  group('quoting', () {
    test('comma, quote and LF are quoted with quotes doubled', () {
      expect(_oneCell(const TextCell('a,b')), '"a,b"');
      expect(_oneCell(const TextCell('say "hi"')), '"say ""hi"""');
      expect(_oneCell(const TextCell('line1\nline2')), '"line1\nline2"');
      expect(_oneCell(const TextCell('a, "b"\nc')), '"a, ""b""\nc"');
    });

    test('a quoted header and note', () {
      final table = ReportTable(
        title: 'T, with comma',
        notes: const ['n "q"'],
        columns: const ['H,1'],
        rows: const [],
      );
      expect(_text(table), '"T, with comma"\r\n"n ""q"""\r\n\r\n"H,1"\r\n');
    });

    test('a blank cell between two values gives a,,b', () {
      final table = ReportTable(
        title: 'T',
        columns: const ['A', 'B', 'C'],
        rows: [
          [const TextCell('a'), const BlankCell(), const TextCell('b')],
        ],
      );
      expect(_text(table), endsWith('\r\na,,b\r\n'));
    });

    test('empty notes are empty records', () {
      final table = ReportTable(
        title: 'T',
        notes: const [''],
        columns: const ['A'],
        rows: const [],
      );
      expect(_text(table), 'T\r\n\r\n\r\nA\r\n');
    });
  });

  test('₹ and Devanagari text round-trip through utf8.decode', () {
    const text = '₹ किराना भंडार';
    expect(_oneCell(const TextCell(text)), text);
  });
}
