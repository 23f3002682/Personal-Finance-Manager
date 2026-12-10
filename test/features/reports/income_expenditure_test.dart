import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/income_expenditure.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = 9223372036854775807;

final _jan = YearMonth(2024, 1);
final _feb = YearMonth(2024, 2);
final _period = ReportPeriod.custom(_jan.firstDay, _feb.lastDay);

LedgerFact _fact(
  TransactionKind kind,
  int paise, {
  String account = 'bank',
  AccountType type = AccountType.bank,
  EntryDirection? direction,
  String? category,
  String? source,
  YearMonth? month,
  int count = 1,
}) => LedgerFact(
  accountId: account,
  accountType: type,
  kind: kind,
  direction: direction ?? _naturalDirection(kind),
  categoryId: category,
  incomeSourceId: source,
  month: month ?? _jan,
  amount: Money(paise),
  count: count,
);

EntryDirection _naturalDirection(TransactionKind kind) => switch (kind) {
  TransactionKind.income ||
  TransactionKind.refund ||
  TransactionKind.reimbursement => EntryDirection.credit,
  TransactionKind.expense ||
  TransactionKind.transfer ||
  TransactionKind.cardPayment ||
  TransactionKind.investment ||
  TransactionKind.adjustment ||
  TransactionKind.unclassified => EntryDirection.debit,
};

IncomeExpenditure _build(List<LedgerFact> facts, [ReportFlags? flags]) =>
    buildIncomeExpenditure(
      FactSet(period: _period, facts: facts),
      flags ?? ReportFlags.none,
    );

/// Lines as records: (source, category, paise, count).
List<(String?, String?, int, int)> _income(IncomeExpenditure statement) => [
  for (final line in statement.incomeLines)
    (line.incomeSourceId, line.categoryId, line.amount.paise, line.count),
];

/// Lines as records: (category, paise, expenses, refunds).
List<(String?, int, int, int)> _expenditure(IncomeExpenditure statement) => [
  for (final line in statement.expenditureLines)
    (line.categoryId, line.amount.paise, line.expenseCount, line.refundCount),
];

void main() {
  test('empty facts: every total zero, no lines', () {
    final result = _build(const []);
    expect(result.period, _period);
    expect(result.incomeLines, isEmpty);
    expect(result.expenditureLines, isEmpty);
    expect(result.income, Money.zero);
    expect(result.expenditure, Money.zero);
    expect(result.reimbursements, Money.zero);
    expect(result.reimbursementCount, 0);
    expect(result.saved, Money.zero);
    expect(result.flags, ReportFlags.none);
  });

  test('flags are attached as given, not computed', () {
    final flags = ReportFlags(missingStatementMonths: 2, inTransit: true);
    final result = _build([_fact(TransactionKind.unclassified, 700)], flags);
    expect(identical(result.flags, flags), isTrue);
  });

  test('expenses on every account type count, card payments never', () {
    final result = _build([
      _fact(TransactionKind.expense, 100, category: 'food'),
      _fact(
        TransactionKind.expense,
        2000,
        account: 'card',
        type: AccountType.creditCard,
        category: 'food',
      ),
      _fact(
        TransactionKind.expense,
        30,
        account: 'cash',
        type: AccountType.cash,
        category: 'atm',
      ),
      _fact(
        TransactionKind.expense,
        4,
        account: 'wallet',
        type: AccountType.wallet,
        category: 'food',
      ),
      _fact(
        TransactionKind.expense,
        50000,
        account: 'loan',
        type: AccountType.loan,
        category: 'interest',
      ),
      // The card bill payment: both legs are movements.
      _fact(TransactionKind.cardPayment, 2000),
      _fact(
        TransactionKind.cardPayment,
        2000,
        account: 'card',
        type: AccountType.creditCard,
        direction: EntryDirection.credit,
      ),
    ]);
    expect(result.expenditure, const Money(52134));
    expect(_expenditure(result), [
      ('atm', 30, 1, 0),
      ('food', 2104, 3, 0),
      ('interest', 50000, 1, 0),
    ]);
    expect(result.saved, const Money(-52134));
  });

  test('refunds above spending give a negative line; equal give zero', () {
    final result = _build([
      _fact(TransactionKind.expense, 100, category: 'books'),
      _fact(TransactionKind.refund, 100, category: 'books'),
      _fact(TransactionKind.expense, 300, category: 'shoes', count: 2),
      _fact(
        TransactionKind.refund,
        500,
        account: 'card',
        type: AccountType.creditCard,
        category: 'shoes',
        month: _feb,
        count: 3,
      ),
      _fact(TransactionKind.refund, 70),
      _fact(TransactionKind.expense, 1000, month: _feb, count: 4),
    ]);
    expect(_expenditure(result), [
      ('books', 0, 1, 1),
      ('shoes', -200, 2, 3),
      (null, 930, 4, 1),
    ]);
    expect(result.expenditure, const Money(730));
    expect(result.saved, const Money(-730));
  });

  test('income groups by source then category, across accounts and months, '
      'nulls last', () {
    final result = _build([
      _fact(TransactionKind.income, 7, category: 'gift'),
      _fact(TransactionKind.income, 5, category: null, source: 'src-b'),
      _fact(TransactionKind.income, 100, category: 'salary', source: 'src-b'),
      _fact(
        TransactionKind.income,
        200,
        account: 'bank2',
        category: 'salary',
        source: 'src-b',
        month: _feb,
        count: 2,
      ),
      _fact(TransactionKind.income, 30, category: 'bonus', source: 'src-b'),
      _fact(TransactionKind.income, 1000, category: 'salary', source: 'src-a'),
      _fact(TransactionKind.income, 9, category: null, source: null),
      _fact(
        TransactionKind.income,
        1,
        account: 'cash',
        type: AccountType.cash,
        category: 'gift',
        month: _feb,
      ),
    ]);
    expect(_income(result), [
      ('src-a', 'salary', 1000, 1),
      ('src-b', 'bonus', 30, 1),
      ('src-b', 'salary', 300, 3),
      ('src-b', null, 5, 1),
      (null, 'gift', 8, 2),
      (null, null, 9, 1),
    ]);
    expect(result.income, const Money(1352));
    expect(result.saved, const Money(1352));
  });

  test('reimbursements are neither income nor expenditure, but are saved', () {
    final result = _build([
      _fact(TransactionKind.income, 10000, category: 'salary'),
      _fact(TransactionKind.expense, 3000, category: 'travel'),
      _fact(TransactionKind.reimbursement, 2500, category: 'travel', count: 2),
      _fact(
        TransactionKind.reimbursement,
        500,
        account: 'cash',
        type: AccountType.cash,
        month: _feb,
      ),
    ]);
    expect(result.income, const Money(10000));
    expect(result.expenditure, const Money(3000));
    expect(result.expenditureLines.single.amount, const Money(3000));
    expect(result.reimbursements, const Money(3000));
    expect(result.reimbursementCount, 3);
    expect(result.saved, const Money(10000));
  });

  test('transfers, card payments, investments, adjustments and unclassified '
      'leave the statement unchanged', () {
    final base = [
      _fact(TransactionKind.income, 5000, category: 'salary'),
      _fact(TransactionKind.expense, 1200, category: 'food'),
      _fact(TransactionKind.reimbursement, 300),
    ];
    final plain = _build(base);
    final noisy = _build([
      ...base,
      _fact(TransactionKind.transfer, 900),
      _fact(
        TransactionKind.transfer,
        900,
        account: 'cash',
        type: AccountType.cash,
        direction: EntryDirection.credit,
      ),
      _fact(TransactionKind.cardPayment, 400),
      _fact(TransactionKind.investment, 25000),
      _fact(TransactionKind.investment, 8000, direction: EntryDirection.credit),
      _fact(TransactionKind.adjustment, 11),
      _fact(TransactionKind.adjustment, 13, direction: EntryDirection.credit),
      _fact(TransactionKind.unclassified, 700, category: 'food'),
      _fact(
        TransactionKind.unclassified,
        600,
        direction: EntryDirection.credit,
      ),
    ]);
    expect(_income(noisy), _income(plain));
    expect(noisy.income, plain.income);
    expect(_expenditure(noisy), _expenditure(plain));
    expect(noisy.expenditure, plain.expenditure);
    expect(noisy.reimbursements, plain.reimbursements);
    expect(noisy.reimbursementCount, plain.reimbursementCount);
    expect(noisy.saved, const Money(4100));
    expect(plain.saved, const Money(4100));
  });

  test('line lists are unmodifiable', () {
    final result = _build([
      _fact(TransactionKind.income, 1, category: 'salary'),
      _fact(TransactionKind.expense, 1, category: 'food'),
    ]);
    expect(
      () => result.incomeLines.add(result.incomeLines.first),
      throwsUnsupportedError,
    );
    expect(() => result.expenditureLines.clear(), throwsUnsupportedError);
  });

  group('overflow past 2^63 − 1 is ReportException(overflow)', () {
    final overflow = throwsA(
      isA<ReportException>().having(
        (e) => e.code,
        'code',
        ReportErrorCode.overflow,
      ),
    );

    test('income', () {
      expect(
        () => _build([
          _fact(TransactionKind.income, _max, source: 'a'),
          _fact(TransactionKind.income, 1, source: 'b'),
        ]),
        overflow,
      );
    });

    test('one expenditure category', () {
      expect(
        () => _build([
          _fact(TransactionKind.expense, _max, category: 'food'),
          _fact(TransactionKind.expense, 1, category: 'food', month: _feb),
        ]),
        overflow,
      );
    });

    test('reimbursements', () {
      expect(
        () => _build([
          _fact(TransactionKind.reimbursement, _max),
          _fact(TransactionKind.reimbursement, 1, month: _feb),
        ]),
        overflow,
      );
    });

    test('saved', () {
      expect(
        () => _build([
          _fact(TransactionKind.income, _max),
          _fact(TransactionKind.reimbursement, 1),
        ]),
        overflow,
      );
    });

    test('saved stays exact when the parts cancel', () {
      final result = _build([
        _fact(TransactionKind.income, _max),
        _fact(TransactionKind.expense, _max),
        _fact(TransactionKind.reimbursement, 5),
      ]);
      expect(result.saved, const Money(5));
    });
  });

  test('the period comes from the facts', () {
    final period = ReportPeriod.month(_feb);
    final result = buildIncomeExpenditure(
      FactSet(period: period, facts: const []),
      ReportFlags.none,
    );
    expect(result.period, period);
    expect(result.period.from, LocalDate(2024, 2, 1));
  });
}
