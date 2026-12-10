import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = 9223372036854775807;

YearMonth _m(String iso) => YearMonth.parse(iso);
LocalDate _d(String iso) => LocalDate.parse(iso);

LedgerFact _fact({
  String accountId = 'acc-a',
  AccountType accountType = AccountType.bank,
  TransactionKind kind = TransactionKind.expense,
  EntryDirection direction = EntryDirection.debit,
  String? categoryId,
  String? incomeSourceId,
  String month = '2024-03',
  int paise = 100,
  int count = 1,
}) => LedgerFact(
  accountId: accountId,
  accountType: accountType,
  kind: kind,
  direction: direction,
  categoryId: categoryId,
  incomeSourceId: incomeSourceId,
  month: _m(month),
  amount: Money(paise),
  count: count,
);

final _q4 = ReportPeriod.quarter(
  FinancialYear(startYear: 2023, startMonth: 4),
  4,
);

void main() {
  group('LedgerFact', () {
    test('rejects a zero or negative amount and a count below one', () {
      expect(() => _fact(paise: 0), throwsArgumentError);
      expect(() => _fact(paise: -5), throwsArgumentError);
      expect(() => _fact(count: 0), throwsArgumentError);
      expect(() => _fact(count: -1), throwsArgumentError);
    });

    test('rejects blank ids; null category and income source are fine', () {
      expect(() => _fact(accountId: ''), throwsArgumentError);
      expect(() => _fact(accountId: '  '), throwsArgumentError);
      expect(() => _fact(categoryId: ''), throwsArgumentError);
      expect(() => _fact(categoryId: ' '), throwsArgumentError);
      expect(() => _fact(incomeSourceId: ''), throwsArgumentError);
      expect(() => _fact(incomeSourceId: '\t'), throwsArgumentError);
      final fact = _fact(paise: 1, count: 1);
      expect(fact.categoryId, isNull);
      expect(fact.incomeSourceId, isNull);
    });

    test('signedAmount: credit positive, debit negative', () {
      expect(
        _fact(direction: EntryDirection.credit, paise: 250).signedAmount,
        const Money(250),
      );
      expect(
        _fact(direction: EntryDirection.debit, paise: 250).signedAmount,
        const Money(-250),
      );
    });
  });

  group('FactSet', () {
    test('rejects a fact outside the period months', () {
      expect(
        () => FactSet(
          period: _q4,
          facts: [_fact(month: '2024-04')],
        ),
        throwsArgumentError,
      );
      expect(
        () => FactSet(
          period: _q4,
          facts: [_fact(month: '2023-12')],
        ),
        throwsArgumentError,
      );
    });

    test('rejects two facts with the same group key', () {
      expect(
        () => FactSet(
          period: _q4,
          facts: [_fact(paise: 1), _fact(paise: 2, count: 3)],
        ),
        throwsArgumentError,
      );
    });

    test('accepts facts differing in any single key field', () {
      final base = _fact();
      final variants = [
        _fact(accountId: 'acc-b'),
        _fact(accountType: AccountType.cash),
        _fact(kind: TransactionKind.refund),
        _fact(direction: EntryDirection.credit),
        _fact(categoryId: 'cat'),
        _fact(incomeSourceId: 'src'),
        _fact(month: '2024-02'),
      ];
      for (final other in variants) {
        expect(FactSet(period: _q4, facts: [base, other]).facts.length, 2);
      }
    });

    test('order is fixed by the sort key, not by input order', () {
      final facts = [
        _fact(month: '2024-02', accountId: 'z'),
        _fact(month: '2024-01', accountId: 'b'),
        _fact(month: '2024-01', accountId: 'a', kind: TransactionKind.income),
        _fact(month: '2024-01', accountId: 'a'),
        _fact(
          month: '2024-01',
          accountId: 'a',
          direction: EntryDirection.credit,
        ),
        _fact(month: '2024-01', accountId: 'a', categoryId: 'c2'),
        _fact(month: '2024-01', accountId: 'a', categoryId: 'c1'),
        _fact(
          month: '2024-01',
          accountId: 'a',
          categoryId: 'c1',
          incomeSourceId: 's',
        ),
        _fact(month: '2024-01', accountId: 'a', accountType: AccountType.cash),
      ];
      final forward = FactSet(period: _q4, facts: facts).facts;
      final backward = FactSet(period: _q4, facts: facts.reversed).facts;
      expect(forward, backward);
      expect(forward, [
        facts[3],
        facts[8],
        facts[6],
        facts[7],
        facts[5],
        facts[4],
        facts[2],
        facts[1],
        facts[0],
      ]);
      expect(() => forward.add(_fact()), throwsUnsupportedError);
    });

    test('inMonth clamps the period and keeps only that month', () {
      final period = ReportPeriod.custom(_d('2024-01-15'), _d('2024-03-10'));
      final jan = _fact(month: '2024-01');
      final feb = _fact(month: '2024-02');
      final mar = _fact(month: '2024-03');
      final set = FactSet(period: period, facts: [mar, feb, jan]);

      final first = set.inMonth(_m('2024-01'));
      expect(
        first.period,
        ReportPeriod.custom(_d('2024-01-15'), _d('2024-01-31')),
      );
      expect(first.facts, [jan]);
      final middle = set.inMonth(_m('2024-02'));
      expect(
        middle.period,
        ReportPeriod.custom(_d('2024-02-01'), _d('2024-02-29')),
      );
      expect(middle.facts, [feb]);
      final last = set.inMonth(_m('2024-03'));
      expect(
        last.period,
        ReportPeriod.custom(_d('2024-03-01'), _d('2024-03-10')),
      );
      expect(last.facts, [mar]);
      expect(() => last.facts.add(mar), throwsUnsupportedError);
    });

    test('inMonth rejects a month outside the period', () {
      final set = FactSet(period: _q4, facts: const []);
      expect(() => set.inMonth(_m('2023-12')), throwsArgumentError);
      expect(() => set.inMonth(_m('2024-04')), throwsArgumentError);
    });

    test('unclassifiedCount sums counts of unclassified facts only', () {
      final set = FactSet(
        period: _q4,
        facts: [
          _fact(kind: TransactionKind.unclassified, count: 3),
          _fact(
            kind: TransactionKind.unclassified,
            direction: EntryDirection.credit,
            count: 4,
          ),
          _fact(kind: TransactionKind.expense, count: 50),
        ],
      );
      expect(set.unclassifiedCount, 7);
    });

    test('signedTotal with and without a test', () {
      final set = FactSet(
        period: _q4,
        facts: [
          _fact(
            kind: TransactionKind.income,
            direction: EntryDirection.credit,
            paise: 1000,
          ),
          _fact(kind: TransactionKind.expense, paise: 300),
          _fact(
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
            paise: 50,
          ),
        ],
      );
      expect(set.signedTotal(), const Money(750));
      expect(
        set.signedTotal((f) => ledgerLineOf(f.kind) == LedgerLine.expenditure),
        const Money(-250),
      );
      expect(set.signedTotal((f) => false), Money.zero);
    });

    test('an empty set has zero totals', () {
      final set = FactSet(period: _q4, facts: const []);
      expect(set.facts, isEmpty);
      expect(set.unclassifiedCount, 0);
      expect(set.signedTotal(), Money.zero);
      expect(set.inMonth(_m('2024-02')).facts, isEmpty);
    });

    test('signedTotal reports overflow as ReportException', () {
      final set = FactSet(
        period: _q4,
        facts: [
          _fact(direction: EntryDirection.credit, paise: _max),
          _fact(direction: EntryDirection.credit, paise: 1, accountId: 'b'),
        ],
      );
      expect(
        set.signedTotal,
        throwsA(
          isA<ReportException>().having(
            (e) => e.code,
            'code',
            ReportErrorCode.overflow,
          ),
        ),
      );
    });
  });

  test('ledgerLineOf maps every kind to its exact line', () {
    const expected = {
      TransactionKind.expense: LedgerLine.expenditure,
      TransactionKind.income: LedgerLine.income,
      TransactionKind.transfer: LedgerLine.movement,
      TransactionKind.cardPayment: LedgerLine.movement,
      TransactionKind.refund: LedgerLine.expenditure,
      TransactionKind.reimbursement: LedgerLine.reimbursement,
      TransactionKind.adjustment: LedgerLine.adjustment,
      TransactionKind.investment: LedgerLine.investment,
      TransactionKind.unclassified: LedgerLine.unclassified,
    };
    for (final kind in TransactionKind.values) {
      expect(expected.containsKey(kind), isTrue, reason: kind.name);
      expect(ledgerLineOf(kind), expected[kind], reason: kind.name);
    }
    expect(expected.length, TransactionKind.values.length);
  });

  group('reportSum', () {
    test('empty -> zero', () {
      expect(reportSum(const []), Money.zero);
    });

    test('[max, 1, -1] cancels exactly to max', () {
      expect(
        reportSum(const [Money(_max), Money(1), Money(-1)]),
        const Money(_max),
      );
    });

    test('[max, 1] throws ReportException(overflow)', () {
      expect(
        () => reportSum(const [Money(_max), Money(1)]),
        throwsA(
          isA<ReportException>().having(
            (e) => e.code,
            'code',
            ReportErrorCode.overflow,
          ),
        ),
      );
    });

    test('ReportException text carries only the code', () {
      expect(
        const ReportException(ReportErrorCode.overflow).toString(),
        'ReportException(overflow)',
      );
    });
  });
}
