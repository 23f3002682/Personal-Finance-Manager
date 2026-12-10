import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:expense_manager/features/reports/domain/holding_growth.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

var _count = 0;

InvestmentTxn _txn(LocalDate date, InvestmentTxnType type, [int? amount]) =>
    InvestmentTxn(
      id: 'tx-${++_count}',
      holdingId: 'h',
      date: date,
      type: type,
      amount: amount == null ? null : Money(amount),
      source: TxnSource.manual,
    );

HoldingValue _value(
  int? paise, {
  bool stale = false,
  bool estimate = false,
  ValueBasis basis = ValueBasis.nav,
}) => HoldingValue(
  value: paise == null ? null : Money(paise),
  asOf: null,
  basis: paise == null ? ValueBasis.unknown : basis,
  stale: stale,
  estimate: estimate,
);

PortfolioValue _total(List<HoldingValue> values) =>
    totalOf([for (final v in values) (categoryId: 'equity_mf', value: v)]);

final _jan = LocalDate(2024, 1, 31);
const _buy = InvestmentTxnType.buy;

void main() {
  group('growthDates', () {
    test('month ends, and today for the current month (leap February)', () {
      expect(
        growthDates(
          YearMonth(2024, 1),
          YearMonth(2024, 3),
          LocalDate(2024, 3, 15),
        ),
        [
          LocalDate(2024, 1, 31),
          LocalDate(2024, 2, 29),
          LocalDate(2024, 3, 15),
        ],
      );
    });

    test('past months only end on their last day; across a year end', () {
      expect(
        growthDates(
          YearMonth(2023, 12),
          YearMonth(2024, 1),
          LocalDate(2024, 3, 15),
        ),
        [LocalDate(2023, 12, 31), LocalDate(2024, 1, 31)],
      );
    });

    test('one month: today when it is the current month', () {
      expect(
        growthDates(
          YearMonth(2024, 3),
          YearMonth(2024, 3),
          LocalDate(2024, 3, 1),
        ),
        [LocalDate(2024, 3, 1)],
      );
    });

    test('last after today\'s month → ArgumentError', () {
      expect(
        () => growthDates(
          YearMonth(2024, 1),
          YearMonth(2024, 4),
          LocalDate(2024, 3, 31),
        ),
        throwsArgumentError,
      );
    });

    test('first after last → ArgumentError', () {
      expect(
        () => growthDates(
          YearMonth(2024, 2),
          YearMonth(2024, 1),
          LocalDate(2024, 3, 31),
        ),
        throwsArgumentError,
      );
    });
  });

  group('growthPoint', () {
    test('value and flags from the value; invested up to the date', () {
      final p = growthPoint(
        date: _jan,
        value: _value(1500, stale: true, estimate: true),
        txns: [
          _txn(LocalDate(2024, 1, 10), _buy, 1000),
          _txn(LocalDate(2024, 1, 31), InvestmentTxnType.sell, 300),
          _txn(LocalDate(2024, 2, 1), _buy, 9999),
        ],
      );
      expect(p.date, _jan);
      expect(p.value, const Money(1500));
      expect(p.stale, isTrue);
      expect(p.estimate, isTrue);
      expect(p.invested, const Money(700));
    });

    test('unknown value stays null; incomplete cost → invested null', () {
      final p = growthPoint(
        date: _jan,
        value: _value(null),
        txns: [_txn(LocalDate(2024, 1, 10), InvestmentTxnType.opening)],
      );
      expect(p.value, isNull);
      expect(p.invested, isNull);
    });

    test('netInvested beyond 64 bits → ReportException(overflow)', () {
      const big = 5000000000000000000;
      expect(
        () => growthPoint(
          date: _jan,
          value: _value(1),
          txns: [
            _txn(LocalDate(2024, 1, 10), _buy, big),
            _txn(LocalDate(2024, 1, 11), _buy, big),
          ],
        ),
        throwsA(
          isA<ReportException>().having(
            (e) => e.code,
            'code',
            ReportErrorCode.overflow,
          ),
        ),
      );
    });

    test('a cost gap after the date does not count', () {
      final p = growthPoint(
        date: _jan,
        value: _value(100),
        txns: [
          _txn(LocalDate(2024, 1, 10), _buy, 100),
          _txn(LocalDate(2024, 2, 10), InvestmentTxnType.adjustAdd),
        ],
      );
      expect(p.invested, const Money(100));
    });
  });

  group('portfolioGrowthPoint', () {
    final complete = [_txn(LocalDate(2024, 1, 2), _buy, 400)];
    final other = [_txn(LocalDate(2024, 1, 3), _buy, 600)];

    test('sums the known total and every holding\'s net invested', () {
      final p = portfolioGrowthPoint(
        date: _jan,
        total: _total([_value(500, stale: true), _value(700)]),
        txnsPerHolding: [complete, other],
      );
      expect(p.value, const Money(1200));
      expect(p.stale, isTrue);
      expect(p.estimate, isFalse);
      expect(p.invested, const Money(1000));
    });

    test('an unknown member → value null', () {
      final p = portfolioGrowthPoint(
        date: _jan,
        total: _total([_value(500), _value(null)]),
        txnsPerHolding: [complete, other],
      );
      expect(p.value, isNull);
      expect(p.invested, const Money(1000));
    });

    test('a cost-incomplete holding → invested null', () {
      final p = portfolioGrowthPoint(
        date: _jan,
        total: _total([_value(500, estimate: true)]),
        txnsPerHolding: [
          complete,
          [_txn(LocalDate(2024, 1, 5), InvestmentTxnType.adjustAdd)],
        ],
      );
      expect(p.value, const Money(500));
      expect(p.estimate, isTrue);
      expect(p.invested, isNull);
    });

    test('no holdings → value and invested 0', () {
      final p = portfolioGrowthPoint(
        date: _jan,
        total: _total([]),
        txnsPerHolding: [],
      );
      expect(p.value, Money.zero);
      expect(p.invested, Money.zero);
    });
  });
}
