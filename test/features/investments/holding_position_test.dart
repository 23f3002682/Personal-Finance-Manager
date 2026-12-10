import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _T = InvestmentTxnType;

const _max = 9223372036854775807;

var _seq = 0;

InvestmentTxn _txn(
  String date,
  InvestmentTxnType type, {
  int? units,
  int? amount,
  String? id,
}) => InvestmentTxn(
  id: id ?? 't${_seq++}',
  holdingId: 'h1',
  date: LocalDate.parse(date),
  type: type,
  units: units == null ? null : Units(units),
  amount: amount == null ? null : Money(amount),
  source: TxnSource.manual,
);

LocalDate _d(String iso) => LocalDate.parse(iso);

CashFlow _flow(String date, int paise) => CashFlow(_d(date), Money(paise));

void main() {
  group('unitsOn', () {
    test('empty → zero', () {
      expect(unitsOn(const [], _d('2024-01-01')), Units.zero);
    });

    test('one buy', () {
      final txns = [_txn('2024-01-10', _T.buy, units: 12345000, amount: 100)];
      expect(unitsOn(txns, _d('2024-01-10')), const Units(12345000));
    });

    test('every add and remove type counts with its sign', () {
      final txns = [
        _txn('2024-01-01', _T.buy, units: 1000, amount: 1),
        _txn('2024-01-01', _T.sip, units: 2000, amount: 1),
        _txn('2024-01-01', _T.switchIn, units: 3000, amount: 1),
        _txn('2024-01-01', _T.dividendReinvest, units: 4000),
        _txn('2024-01-01', _T.opening, units: 5000),
        _txn('2024-01-01', _T.adjustAdd, units: 6000),
        _txn('2024-01-02', _T.sell, units: 100, amount: 1),
        _txn('2024-01-02', _T.switchOut, units: 200, amount: 1),
        _txn('2024-01-02', _T.adjustRemove, units: 300),
        _txn('2024-01-02', _T.maturity, units: 400, amount: 1),
      ];
      expect(unitsOn(txns, _d('2024-01-01')), const Units(21000));
      expect(unitsOn(txns, _d('2024-01-02')), const Units(20000));
    });

    test('dividend_payout, interest and charge are ignored', () {
      final txns = [
        _txn('2024-01-01', _T.buy, units: 1000, amount: 1),
        _txn('2024-01-02', _T.dividendPayout, amount: 5),
        _txn('2024-01-02', _T.interest, amount: 5),
        _txn('2024-01-02', _T.charge, amount: 5),
      ];
      expect(unitsOn(txns, _d('2024-01-02')), const Units(1000));
    });

    test('dated exactly d is included, dated after d is ignored', () {
      final txns = [
        _txn('2024-01-01', _T.buy, units: 1000, amount: 1),
        _txn('2024-01-05', _T.buy, units: 500, amount: 1),
        _txn('2024-01-06', _T.buy, units: 70, amount: 1),
      ];
      expect(unitsOn(txns, _d('2024-01-05')), const Units(1500));
      expect(unitsOn(txns, _d('2024-01-04')), const Units(1000));
    });

    test('leap day and FY boundary', () {
      final txns = [
        _txn('2024-02-29', _T.buy, units: 1000, amount: 1),
        _txn('2024-03-31', _T.buy, units: 200, amount: 1),
        _txn('2024-04-01', _T.sell, units: 50, amount: 1),
      ];
      expect(unitsOn(txns, _d('2024-02-28')), Units.zero);
      expect(unitsOn(txns, _d('2024-02-29')), const Units(1000));
      expect(unitsOn(txns, _d('2024-03-31')), const Units(1200));
      expect(unitsOn(txns, _d('2024-04-01')), const Units(1150));
    });

    test('input order does not matter', () {
      final txns = [
        _txn('2024-01-01', _T.buy, units: 1000, amount: 1),
        _txn('2024-01-03', _T.sell, units: 300, amount: 1),
        _txn('2024-01-02', _T.sip, units: 20, amount: 1),
      ];
      final d = _d('2024-01-03');
      expect(unitsOn(txns.reversed, d), unitsOn(txns, d));
      expect(unitsOn(txns.reversed, d), const Units(720));
    });

    test('totals past 64 bits mid-way come back without a crash', () {
      final txns = [
        _txn('2024-01-01', _T.buy, units: _max, amount: 1),
        _txn('2024-01-01', _T.buy, units: _max, amount: 1),
        _txn('2024-01-01', _T.sell, units: _max, amount: 1),
      ];
      expect(unitsOn(txns, _d('2024-01-01')), const Units(_max));
    });
  });

  group('cashFlows / netInvested', () {
    test('empty → [] and 0', () {
      expect(cashFlows(const []), isEmpty);
      expect(netInvested(const []), Money.zero);
    });

    test('SIP plus same-day stamp duty → one flow', () {
      final txns = [
        _txn('2024-01-05', _T.sip, units: 1000, amount: 250000),
        _txn('2024-01-05', _T.charge, amount: 125),
      ];
      expect(cashFlows(txns), [_flow('2024-01-05', -250125)]);
      expect(netInvested(txns), const Money(250125));
    });

    test('sell → positive', () {
      final txns = [_txn('2024-01-05', _T.sell, units: 10, amount: 999)];
      expect(cashFlows(txns), [_flow('2024-01-05', 999)]);
    });

    test('switch_out and switch_in on one date net out and are omitted', () {
      final txns = [
        _txn('2024-01-01', _T.buy, units: 1000, amount: 5000),
        _txn('2024-02-01', _T.switchOut, units: 1000, amount: 7000),
        _txn('2024-02-01', _T.switchIn, units: 3000, amount: 7000),
      ];
      expect(cashFlows(txns), [_flow('2024-01-01', -5000)]);
    });

    test('opening with an amount is an outflow; NULL is no flow', () {
      expect(
        cashFlows([_txn('2024-01-01', _T.opening, units: 1, amount: 400)]),
        [_flow('2024-01-01', -400)],
      );
      expect(cashFlows([_txn('2024-01-01', _T.opening, units: 1)]), isEmpty);
      expect(
        netInvested([_txn('2024-01-01', _T.opening, units: 1)]),
        Money.zero,
      );
    });

    test('adjust_add, adjust_remove and dividend_reinvest → no flow', () {
      final txns = [
        _txn('2024-01-01', _T.adjustAdd, units: 1),
        _txn('2024-01-02', _T.adjustRemove, units: 1),
        _txn('2024-01-03', _T.dividendReinvest, units: 1),
      ];
      expect(cashFlows(txns), isEmpty);
    });

    test('dividend_payout, interest and maturity → positive', () {
      final txns = [
        _txn('2024-01-01', _T.dividendPayout, amount: 11),
        _txn('2024-01-02', _T.interest, amount: 22),
        _txn('2024-01-03', _T.maturity, units: 1, amount: 33),
      ];
      expect(cashFlows(txns), [
        _flow('2024-01-01', 11),
        _flow('2024-01-02', 22),
        _flow('2024-01-03', 33),
      ]);
    });

    test('onOrBefore includes the boundary date and excludes later ones', () {
      final txns = [
        _txn('2024-03-31', _T.buy, units: 1, amount: 100),
        _txn('2024-04-01', _T.buy, units: 1, amount: 200),
      ];
      expect(cashFlows(txns, onOrBefore: _d('2024-03-31')), [
        _flow('2024-03-31', -100),
      ]);
      expect(cashFlows(txns, onOrBefore: _d('2024-03-30')), isEmpty);
      expect(netInvested(txns, onOrBefore: _d('2024-03-31')), const Money(100));
      expect(netInvested(txns), const Money(300));
    });

    test('output is strictly ascending by date, one entry per date', () {
      final txns = [
        _txn('2024-05-01', _T.sell, units: 1, amount: 50, id: 'a'),
        _txn('2024-02-29', _T.buy, units: 1, amount: 10, id: 'b'),
        _txn('2024-03-01', _T.buy, units: 1, amount: 20, id: 'c'),
        _txn('2024-02-29', _T.buy, units: 1, amount: 5, id: 'd'),
      ];
      final flows = cashFlows(txns);
      expect(flows, [
        _flow('2024-02-29', -15),
        _flow('2024-03-01', -20),
        _flow('2024-05-01', 50),
      ]);
      for (var i = 1; i < flows.length; i++) {
        expect(flows[i - 1].date.isBefore(flows[i].date), isTrue);
      }
    });

    test('a buy without an amount throws StateError', () {
      final bad = InvestmentTxn(
        id: 'x',
        holdingId: 'h1',
        date: _d('2024-01-01'),
        type: _T.buy,
        units: const Units(1),
        source: TxnSource.manual,
      );
      expect(
        () => cashFlows([bad]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Transaction without amount.',
          ),
        ),
      );
    });

    test('netInvested: buy 100 + sell 30 = 70; sell 130 → −30', () {
      expect(
        netInvested([
          _txn('2024-01-01', _T.buy, units: 2, amount: 10000),
          _txn('2024-02-01', _T.sell, units: 1, amount: 3000),
        ]),
        const Money(7000),
      );
      expect(
        netInvested([
          _txn('2024-01-01', _T.buy, units: 2, amount: 10000),
          _txn('2024-02-01', _T.sell, units: 2, amount: 13000),
        ]),
        const Money(-3000),
      );
    });

    test('CashFlow has value equality', () {
      expect(_flow('2024-01-01', 5), _flow('2024-01-01', 5));
      expect(_flow('2024-01-01', 5).hashCode, _flow('2024-01-01', 5).hashCode);
      expect(_flow('2024-01-01', 5), isNot(_flow('2024-01-01', 6)));
      expect(_flow('2024-01-01', 5), isNot(_flow('2024-01-02', 5)));
    });
  });

  group('isCostComplete', () {
    test('empty → true', () => expect(isCostComplete(const []), isTrue));

    test('buys only → true', () {
      expect(
        isCostComplete([
          _txn('2024-01-01', _T.buy, units: 1, amount: 1),
          _txn('2024-01-02', _T.sip, units: 1, amount: 1),
        ]),
        isTrue,
      );
    });

    test('opening with an amount → true; NULL → false', () {
      expect(
        isCostComplete([_txn('2024-01-01', _T.opening, units: 1, amount: 9)]),
        isTrue,
      );
      expect(
        isCostComplete([
          _txn('2024-01-01', _T.buy, units: 1, amount: 1),
          _txn('2024-01-01', _T.opening, units: 1),
        ]),
        isFalse,
      );
    });

    test('any adjust_add → false', () {
      expect(
        isCostComplete([
          _txn('2024-01-01', _T.buy, units: 1, amount: 1),
          _txn('2024-01-02', _T.adjustAdd, units: 1),
        ]),
        isFalse,
      );
    });

    test('adjust_remove only → true', () {
      expect(
        isCostComplete([_txn('2024-01-01', _T.adjustRemove, units: 1)]),
        isTrue,
      );
    });

    test('dividend_reinvest → true', () {
      expect(
        isCostComplete([
          _txn('2024-01-01', _T.buy, units: 1, amount: 1),
          _txn('2024-01-02', _T.dividendReinvest, units: 1),
        ]),
        isTrue,
      );
    });
  });
}
