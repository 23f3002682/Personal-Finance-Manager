import 'package:expense_manager/features/imports/parsing/sheet_table.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SheetTable', () {
    test('stores an unmodifiable deep copy', () {
      final inner = ['Date', 'Amount'];
      final outer = [inner];
      final table = SheetTable(outer);

      inner[0] = 'Changed';
      outer.add(['Extra']);

      expect(table.rows, [
        ['Date', 'Amount'],
      ]);
      expect(() => table.rows.add(['New']), throwsUnsupportedError);
      expect(() => table.rows[0][0] = 'Mutated', throwsUnsupportedError);
    });
  });

  group('findHeaderRow', () {
    test('finds header on row 0', () {
      final table = SheetTable([
        ['Date', 'Narration', 'Debit', 'Credit'],
        ['01/04/2025', 'Coffee', '100', ''],
      ]);

      expect(findHeaderRow(table, ['Date', 'Narration', 'Debit']), 0);
    });

    test('finds header on row 7 after account-info preamble', () {
      final table = SheetTable([
        ['Bank Name'],
        ['Account No:', 'XXXX1234'],
        ['Branch:', 'Main'],
        ['Currency:', 'INR'],
        ['Period:', 'Apr 2025'],
        ['Opening Balance:', '1000.00'],
        ['Summary'],
        ['Txn Date', 'Description', 'Withdrawal Amt', 'Deposit Amt'],
        ['01/04/2025', 'Tea', '50', ''],
      ]);

      expect(
        findHeaderRow(table, ['Txn Date', 'Description', 'Withdrawal Amt']),
        7,
      );
    });

    test('returns null when header is beyond searchRows', () {
      final table = SheetTable([
        for (var i = 0; i < 6; i++) ['Meta $i'],
        ['Date', 'Narration', 'Amount'],
      ]);

      expect(findHeaderRow(table, ['Date', 'Amount'], searchRows: 6), isNull);
      expect(findHeaderRow(table, ['Date', 'Amount'], searchRows: 7), 6);
    });

    test('matches case-insensitively with collapsed trimmed whitespace', () {
      final table = SheetTable([
        ['  txn \n  DATE  ', '  Narration\tText ', 'Amount'],
      ]);

      expect(findHeaderRow(table, ['  TXN date ', 'narration   text']), 0);
    });

    test('returns null when one required header is missing', () {
      final table = SheetTable([
        ['Date', 'Narration'],
      ]);

      expect(findHeaderRow(table, ['Date', 'Narration', 'Amount']), isNull);
    });

    test('rejects empty requiredHeaders and negative searchRows', () {
      final table = SheetTable([
        ['Date'],
      ]);

      expect(() => findHeaderRow(table, const []), throwsArgumentError);
      expect(
        () => findHeaderRow(table, ['Date'], searchRows: -1),
        throwsArgumentError,
      );
    });
  });
}
