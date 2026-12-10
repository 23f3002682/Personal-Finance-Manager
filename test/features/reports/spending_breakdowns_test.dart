import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/spending_breakdowns.dart';
import 'package:flutter_test/flutter_test.dart';

final _period = ReportPeriod.month(YearMonth(2024, 3));

MerchantFact _m(
  String? merchant,
  int paise, {
  TransactionKind kind = TransactionKind.expense,
  AccountType account = AccountType.bank,
  EntryDirection direction = EntryDirection.debit,
  int count = 1,
}) => MerchantFact(
  merchant: merchant,
  accountType: account,
  kind: kind,
  direction: direction,
  amount: Money(paise),
  count: count,
);

TagFact _t(
  String tagId,
  int paise, {
  TransactionKind kind = TransactionKind.expense,
  AccountType account = AccountType.bank,
  EntryDirection direction = EntryDirection.debit,
  int count = 1,
}) => TagFact(
  tagId: tagId,
  accountType: account,
  kind: kind,
  direction: direction,
  amount: Money(paise),
  count: count,
);

MerchantSpending _merchants(
  List<MerchantFact> facts, {
  String? tagId,
  ReportFlags? flags,
}) => buildMerchantSpending(
  period: _period,
  facts: facts,
  flags: flags ?? ReportFlags.none,
  tagId: tagId,
);

TagSpending _tags(List<TagFact> facts) =>
    buildTagSpending(period: _period, facts: facts, flags: ReportFlags.none);

void main() {
  group('buildMerchantSpending', () {
    test('empty input has no lines and a zero total', () {
      final result = _merchants([]);
      expect(result.lines, isEmpty);
      expect(result.total, Money.zero);
    });

    test('carries the period, tag and flags', () {
      final flags = ReportFlags(unclassifiedCount: 2);
      final result = _merchants([_m('A', 100)], tagId: 't1', flags: flags);
      expect(result.period, _period);
      expect(result.tagId, 't1');
      expect(result.flags, same(flags));
    });

    test('the no-merchant line is last even when it is the largest', () {
      final result = _merchants([_m(null, 9000), _m('B', 100), _m('A', 200)]);
      expect(result.lines.map((l) => l.merchant), ['A', 'B', null]);
      expect(result.lines.last.amount, const Money(9000));
    });

    test('Swiggy and SWIGGY are two lines (exact text)', () {
      final result = _merchants([_m('Swiggy', 300), _m('SWIGGY', 200)]);
      expect(result.lines.map((l) => l.merchant), ['Swiggy', 'SWIGGY']);
      expect(result.total, const Money(500));
    });

    test('sorts by amount descending, then merchant ascending', () {
      final result = _merchants([
        _m('Zed', 500),
        _m('Amy', 500),
        _m('Big', 900),
        _m('Low', 100),
      ]);
      expect(result.lines.map((l) => l.merchant), ['Big', 'Amy', 'Zed', 'Low']);
    });

    test('groups several facts of one merchant and sums the counts', () {
      final result = _merchants([
        _m('Cafe', 1200, account: AccountType.creditCard, count: 2),
        _m('Cafe', 800, count: 1),
      ]);
      final line = result.lines.single;
      expect(line.amount, const Money(2000));
      expect(line.count, 3);
    });

    test('a refund above spending gives a negative line', () {
      final result = _merchants([
        _m('Shop', 100),
        _m(
          'Shop',
          500,
          kind: TransactionKind.refund,
          direction: EntryDirection.credit,
        ),
      ]);
      expect(result.lines.single.amount, const Money(-400));
      expect(result.total, const Money(-400));
    });

    test('expense 100 plus refund 100 lists a zero line', () {
      final result = _merchants([
        _m('Shop', 100),
        _m(
          'Shop',
          100,
          kind: TransactionKind.refund,
          direction: EntryDirection.credit,
        ),
      ]);
      expect(result.lines.single.amount, Money.zero);
      expect(result.lines.single.count, 2);
    });

    test('card payment, income and transfer facts create no line or count', () {
      final result = _merchants([
        _m('Card Co', 1000, kind: TransactionKind.cardPayment),
        _m(
          'Boss',
          5000,
          kind: TransactionKind.income,
          direction: EntryDirection.credit,
        ),
        _m(null, 700, kind: TransactionKind.transfer),
        _m('Shop', 300),
      ]);
      expect(result.lines.map((l) => l.merchant), ['Shop']);
      expect(result.lines.single.count, 1);
      expect(result.total, const Money(300));
    });

    test('total equals the sum over the lines', () {
      final result = _merchants([
        _m('A', 700),
        _m(null, 300),
        _m(
          'B',
          1000,
          kind: TransactionKind.refund,
          direction: EntryDirection.credit,
        ),
      ]);
      expect(result.lines.map((l) => l.amount).total, result.total);
      expect(result.total, const Money(0));
    });

    test('lines are unmodifiable', () {
      final result = _merchants([_m('A', 1)]);
      expect(
        () => result.lines.add(
          MerchantSpend(merchant: 'x', amount: Money.zero, count: 1),
        ),
        throwsUnsupportedError,
      );
    });
  });

  group('buildTagSpending', () {
    test('empty input has no lines', () {
      expect(_tags([]).lines, isEmpty);
    });

    test('the same entry is counted under two tags, with no total', () {
      final result = _tags([
        _t('t-trip', 1200, account: AccountType.creditCard),
        _t('t-food', 1200, account: AccountType.creditCard),
      ]);
      expect(result.lines.map((l) => (l.tagId, l.amount, l.count)), [
        ('t-food', const Money(1200), 1),
        ('t-trip', const Money(1200), 1),
      ]);
    });

    test('non-spending facts create no line', () {
      final result = _tags([
        _t('t1', 500, kind: TransactionKind.cardPayment),
        _t('t2', 500, kind: TransactionKind.income),
        _t('t3', 500, kind: TransactionKind.investment),
      ]);
      expect(result.lines, isEmpty);
    });

    test('refunds net down, zero lines stay, order is amount then tag id', () {
      final result = _tags([
        _t('b', 100),
        _t('a', 100),
        _t('z', 300),
        _t('r', 100),
        _t(
          'r',
          100,
          kind: TransactionKind.refund,
          direction: EntryDirection.credit,
        ),
        _t(
          'n',
          900,
          kind: TransactionKind.refund,
          direction: EntryDirection.credit,
        ),
      ]);
      expect(result.lines.map((l) => (l.tagId, l.amount.paise)), [
        ('z', 300),
        ('a', 100),
        ('b', 100),
        ('r', 0),
        ('n', -900),
      ]);
      expect(result.lines.firstWhere((l) => l.tagId == 'r').count, 2);
    });

    test('lines are unmodifiable', () {
      final result = _tags([_t('a', 1)]);
      expect(
        () => result.lines.add(
          TagSpend(tagId: 'x', amount: Money.zero, count: 1),
        ),
        throwsUnsupportedError,
      );
    });
  });

  group('validation', () {
    test('invalid merchant facts throw ArgumentError', () {
      expect(() => _m('  ', 100), throwsArgumentError);
      expect(() => _m('A', 0), throwsArgumentError);
      expect(() => _m('A', -5), throwsArgumentError);
      expect(() => _m('A', 100, count: 0), throwsArgumentError);
    });

    test('invalid tag facts throw ArgumentError', () {
      expect(() => _t('', 100), throwsArgumentError);
      expect(() => _t(' ', 100), throwsArgumentError);
      expect(() => _t('a', 0), throwsArgumentError);
      expect(() => _t('a', 100, count: 0), throwsArgumentError);
    });

    test('exception text does not carry the values', () {
      try {
        _m('   ', 100);
        fail('expected an ArgumentError');
      } on ArgumentError catch (e) {
        expect(e.toString(), isNot(contains('   ')));
      }
    });
  });
}
