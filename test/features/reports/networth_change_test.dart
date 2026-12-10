import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balance_change.dart';
import 'package:expense_manager/features/reports/domain/balance_sheet.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/income_expenditure.dart';
import 'package:expense_manager/features/reports/domain/networth_change.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _maxPaise = 9223372036854775807;

final _feb = ReportPeriod.month(YearMonth(2024, 2));
final _jan31 = LocalDate(2024, 1, 31);
final _feb29 = LocalDate(2024, 2, 29);

InvestmentTxn _txn(
  InvestmentTxnType type, {
  int? amount,
  String? units,
  String? price,
}) => InvestmentTxn(
  id: 't-1',
  holdingId: 'h-1',
  date: LocalDate(2024, 2, 10),
  type: type,
  units: units == null ? null : Units.tryParse(units),
  price: price == null ? null : UnitPrice.tryParse(price),
  amount: amount == null ? null : Money(amount),
  source: TxnSource.manual,
);

BalanceSheet _sheet(
  LocalDate date, {
  required int accounts,
  required int holdings,
  bool unknown = false,
  bool stale = false,
  bool estimate = false,
  ({int incomplete, int missing}) gaps = (incomplete: 0, missing: 0),
}) => buildBalanceSheet(
  date: date,
  balances: [
    PeriodBalance(
      accountId: 'a-bank',
      accountType: AccountType.bank,
      openingDate: LocalDate(2020, 1, 1),
      configuredOpening: Money.zero,
      opening: Money(accounts),
      closing: Money(accounts),
    ),
  ],
  portfolio: PortfolioValue(
    knownTotal: Money(holdings),
    byCategory: const {},
    categoriesWithUnknown: const [],
    unknownCount: unknown ? 1 : 0,
    hasStale: stale,
    hasEstimate: estimate,
  ),
  holdingValues: const [],
  statementGaps: gaps,
);

IncomeExpenditure _ie(ReportPeriod period, {ReportFlags? flags}) =>
    IncomeExpenditure(
      period: period,
      incomeLines: const [],
      income: const Money(40000),
      expenditureLines: const [],
      expenditure: const Money(30000),
      reimbursements: Money.zero,
      reimbursementCount: 0,
      saved: const Money(10000),
      flags: flags ?? ReportFlags.none,
    );

BalanceChange _bc(ReportPeriod period, {ReportFlags? flags}) => BalanceChange(
  period: period,
  opening: Money.zero,
  closing: Money.zero,
  saved: const Money(10000),
  adjustments: const Money(100),
  unclassified: const Money(-200),
  inTransit: const Money(300),
  netInvested: const Money(15000),
  openingAdded: const Money(3000),
  flags: flags ?? ReportFlags.none,
);

PeriodBalance _opened(String id, LocalDate on, int configured) => PeriodBalance(
  accountId: id,
  accountType: AccountType.wallet,
  openingDate: on,
  configuredOpening: Money(configured),
  opening: on == _feb.from ? Money(configured) : Money.zero,
  closing: Money(configured),
);

final _balances = [
  _opened('a-from', LocalDate(2024, 2, 1), 5000),
  _opened('a-later', LocalDate(2024, 2, 15), 3000),
];

NetWorthChange _build({
  ReportPeriod? period,
  BalanceSheet? opening,
  BalanceSheet? closing,
  IncomeExpenditure? ie,
  BalanceChange? bc,
  Money? addedWithoutCost = const Money(7000),
}) => buildNetWorthChange(
  period: period ?? _feb,
  opening: opening ?? _sheet(_jan31, accounts: 100000, holdings: 50000),
  closing: closing ?? _sheet(_feb29, accounts: 120000, holdings: 80000),
  incomeExpenditure: ie ?? _ie(_feb),
  balanceChange: bc ?? _bc(_feb),
  balances: _balances,
  capitalFlows: const Money(12000),
  addedWithoutCost: addedWithoutCost,
);

void main() {
  group('savingsRateBp', () {
    int? rate(int saved, int income) =>
        savingsRateBp(saved: Money(saved), income: Money(income));

    test('income zero or negative → not available', () {
      expect(rate(100, 0), isNull);
      expect(rate(100, -1), isNull);
    });

    test('rounds half away from zero', () {
      expect(rate(30000, 50000), 6000);
      expect(rate(1, 3), 3333);
      expect(rate(2, 3), 6667);
      expect(rate(1, 20000), 1);
      expect(rate(-1, 20000), -1);
      expect(rate(-50000, 100000), -5000);
      expect(rate(77777, 77777), 10000);
    });

    test('a rate outside 64 bits → overflow', () {
      expect(
        () => rate(_maxPaise, 1),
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

  group('capitalFlowOf', () {
    test('every transaction type is decided', () {
      const expected = {
        InvestmentTxnType.buy: 1000,
        InvestmentTxnType.sip: 1000,
        InvestmentTxnType.switchIn: 1000,
        InvestmentTxnType.charge: 1000,
        InvestmentTxnType.opening: 1000,
        InvestmentTxnType.sell: -1000,
        InvestmentTxnType.switchOut: -1000,
        InvestmentTxnType.maturity: -1000,
        InvestmentTxnType.dividendReinvest: 0,
        InvestmentTxnType.dividendPayout: 0,
        InvestmentTxnType.interest: 0,
        InvestmentTxnType.adjustAdd: 0,
        InvestmentTxnType.adjustRemove: 0,
      };
      expect(expected.keys.toSet(), InvestmentTxnType.values.toSet());
      for (final type in InvestmentTxnType.values) {
        expect(
          capitalFlowOf(_txn(type, amount: 1000)),
          Money(expected[type]!),
          reason: type.name,
        );
      }
    });

    test('a missing amount on a cash type is an invalid row', () {
      for (final type in const [
        InvestmentTxnType.buy,
        InvestmentTxnType.sip,
        InvestmentTxnType.switchIn,
        InvestmentTxnType.charge,
        InvestmentTxnType.sell,
        InvestmentTxnType.switchOut,
        InvestmentTxnType.maturity,
      ]) {
        expect(() => capitalFlowOf(_txn(type)), throwsStateError);
      }
    });

    test('opening with and without an amount', () {
      final type = InvestmentTxnType.opening;
      expect(capitalFlowOf(_txn(type, amount: 2500)), const Money(2500));
      expect(capitalFlowOf(_txn(type, units: '1')), Money.zero);
    });
  });

  group('isAddedWithoutCost', () {
    test('only amount-less openings and adjustments', () {
      for (final type in InvestmentTxnType.values) {
        final adjust =
            type == InvestmentTxnType.adjustAdd ||
            type == InvestmentTxnType.adjustRemove;
        expect(
          isAddedWithoutCost(_txn(type, amount: 1000)),
          adjust,
          reason: type.name,
        );
      }
      expect(isAddedWithoutCost(_txn(InvestmentTxnType.opening)), isTrue);
    });
  });

  group('unitAdditionValue', () {
    final price100 = UnitPrice.tryParse('100');

    test('units × price, negative for adjust_remove', () {
      final add = _txn(InvestmentTxnType.adjustAdd, units: '10');
      final remove = _txn(InvestmentTxnType.adjustRemove, units: '10');
      final opening = _txn(InvestmentTxnType.opening, units: '10');
      expect(unitAdditionValue(add, price100), const Money(100000));
      expect(unitAdditionValue(opening, price100), const Money(100000));
      expect(unitAdditionValue(remove, price100), const Money(-100000));
    });

    test('half a paisa rounds away from zero', () {
      final price = UnitPrice.tryParse('5000');
      final add = _txn(InvestmentTxnType.adjustAdd, units: '0.000001');
      final remove = _txn(InvestmentTxnType.adjustRemove, units: '0.000001');
      expect(unitAdditionValue(add, price), const Money(1));
      expect(unitAdditionValue(remove, price), const Money(-1));
    });

    test('an unknown price → unknown, never 0', () {
      final add = _txn(InvestmentTxnType.adjustAdd, units: '10');
      expect(unitAdditionValue(add, null), isNull);
    });

    test('a cost-bearing type or missing units throws', () {
      final buy = _txn(InvestmentTxnType.buy, units: '10', amount: 1000);
      expect(() => unitAdditionValue(buy, price100), throwsArgumentError);
      final noUnits = _txn(InvestmentTxnType.adjustAdd);
      expect(() => unitAdditionValue(noUnits, price100), throwsStateError);
    });
  });

  group('buildNetWorthChange', () {
    test('every line follows the rules; unexplained is returned as is', () {
      final result = _build();
      expect(result.period, _feb);
      expect(result.openingNetWorth, const Money(150000));
      expect(result.closingNetWorth, const Money(200000));
      expect(result.change, const Money(50000));
      expect(result.openingHoldings, const Money(50000));
      expect(result.closingHoldings, const Money(80000));
      expect(result.income, const Money(40000));
      expect(result.saved, const Money(10000));
      expect(result.savingsRateBp, 2500);
      // 80000 − 50000 − 12000 capital flows − 7000 added without cost.
      expect(result.market, const Money(11000));
      expect(result.capitalFlows, const Money(12000));
      expect(result.netInvestedLedger, const Money(15000));
      expect(result.adjustments, const Money(100));
      expect(result.unclassified, const Money(-200));
      expect(result.inTransit, const Money(300));
      expect(result.addedWithoutCost, const Money(7000));
      expect(result.investmentNotMatched, const Money(-3000));
      expect(result.other, const Money(12200));
      expect(result.unexplained, const Money(16800));
      expect(result.flags.isClean, isTrue);
    });

    test('accounts opened on `from` and later both count as added', () {
      expect(_build().openingAdded, const Money(8000));
    });

    test('mismatched dates or periods throw', () {
      final mar = ReportPeriod.month(YearMonth(2024, 3));
      final opening = _sheet(_jan31, accounts: 0, holdings: 0);
      final closing = _sheet(_feb29, accounts: 0, holdings: 0);
      expect(() => _build(opening: closing), throwsArgumentError);
      expect(() => _build(closing: opening), throwsArgumentError);
      expect(() => _build(ie: _ie(mar)), throwsArgumentError);
      expect(() => _build(bc: _bc(mar)), throwsArgumentError);
      final custom = ReportPeriod.custom(_feb.from, _feb.to);
      expect(() => _build(period: custom), throwsArgumentError);
    });

    test('an unknown addition → market, other, unexplained unknown', () {
      final result = _build(addedWithoutCost: null);
      expect(result.addedWithoutCost, isNull);
      expect(result.market, isNull);
      expect(result.other, isNull);
      expect(result.unexplained, isNull);
      expect(result.flags.unknownValues, isTrue);
      expect(result.investmentNotMatched, const Money(-3000));
    });

    test('an unknown value on the opening sheet only → market unknown', () {
      final result = _build(
        opening: _sheet(
          _jan31,
          accounts: 100000,
          holdings: 50000,
          unknown: true,
        ),
      );
      expect(result.market, isNull);
      expect(result.other, const Money(12200));
      expect(result.unexplained, isNull);
      expect(result.flags.unknownValues, isTrue);
    });

    test('an unknown value on the closing sheet only → market unknown', () {
      final result = _build(
        closing: _sheet(
          _feb29,
          accounts: 120000,
          holdings: 80000,
          unknown: true,
        ),
      );
      expect(result.market, isNull);
      expect(result.flags.unknownValues, isTrue);
    });

    test('statement counts come once from the statement; values OR', () {
      final statement = ReportFlags(
        unclassifiedCount: 2,
        incompleteStatementMonths: 1,
        missingStatementMonths: 3,
        inTransit: true,
      );
      final result = _build(
        ie: _ie(_feb, flags: statement),
        bc: _bc(_feb, flags: statement),
        opening: _sheet(
          _jan31,
          accounts: 100000,
          holdings: 50000,
          stale: true,
          gaps: (incomplete: 4, missing: 5),
        ),
        closing: _sheet(
          _feb29,
          accounts: 120000,
          holdings: 80000,
          estimate: true,
          gaps: (incomplete: 6, missing: 7),
        ),
      );
      expect(
        result.flags,
        ReportFlags(
          unclassifiedCount: 2,
          incompleteStatementMonths: 1,
          missingStatementMonths: 3,
          inTransit: true,
          staleValues: true,
          estimatedValues: true,
        ),
      );
    });

    test('a sum outside 64 bits → overflow', () {
      expect(
        () => _build(
          opening: _sheet(_jan31, accounts: -1, holdings: 0),
          closing: _sheet(_feb29, accounts: _maxPaise, holdings: 0),
        ),
        throwsA(isA<ReportException>()),
      );
    });
  });
}
