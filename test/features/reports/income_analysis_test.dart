import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/income_analysis.dart';
import 'package:expense_manager/features/reports/domain/income_expenditure.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

final _jan = YearMonth(2024, 1);
final _feb = YearMonth(2024, 2);
final _mar = YearMonth(2024, 3);
final _q1 = ReportPeriod.custom(_jan.firstDay, _mar.lastDay);

LedgerFact _fact(
  TransactionKind kind,
  int paise, {
  String account = 'bank',
  AccountType type = AccountType.bank,
  EntryDirection direction = EntryDirection.credit,
  String? source,
  String? category,
  YearMonth? month,
  int count = 1,
}) => LedgerFact(
  accountId: account,
  accountType: type,
  kind: kind,
  direction: direction,
  incomeSourceId: source,
  categoryId: category,
  month: month ?? _jan,
  amount: Money(paise),
  count: count,
);

FactSet _set(List<LedgerFact> facts, [ReportPeriod? period]) =>
    FactSet(period: period ?? _q1, facts: facts);

List<int> _paise(List<Money> values) => [for (final m in values) m.paise];

void main() {
  test('an empty fact set has no sources and zero month totals', () {
    final a = buildIncomeAnalysis(_set([]), ReportFlags.none);
    expect(a.sources, isEmpty);
    expect(a.months, [_jan, _feb, _mar]);
    expect(_paise(a.monthTotals), [0, 0, 0]);
    expect(a.total, Money.zero);
  });

  test(
    'two sources and a no-source entry: zero-filled, ordered, null last',
    () {
      final a = buildIncomeAnalysis(
        _set([
          _fact(TransactionKind.income, 100, source: 'b', month: _jan),
          _fact(TransactionKind.income, 500, source: 'b', month: _mar),
          _fact(TransactionKind.income, 400, source: 'a', month: _feb),
          _fact(TransactionKind.income, 9000, month: _jan, count: 3),
        ]),
        ReportFlags.none,
      );
      expect([for (final s in a.sources) s.incomeSourceId], ['b', 'a', null]);
      expect(_paise(a.sources[0].byMonth), [100, 0, 500]);
      expect(a.sources[0].total.paise, 600);
      expect(a.sources[0].count, 2);
      expect(_paise(a.sources[1].byMonth), [0, 400, 0]);
      expect(_paise(a.sources[2].byMonth), [9000, 0, 0]);
      expect(a.sources[2].count, 3);
      expect(_paise(a.monthTotals), [9100, 400, 500]);
      expect(a.total.paise, 10000);
    },
  );

  test('equal totals are ordered by source id ascending', () {
    final a = buildIncomeAnalysis(
      _set([
        _fact(TransactionKind.income, 500, source: 'z'),
        _fact(TransactionKind.income, 500, source: 'm'),
        _fact(TransactionKind.income, 500, source: 'a'),
      ]),
      ReportFlags.none,
    );
    expect([for (final s in a.sources) s.incomeSourceId], ['a', 'm', 'z']);
  });

  test('only income facts count', () {
    final a = buildIncomeAnalysis(
      _set([
        _fact(TransactionKind.income, 1000, source: 's'),
        _fact(TransactionKind.reimbursement, 11, source: 's'),
        _fact(TransactionKind.refund, 12, source: 's'),
        _fact(TransactionKind.transfer, 13, source: 's'),
        _fact(TransactionKind.cardPayment, 14, source: 's'),
        _fact(TransactionKind.investment, 15, source: 's'),
        _fact(TransactionKind.adjustment, 16, source: 's'),
        _fact(TransactionKind.unclassified, 17, source: 's'),
        _fact(TransactionKind.expense, 18, source: 's'),
      ]),
      ReportFlags.none,
    );
    expect(a.total.paise, 1000);
    expect(a.sources.single.count, 1);
  });

  test('a source with only ignored kinds does not appear', () {
    final a = buildIncomeAnalysis(
      _set([_fact(TransactionKind.reimbursement, 11, source: 's')]),
      ReportFlags.none,
    );
    expect(a.sources, isEmpty);
  });

  test('a custom period from mid-January to mid-March has three months', () {
    final a = buildIncomeAnalysis(
      _set(
        [],
        ReportPeriod.custom(LocalDate(2024, 1, 15), LocalDate(2024, 3, 10)),
      ),
      ReportFlags.none,
    );
    expect(a.months, [_jan, _feb, _mar]);
    expect(a.monthTotals, hasLength(3));
  });

  test('a custom period across the FY boundary has two months', () {
    final a = buildIncomeAnalysis(
      _set([
        _fact(TransactionKind.income, 700, source: 's', month: _mar),
        _fact(
          TransactionKind.income,
          800,
          source: 's',
          month: YearMonth(2024, 4),
        ),
      ], ReportPeriod.custom(LocalDate(2024, 3, 1), LocalDate(2024, 4, 30))),
      ReportFlags.none,
    );
    expect(a.months, [_mar, YearMonth(2024, 4)]);
    expect(_paise(a.sources.single.byMonth), [700, 800]);
  });

  test('income on a credit card account counts', () {
    final a = buildIncomeAnalysis(
      _set([
        _fact(
          TransactionKind.income,
          250,
          account: 'card',
          type: AccountType.creditCard,
          source: 's',
        ),
      ]),
      ReportFlags.none,
    );
    expect(a.total.paise, 250);
  });

  test('flags pass through and lists are unmodifiable', () {
    final flags = ReportFlags(unclassifiedCount: 2);
    final a = buildIncomeAnalysis(_set([]), flags);
    expect(a.flags, same(flags));
    expect(() => a.months.add(_jan), throwsUnsupportedError);
    expect(
      () => a.sources.add(
        IncomeSourceSeries(
          incomeSourceId: null,
          byMonth: const [],
          total: Money.zero,
          count: 0,
        ),
      ),
      throwsUnsupportedError,
    );
    expect(() => a.monthTotals.add(Money.zero), throwsUnsupportedError);
  });

  test('the total equals the Income & Expenditure income', () {
    final facts = _set([
      _fact(TransactionKind.income, 1234, source: 'a', category: 'c1'),
      _fact(TransactionKind.income, 4321, source: 'a', month: _feb),
      _fact(TransactionKind.income, 99),
      _fact(TransactionKind.expense, 700, direction: EntryDirection.debit),
      _fact(TransactionKind.refund, 70),
      _fact(TransactionKind.reimbursement, 7),
      _fact(TransactionKind.investment, 5, direction: EntryDirection.debit),
    ]);
    final analysis = buildIncomeAnalysis(facts, ReportFlags.none);
    final statement = buildIncomeExpenditure(facts, ReportFlags.none);
    expect(analysis.total, statement.income);
    expect(analysis.sources.length, 2);
  });

  test('an overflowing sum throws ReportException', () {
    expect(
      () => buildIncomeAnalysis(
        _set([
          _fact(TransactionKind.income, 9223372036854775807, source: 'a'),
          _fact(TransactionKind.income, 9223372036854775807, source: 'b'),
        ]),
        ReportFlags.none,
      ),
      throwsA(isA<ReportException>()),
    );
  });
}
