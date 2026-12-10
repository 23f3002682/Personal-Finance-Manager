import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _T = InvestmentTxnType;
typedef _M = ValuationMethod;
typedef _P = TxnShapeProblem;
typedef _H = HoldingTermsProblem;

const _max = 9223372036854775807;

Matcher _unknown(String message, String input) => throwsA(
  isA<ArgumentError>()
      .having((e) => e.message, 'message', message)
      .having(
        (e) => e.toString(),
        'text',
        input.isEmpty ? anything : isNot(contains(input)),
      ),
);

void main() {
  group('wire codes', () {
    test('every enum lists exactly these wire values, in this order', () {
      expect(AssetClass.values.map((v) => v.wire), [
        'equity',
        'debt',
        'hybrid',
        'gold',
        'realEstate',
        'cash',
        'other',
      ]);
      expect(ValuationMethod.values.map((v) => v.wire), [
        'nav',
        'price',
        'manual',
        'fd_accrual',
        'principal',
      ]);
      expect(InvestmentTxnType.values.map((v) => v.wire), [
        'buy',
        'sip',
        'sell',
        'switch_in',
        'switch_out',
        'dividend_reinvest',
        'dividend_payout',
        'interest',
        'maturity',
        'charge',
        'opening',
        'adjust_add',
        'adjust_remove',
      ]);
      expect(TxnSource.values.map((v) => v.wire), ['manual', 'cas']);
      expect(Compounding.values.map((v) => v.wire), ['quarterly', 'none']);
      expect(FdPayout.values.map((v) => v.wire), ['cumulative', 'payout']);
      expect(CasType.values.map((v) => v.wire), ['rta', 'depository']);
      expect(CasBatchStatus.values.map((v) => v.wire), ['committed', 'undone']);
      expect(PriceSource.values.map((v) => v.wire), [
        'amfi',
        'bse',
        'nse',
        'cas',
      ]);
      expect(UnitEffect.values, [
        UnitEffect.add,
        UnitEffect.remove,
        UnitEffect.none,
      ]);
      expect(CashEffect.values, [
        CashEffect.outflow,
        CashEffect.inflow,
        CashEffect.none,
        CashEffect.optionalOutflow,
      ]);
    });

    test('fromWire round-trips every value', () {
      for (final v in AssetClass.values) {
        expect(AssetClass.fromWire(v.wire), v);
      }
      for (final v in ValuationMethod.values) {
        expect(ValuationMethod.fromWire(v.wire), v);
      }
      for (final v in InvestmentTxnType.values) {
        expect(InvestmentTxnType.fromWire(v.wire), v);
      }
      for (final v in TxnSource.values) {
        expect(TxnSource.fromWire(v.wire), v);
      }
      for (final v in Compounding.values) {
        expect(Compounding.fromWire(v.wire), v);
      }
      for (final v in FdPayout.values) {
        expect(FdPayout.fromWire(v.wire), v);
      }
      for (final v in CasType.values) {
        expect(CasType.fromWire(v.wire), v);
      }
      for (final v in CasBatchStatus.values) {
        expect(CasBatchStatus.fromWire(v.wire), v);
      }
      for (final v in PriceSource.values) {
        expect(PriceSource.fromWire(v.wire), v);
      }
    });

    test('unknown wire text throws a fixed message without the input', () {
      for (final bad in ['BUY', '', ' buy', 'secret-input-xyz']) {
        expect(
          () => InvestmentTxnType.fromWire(bad),
          _unknown('Unknown transaction type.', bad),
        );
      }
      const probe = 'secret-input-xyz';
      expect(
        () => AssetClass.fromWire(probe),
        _unknown('Unknown asset class.', probe),
      );
      expect(
        () => AssetClass.fromWire('real_estate'),
        _unknown('Unknown asset class.', 'real_estate'),
      );
      expect(
        () => ValuationMethod.fromWire('fdAccrual'),
        _unknown('Unknown valuation method.', 'fdAccrual'),
      );
      expect(
        () => TxnSource.fromWire(probe),
        _unknown('Unknown transaction source.', probe),
      );
      expect(
        () => Compounding.fromWire(probe),
        _unknown('Unknown compounding.', probe),
      );
      expect(
        () => FdPayout.fromWire(probe),
        _unknown('Unknown payout.', probe),
      );
      expect(
        () => CasType.fromWire(probe),
        _unknown('Unknown CAS type.', probe),
      );
      expect(
        () => CasBatchStatus.fromWire(probe),
        _unknown('Unknown CAS batch status.', probe),
      );
      expect(
        () => PriceSource.fromWire('manual'),
        _unknown('Unknown price source.', 'manual'),
      );
    });

    test('usesUnits is true only for nav and price', () {
      expect(ValuationMethod.values.where((m) => m.usesUnits), [
        ValuationMethod.nav,
        ValuationMethod.price,
      ]);
    });

    test('unit and cash effects of all 13 types', () {
      const table = <_T, (UnitEffect, int, CashEffect)>{
        _T.buy: (UnitEffect.add, 1, CashEffect.outflow),
        _T.sip: (UnitEffect.add, 1, CashEffect.outflow),
        _T.sell: (UnitEffect.remove, -1, CashEffect.inflow),
        _T.switchIn: (UnitEffect.add, 1, CashEffect.outflow),
        _T.switchOut: (UnitEffect.remove, -1, CashEffect.inflow),
        _T.dividendReinvest: (UnitEffect.add, 1, CashEffect.none),
        _T.dividendPayout: (UnitEffect.none, 0, CashEffect.inflow),
        _T.interest: (UnitEffect.none, 0, CashEffect.inflow),
        _T.maturity: (UnitEffect.remove, -1, CashEffect.inflow),
        _T.charge: (UnitEffect.none, 0, CashEffect.outflow),
        _T.opening: (UnitEffect.add, 1, CashEffect.optionalOutflow),
        _T.adjustAdd: (UnitEffect.add, 1, CashEffect.none),
        _T.adjustRemove: (UnitEffect.remove, -1, CashEffect.none),
      };
      expect(table.keys, unorderedEquals(InvestmentTxnType.values));
      for (final MapEntry(key: type, value: (units, sign, cash))
          in table.entries) {
        expect(type.units, units, reason: type.name);
        expect(type.unitSign, sign, reason: type.name);
        expect(type.cash, cash, reason: type.name);
      }
    });
  });

  group('txnShapeProblem', () {
    _P? shape(_M method, _T type, {int? units, int? price, int? amount}) =>
        txnShapeProblem(
          method: method,
          type: type,
          unitsMicro: units,
          priceMicro: price,
          amountPaise: amount,
        );

    test('one valid shape per type on nav', () {
      const ok = <_T, ({int? units, int? price, int? amount})>{
        _T.buy: (units: 1000000, price: 10000000, amount: 1000),
        _T.sip: (units: 1000000, price: null, amount: 1000),
        _T.sell: (units: 1000000, price: 10000000, amount: 1000),
        _T.switchIn: (units: 1000000, price: 10000000, amount: 1000),
        _T.switchOut: (units: 1000000, price: 10000000, amount: 1000),
        _T.dividendReinvest: (units: 1000000, price: 10000000, amount: null),
        _T.dividendPayout: (units: null, price: null, amount: 500),
        _T.interest: (units: null, price: null, amount: 500),
        _T.maturity: (units: 1000000, price: null, amount: 1000),
        _T.charge: (units: null, price: null, amount: 20),
        _T.opening: (units: 1000000, price: 10000000, amount: 1000),
        _T.adjustAdd: (units: 1000000, price: null, amount: null),
        _T.adjustRemove: (units: 1000000, price: null, amount: null),
      };
      expect(ok.keys, unorderedEquals(InvestmentTxnType.values));
      for (final MapEntry(key: type, value: f) in ok.entries) {
        expect(
          shape(_M.nav, type, units: f.units, price: f.price, amount: f.amount),
          isNull,
          reason: type.name,
        );
      }
    });

    test('opening: amount optional, units only on unit methods', () {
      expect(shape(_M.nav, _T.opening, units: 1000000), isNull);
      expect(shape(_M.principal, _T.opening, amount: 5000000), isNull);
      expect(shape(_M.principal, _T.opening), isNull);
      expect(shape(_M.nav, _T.opening), _P.unitsRequired);
    });

    test('typeNotAllowed comes first on unitless methods', () {
      expect(shape(_M.manual, _T.adjustAdd), _P.typeNotAllowed);
      expect(shape(_M.manual, _T.adjustAdd, units: 1000000), _P.typeNotAllowed);
      for (final method in [_M.manual, _M.fdAccrual, _M.principal]) {
        for (final type in [
          _T.switchIn,
          _T.switchOut,
          _T.dividendReinvest,
          _T.adjustAdd,
          _T.adjustRemove,
        ]) {
          expect(
            shape(method, type, amount: 100),
            _P.typeNotAllowed,
            reason: '${method.name} ${type.name}',
          );
        }
      }
    });

    test('units rules', () {
      expect(
        shape(_M.fdAccrual, _T.buy, units: 1000000, amount: 100),
        _P.unitsNotAllowed,
      );
      expect(
        shape(_M.nav, _T.dividendPayout, units: 1000000, amount: 100),
        _P.unitsNotAllowed,
      );
      expect(shape(_M.price, _T.maturity, amount: 100), _P.unitsRequired);
      expect(shape(_M.nav, _T.buy, units: 0, amount: 100), _P.unitsNotPositive);
      expect(
        shape(_M.nav, _T.buy, units: -1, amount: 100),
        _P.unitsNotPositive,
      );
    });

    test('price rules', () {
      expect(
        shape(_M.manual, _T.buy, price: 1000000, amount: 100),
        _P.priceNotAllowed,
      );
      expect(
        shape(_M.nav, _T.interest, price: 1000000, amount: 100),
        _P.priceNotAllowed,
      );
      expect(
        shape(_M.nav, _T.buy, units: 1000000, price: 0, amount: 100),
        _P.priceNotPositive,
      );
      expect(
        shape(_M.nav, _T.buy, units: 1000000, price: -1, amount: 100),
        _P.priceNotPositive,
      );
      expect(shape(_M.price, _T.sell, units: 1000000, amount: 100), isNull);
    });

    test('amount rules', () {
      expect(shape(_M.nav, _T.buy, units: 1000000), _P.amountRequired);
      expect(shape(_M.manual, _T.sell), _P.amountRequired);
      expect(
        shape(_M.nav, _T.adjustAdd, units: 1000000, amount: 100),
        _P.amountNotAllowed,
      );
      expect(
        shape(_M.nav, _T.dividendReinvest, units: 1000000, amount: 0),
        _P.amountNotAllowed,
      );
      expect(shape(_M.nav, _T.charge, amount: 0), isNull);
      expect(
        shape(_M.nav, _T.buy, units: 1000000, amount: -1),
        _P.amountNegative,
      );
      expect(shape(_M.principal, _T.opening, amount: -1), _P.amountNegative);
    });

    test('unitless methods: deposits and money returned carry no units', () {
      for (final method in [_M.manual, _M.fdAccrual, _M.principal]) {
        for (final type in [_T.buy, _T.sip, _T.sell, _T.maturity]) {
          expect(
            shape(method, type, amount: 100000),
            isNull,
            reason: '${method.name} ${type.name}',
          );
        }
      }
      expect(shape(_M.principal, _T.maturity, amount: 100000), isNull);
    });
  });

  group('holdingTermsProblem', () {
    final maturity = LocalDate(2027, 3, 31);

    _H? terms(
      _M method, {
      int? rate,
      Compounding? compounding,
      FdPayout? payout,
      LocalDate? maturityDate,
    }) => holdingTermsProblem(
      method: method,
      rateBp: rate,
      compounding: compounding,
      payout: payout,
      maturityDate: maturityDate,
    );

    test('fdAccrual needs cumulative terms and a maturity date', () {
      expect(
        terms(
          _M.fdAccrual,
          rate: 725,
          compounding: Compounding.quarterly,
          payout: FdPayout.cumulative,
          maturityDate: maturity,
        ),
        isNull,
      );
      expect(
        terms(
          _M.fdAccrual,
          rate: 725,
          compounding: Compounding.quarterly,
          payout: FdPayout.cumulative,
        ),
        _H.maturityRequired,
      );
      expect(
        terms(
          _M.fdAccrual,
          rate: 725,
          compounding: Compounding.quarterly,
          payout: FdPayout.payout,
          maturityDate: maturity,
        ),
        _H.cumulativeRequired,
      );
      expect(terms(_M.fdAccrual, maturityDate: maturity), _H.termsRequired);
      expect(terms(_M.fdAccrual), _H.termsRequired);
    });

    test('partial terms are rejected first', () {
      expect(terms(_M.fdAccrual, rate: 725), _H.partialTerms);
      expect(terms(_M.nav, rate: 725), _H.partialTerms);
      expect(
        terms(
          _M.principal,
          compounding: Compounding.none,
          payout: FdPayout.payout,
        ),
        _H.partialTerms,
      );
      expect(terms(_M.manual, payout: FdPayout.cumulative), _H.partialTerms);
    });

    test('rate must be 1..10000 basis points', () {
      for (final rate in [0, 10001, -1]) {
        expect(
          terms(
            _M.fdAccrual,
            rate: rate,
            compounding: Compounding.quarterly,
            payout: FdPayout.cumulative,
            maturityDate: maturity,
          ),
          _H.rateOutOfRange,
          reason: '$rate',
        );
      }
      for (final rate in [1, 10000]) {
        expect(
          terms(
            _M.fdAccrual,
            rate: rate,
            compounding: Compounding.none,
            payout: FdPayout.cumulative,
            maturityDate: maturity,
          ),
          isNull,
          reason: '$rate',
        );
      }
    });

    test('principal: no terms, or payout terms only', () {
      expect(terms(_M.principal, maturityDate: maturity), isNull);
      expect(terms(_M.principal), isNull);
      expect(
        terms(
          _M.principal,
          rate: 700,
          compounding: Compounding.quarterly,
          payout: FdPayout.payout,
          maturityDate: maturity,
        ),
        isNull,
      );
      expect(
        terms(
          _M.principal,
          rate: 700,
          compounding: Compounding.quarterly,
          payout: FdPayout.cumulative,
        ),
        _H.payoutRequired,
      );
    });

    test('nav, price and manual carry no terms, but may carry a maturity', () {
      for (final method in [_M.nav, _M.price, _M.manual]) {
        expect(
          terms(
            method,
            rate: 700,
            compounding: Compounding.none,
            payout: FdPayout.payout,
          ),
          _H.termsNotAllowed,
          reason: method.name,
        );
        expect(terms(method), isNull, reason: method.name);
        expect(terms(method, maturityDate: maturity), isNull);
      }
    });
  });

  group('firstNegativeUnitsDate', () {
    final d1 = LocalDate(2024, 1, 1);
    final d2 = LocalDate(2024, 1, 2);
    final d3 = LocalDate(2024, 1, 3);

    UnitMovement mv(LocalDate date, _T type, int? units) =>
        (date: date, type: type, unitsMicro: units);

    test('empty → null', () {
      expect(firstNegativeUnitsDate(const []), isNull);
    });

    test('buy then sell everything the same day → null (zero is fine)', () {
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.buy, 10000000),
          mv(d1, _T.sell, 10000000),
        ]),
        isNull,
      );
    });

    test('a sell listed before a buy on the same date → null', () {
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.sell, 10000000),
          mv(d1, _T.buy, 10000000),
        ]),
        isNull,
      );
    });

    test('sell one day before the buy → the sell date', () {
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.sell, 10000000),
          mv(d2, _T.buy, 10000000),
        ]),
        d1,
      );
    });

    test('buy 10, sell 4, sell 7 → the second sell date, in any order', () {
      final movements = [
        mv(d1, _T.buy, 10000000),
        mv(d2, _T.sell, 4000000),
        mv(d3, _T.sell, 7000000),
      ];
      expect(firstNegativeUnitsDate(movements), d3);
      expect(firstNegativeUnitsDate(movements.reversed), d3);
    });

    test('unitless types and NULL units are ignored', () {
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.buy, 1000000),
          mv(d1, _T.dividendPayout, null),
          mv(d2, _T.charge, null),
          mv(d2, _T.interest, 5000000),
          mv(d2, _T.sell, null),
          mv(d3, _T.sell, 1000000),
        ]),
        isNull,
      );
    });

    test('adjustRemove counts as a removal', () {
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.adjustAdd, 1000000),
          mv(d2, _T.adjustRemove, 1000001),
        ]),
        d2,
      );
    });

    test('29 Feb 2024 is a valid date', () {
      final leap = LocalDate(2024, 2, 29);
      expect(
        firstNegativeUnitsDate([
          mv(LocalDate(2024, 2, 28), _T.buy, 1000000),
          mv(leap, _T.maturity, 2000000),
        ]),
        leap,
      );
    });

    test('intermediate totals above 64 bits do not crash', () {
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.buy, _max),
          mv(d1, _T.buy, _max),
          mv(d2, _T.sell, _max),
          mv(d2, _T.sell, _max),
        ]),
        isNull,
      );
      expect(
        firstNegativeUnitsDate([
          mv(d1, _T.buy, _max),
          mv(d2, _T.buy, _max),
          mv(d3, _T.sell, _max),
          mv(d3, _T.sell, _max),
          mv(d3, _T.sell, 1),
        ]),
        d3,
      );
    });
  });
}
