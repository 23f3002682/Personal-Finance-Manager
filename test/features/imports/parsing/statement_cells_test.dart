import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_cells.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('zero rows', () {
    test('separate columns with 0.00 debit and empty credit produce non-blocking zero_amount', () {
      final row = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Balance inquiry info',
          'debit': '0.00',
          'credit': '',
        },
        ordinal: 0,
        separateAmounts: true,
      );
      expect(row.amount, isNull);
      expect(row.direction, isNull);
      expect(row.issues, hasLength(1));
      expect(row.issues.single.code, 'zero_amount');
      expect(row.issues.single.message, 'Zero-amount information row.');
      expect(row.issues.single.blocking, isFalse);
      expect(row.issues.single.rowOrdinal, 0);
    });

    test('separate columns with empty debit and 0.00 credit produce non-blocking zero_amount', () {
      final row = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Info credit zero',
          'debit': '',
          'credit': '0.00',
        },
        ordinal: 1,
        separateAmounts: true,
      );
      expect(row.amount, isNull);
      expect(row.direction, isNull);
      expect(row.issues.single.code, 'zero_amount');
      expect(row.issues.single.blocking, isFalse);
      expect(row.issues.single.rowOrdinal, 1);
    });

    test('separate columns with 0 and 0 produce non-blocking zero_amount', () {
      final row = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Zero both',
          'debit': '0',
          'credit': '0.00',
        },
        ordinal: 0,
        separateAmounts: true,
      );
      expect(row.amount, isNull);
      expect(row.direction, isNull);
      expect(row.issues.single.code, 'zero_amount');
      expect(row.issues.single.blocking, isFalse);
    });

    test('separate columns with both empty stay blocking invalid_amount', () {
      final row = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Empty amounts',
          'debit': '',
          'credit': '',
        },
        ordinal: 0,
        separateAmounts: true,
      );
      expect(row.amount, isNull);
      expect(row.direction, isNull);
      expect(row.issues.single.code, 'invalid_amount');
      expect(row.issues.single.blocking, isTrue);
    });

    test('separate columns reject zero paired with invalid, negative, or wrong-direction cell', () {
      for (final cells in [
        {'date': '02/04/2025', 'narration': 'A', 'debit': '0', 'credit': 'bad'},
        {'date': '02/04/2025', 'narration': 'B', 'debit': '-1', 'credit': '0'},
        {'date': '02/04/2025', 'narration': 'C', 'debit': '0 CR', 'credit': ''},
      ]) {
        final row = statementRow(cells, ordinal: 0, separateAmounts: true);
        expect(row.issues.single.code, 'invalid_amount');
        expect(row.issues.single.blocking, isTrue);
      }
    });

    test(
      'separate columns with 0.00 debit and positive credit parse as credit',
      () {
        final row = statementRow(
          {
            'date': '02/04/2025',
            'narration': 'Salary',
            'debit': '0.00',
            'credit': '50.00',
          },
          ordinal: 0,
          separateAmounts: true,
        );
        expect(row.isValid, isTrue);
        expect(row.amount, const Money(5000));
        expect(row.direction, EntryDirection.credit);
        expect(row.issues, isEmpty);
      },
    );

    test('single amount column with 0 produces non-blocking zero_amount and never ambiguous_direction', () {
      for (final raw in ['0', '0.00', '-0.00', 'INR 0.00']) {
        final row = statementRow(
          {
            'date': '02/04/2025',
            'narration': 'Memo row',
            'amount': raw,
            'balance': '1,000.00',
          },
          ordinal: 2,
          separateAmounts: false,
          unsignedAmountMeans: EntryDirection.debit,
        );
        expect(row.amount, isNull);
        expect(row.direction, isNull);
        expect(row.runningBalance, const Money(100000));
        expect(row.issues, hasLength(1));
        expect(row.issues.single.code, 'zero_amount');
        expect(row.issues.single.message, 'Zero-amount information row.');
        expect(row.issues.single.blocking, isFalse);
        expect(row.issues.single.rowOrdinal, 2);
      }
    });
  });

  group('unsignedAmountMeans', () {
    test('unsigned single amount uses unsignedAmountMeans when direction cell is absent', () {
      final debitRow = statementRow(
        {'date': '02/04/2025', 'narration': 'Card spend', 'amount': '1,250.00'},
        ordinal: 0,
        separateAmounts: false,
        unsignedAmountMeans: EntryDirection.debit,
      );
      expect(debitRow.isValid, isTrue);
      expect(debitRow.amount, const Money(125000));
      expect(debitRow.direction, EntryDirection.debit);
      expect(debitRow.issues, isEmpty);

      final creditRow = statementRow(
        {'date': '02/04/2025', 'narration': 'Deposit', 'amount': '1,250.00'},
        ordinal: 1,
        separateAmounts: false,
        unsignedAmountMeans: EntryDirection.credit,
      );
      expect(creditRow.isValid, isTrue);
      expect(creditRow.direction, EntryDirection.credit);
    });

    test(
      'explicit Cr marker stays credit when unsignedAmountMeans is debit',
      () {
        final row = statementRow(
          {
            'date': '02/04/2025',
            'narration': 'Card payment',
            'amount': '1,250.00 Cr',
          },
          ordinal: 0,
          separateAmounts: false,
          unsignedAmountMeans: EntryDirection.debit,
        );
        expect(row.isValid, isTrue);
        expect(row.amount, const Money(125000));
        expect(row.direction, EntryDirection.credit);
        expect(row.issues, isEmpty);
      },
    );

    test(
      'signed amount keeps sign direction regardless of unsignedAmountMeans',
      () {
        final negative = statementRow(
          {
            'date': '02/04/2025',
            'narration': 'Signed debit',
            'amount': '-1,250.00',
          },
          ordinal: 0,
          separateAmounts: false,
          unsignedAmountMeans: EntryDirection.credit,
        );
        expect(negative.isValid, isTrue);
        expect(negative.amount, const Money(125000));
        expect(negative.direction, EntryDirection.debit);

        final positive = statementRow(
          {
            'date': '02/04/2025',
            'narration': 'Signed credit',
            'amount': '+1,250.00',
          },
          ordinal: 1,
          separateAmounts: false,
          unsignedAmountMeans: EntryDirection.debit,
        );
        expect(positive.isValid, isTrue);
        expect(positive.amount, const Money(125000));
        expect(positive.direction, EntryDirection.credit);
      },
    );

    test('direction cell wins over unsignedAmountMeans and still rejects invalid cells', () {
      final crCell = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Credit via cell',
          'amount': '1,250.00',
          'direction': 'CR',
        },
        ordinal: 0,
        separateAmounts: false,
        unsignedAmountMeans: EntryDirection.debit,
      );
      expect(crCell.isValid, isTrue);
      expect(crCell.direction, EntryDirection.credit);
      expect(crCell.issues, isEmpty);

      final badCell = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Bad direction cell',
          'amount': '1,250.00',
          'direction': 'unknown',
        },
        ordinal: 1,
        separateAmounts: false,
        unsignedAmountMeans: EntryDirection.debit,
      );
      expect(badCell.isValid, isFalse);
      expect(badCell.direction, isNull);
      expect(badCell.issues.single.code, 'contradictory_direction');
    });

    test(
      'null unsignedAmountMeans keeps ambiguous_direction on unsigned amounts',
      () {
        final row = statementRow(
          {
            'date': '02/04/2025',
            'narration': 'Ambiguous',
            'amount': '1,250.00',
          },
          ordinal: 0,
          separateAmounts: false,
        );
        expect(row.isValid, isFalse);
        expect(row.direction, isNull);
        expect(row.issues.single.code, 'ambiguous_direction');
      },
    );

    test('separateAmounts ignores unsignedAmountMeans', () {
      final row = statementRow(
        {
          'date': '02/04/2025',
          'narration': 'Empty separate',
          'debit': '',
          'credit': '',
        },
        ordinal: 0,
        separateAmounts: true,
        unsignedAmountMeans: EntryDirection.debit,
      );
      expect(row.isValid, isFalse);
      expect(row.direction, isNull);
      expect(row.issues.single.code, 'invalid_amount');
    });
  });

  group('dateHasTime', () {
    test('parses trailing time only when dateHasTime is true', () {
      final withTime = statementRow(
        {
          'date': '02/04/2025 14:35:09',
          'narration': 'POS purchase',
          'debit': '100.00',
          'credit': '',
        },
        ordinal: 0,
        separateAmounts: true,
        dateHasTime: true,
      );
      expect(withTime.isValid, isTrue);
      expect(withTime.date, LocalDate(2025, 4, 2));

      final withoutFlag = statementRow(
        {
          'date': '02/04/2025 14:35',
          'narration': 'POS purchase',
          'debit': '100.00',
          'credit': '',
        },
        ordinal: 0,
        separateAmounts: true,
      );
      expect(withoutFlag.isValid, isFalse);
      expect(withoutFlag.date, isNull);
      expect(withoutFlag.issues.single.code, 'invalid_date');
    });

    test('rejects invalid hours or trailing timezone even when dateHasTime is true', () {
      for (final rawDate in ['02/04/2025 25:00', '02/04/2025 14:35 IST']) {
        final row = statementRow(
          {
            'date': rawDate,
            'narration': 'POS purchase',
            'debit': '100.00',
            'credit': '',
          },
          ordinal: 0,
          separateAmounts: true,
          dateHasTime: true,
        );
        expect(row.date, isNull);
        expect(row.issues.single.code, 'invalid_date');
      }
    });
  });

  group('balance-only rows', () {
    test('separate columns with empty debit/credit and parseable balance produce non-blocking balance_only and default skipUser', () {
      final row = statementRow(
        {
          'date': '01/04/2025',
          'narration': 'OPENING BALANCE',
          'debit': '',
          'credit': '',
          'balance': '50,000.00',
        },
        ordinal: 0,
        separateAmounts: true,
      );
      expect(row.amount, isNull);
      expect(row.direction, isNull);
      expect(row.runningBalance, const Money(5000000));
      expect(row.issues, hasLength(1));
      expect(row.issues.single.code, 'balance_only');
      expect(row.issues.single.message, 'Balance-only information row.');
      expect(row.issues.single.blocking, isFalse);
      expect(row.issues.single.rowOrdinal, 0);
      expect(RowDecision.defaultFor(row).action, RowAction.skipUser);
    });

    test('single amount column with empty amount and parseable balance produces non-blocking balance_only without direction', () {
      final row = statementRow(
        {
          'date': '01/04/2025',
          'narration': 'OPENING BALANCE',
          'amount': '',
          'balance': '0.00',
        },
        ordinal: 2,
        separateAmounts: false,
        unsignedAmountMeans: EntryDirection.debit,
      );
      expect(row.amount, isNull);
      expect(row.direction, isNull);
      expect(row.runningBalance, Money.zero);
      expect(row.issues, hasLength(1));
      expect(row.issues.single.code, 'balance_only');
      expect(row.issues.single.blocking, isFalse);
      expect(row.issues.single.rowOrdinal, 2);
      expect(RowDecision.defaultFor(row).action, RowAction.skipUser);
    });

    test('empty amounts with unparseable balance stay blocking invalid_amount and invalid_balance', () {
      final row = statementRow(
        {
          'date': '01/04/2025',
          'narration': 'OPENING BALANCE',
          'debit': '',
          'credit': '',
          'balance': 'NOT_A_BALANCE',
        },
        ordinal: 0,
        separateAmounts: true,
      );
      expect(row.runningBalance, isNull);
      expect(
        row.issues.map((i) => i.code),
        containsAll(['invalid_amount', 'invalid_balance']),
      );
      expect(row.issues.every((i) => i.blocking), isTrue);
    });

    test('blocking balance_only issue does not default to skipUser', () {
      final row = ParsedRow(
        ordinal: 0,
        date: LocalDate(2025, 4, 1),
        narration: 'OPENING BALANCE',
        runningBalance: const Money(5000000),
        issues: const [
          ImportIssue(
            'balance_only',
            'Blocking balance-only',
            rowOrdinal: 0,
            blocking: true,
          ),
        ],
      );
      expect(RowDecision.defaultFor(row).action, RowAction.create);
    });
  });
  group('credit-card rows (D-056f)', _creditCardRows);
}

void _creditCardRows() {
  // D-056f (B-3): synthetic card rows; minus or parentheses means credit.
  ParsedRow single(
    String amount, {
    StatementType type = StatementType.creditCard,
    String? directionCell,
    EntryDirection? unsigned,
  }) => statementRow(
    {
      'date': '05/10/2026',
      'narration': 'PAYMENT RECEIVED - THANK YOU',
      'amount': amount,
      'direction': ?directionCell,
    },
    ordinal: 0,
    separateAmounts: false,
    unsignedAmountMeans: unsigned,
    statementType: type,
  );
  ParsedRow separate(
    String debit,
    String credit, {
    StatementType type = StatementType.creditCard,
  }) => statementRow(
    {
      'date': '05/10/2026',
      'narration': 'REFUND AMAZON',
      'debit': debit,
      'credit': credit,
    },
    ordinal: 0,
    separateAmounts: true,
    statementType: type,
  );

  test('single amount -1,234.50 is a credit', () {
    final row = single('-1,234.50');
    expect(row.amount, const Money(123450));
    expect(row.direction, EntryDirection.credit);
    expect(row.issues, isEmpty);
  });
  test('single amount (1,234.50) is a credit', () {
    final row = single('(1,234.50)');
    expect(row.amount, const Money(123450));
    expect(row.direction, EntryDirection.credit);
    expect(row.issues, isEmpty);
  });
  test('unsigned amount follows unsignedAmountMeans debit', () {
    final row = single('1,234.50', unsigned: EntryDirection.debit);
    expect(row.amount, const Money(123450));
    expect(row.direction, EntryDirection.debit);
    expect(row.issues, isEmpty);
  });
  test('minus amount ignores unsignedAmountMeans debit', () {
    final row = single('-1,234.50', unsigned: EntryDirection.debit);
    expect(row.direction, EntryDirection.credit);
    expect(row.issues, isEmpty);
  });
  test('minus amount with direction cell Dr is contradictory', () {
    final row = single('-1,234.50', directionCell: 'Dr');
    expect(row.direction, isNull);
    expect(row.issues.map((i) => i.code), ['contradictory_direction']);
  });
  test('minus amount with direction cell Cr is a credit', () {
    final row = single('-1,234.50', directionCell: 'Cr');
    expect(row.amount, const Money(123450));
    expect(row.direction, EntryDirection.credit);
    expect(row.issues, isEmpty);
  });
  test('separate columns: credit cell -500.00 is a credit', () {
    final row = separate('', '-500.00');
    expect(row.amount, const Money(50000));
    expect(row.direction, EntryDirection.credit);
    expect(row.issues, isEmpty);
  });
  test('separate columns: credit cell (500.00) is a credit', () {
    final row = separate('', '(500.00)');
    expect(row.amount, const Money(50000));
    expect(row.direction, EntryDirection.credit);
    expect(row.issues, isEmpty);
  });
  for (final debit in ['-500.00', '(500.00)']) {
    test('separate columns: debit cell $debit is invalid_amount', () {
      final row = separate(debit, '');
      expect(row.amount, isNull);
      expect(row.issues.map((i) => i.code), ['invalid_amount']);
    });
  }
  test('bank rows keep minus and parentheses as debits', () {
    for (final amount in ['-500.00', '(500.00)']) {
      final row = single(amount, type: StatementType.bank);
      expect(row.amount, const Money(50000));
      expect(row.direction, EntryDirection.debit);
      expect(row.issues, isEmpty);
    }
    final debitCell = separate('-500.00', '', type: StatementType.bank);
    expect(debitCell.issues.map((i) => i.code), ['invalid_amount']);
    final creditCell = separate('', '-500.00', type: StatementType.bank);
    expect(creditCell.issues.map((i) => i.code), ['invalid_amount']);
  });
  test('default statement type is bank', () {
    final row = statementRow(
      {'date': '05/10/2026', 'narration': 'ATM WDL', 'amount': '-500.00'},
      ordinal: 0,
      separateAmounts: false,
    );
    expect(row.direction, EntryDirection.debit);
  });
  test('running balance -1,000.00 on a card row stays negative', () {
    final row = statementRow(
      {
        'date': '05/10/2026',
        'narration': 'SWIGGY BANGALORE',
        'amount': '250.00',
        'balance': '-1,000.00',
      },
      ordinal: 0,
      separateAmounts: false,
      unsignedAmountMeans: EntryDirection.debit,
      statementType: StatementType.creditCard,
    );
    expect(row.runningBalance, const Money(-100000));
    expect(row.issues, isEmpty);
  });
}
