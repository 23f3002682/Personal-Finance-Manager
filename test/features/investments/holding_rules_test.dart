import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/holding_rules.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _T = InvestmentTxnType;
typedef _P = InvestmentProblem;

LocalDate _d(String iso) => LocalDate.parse(iso);

Instrument _instrument(ValuationMethod method, {String id = 'i1'}) =>
    Instrument(
      id: id,
      categoryId: 'c1',
      name: 'Synthetic ${method.wire}',
      valuationMethod: method,
    );

Holding _holding({
  String id = 'h1',
  String instrumentId = 'i1',
  String openedOn = '2024-01-01',
  int? rateBp,
  Compounding? compounding,
  FdPayout? payout,
  String? maturityDate,
}) => Holding(
  id: id,
  instrumentId: instrumentId,
  accountRef: 'SYN-0001',
  openedOn: _d(openedOn),
  rateBp: rateBp,
  compounding: compounding,
  payout: payout,
  maturityDate: maturityDate == null ? null : _d(maturityDate),
);

InvestmentTxn _txn(
  String id,
  String date,
  InvestmentTxnType type, {
  int? units,
  int? price,
  int? amount,
  String holdingId = 'h1',
  String? ledgerEntryId,
}) => InvestmentTxn(
  id: id,
  holdingId: holdingId,
  date: _d(date),
  type: type,
  units: units == null ? null : Units(units),
  price: price == null ? null : UnitPrice(price),
  amount: amount == null ? null : Money(amount),
  source: TxnSource.manual,
  ledgerEntryId: ledgerEntryId,
);

Valuation _val(String id, String date, int value, {String holdingId = 'h1'}) =>
    Valuation(
      id: id,
      holdingId: holdingId,
      date: _d(date),
      value: Money(value),
    );

void _check(
  Instrument instrument,
  Holding holding, {
  List<InvestmentTxn> txns = const [],
  List<Valuation> valuations = const [],
}) => checkHoldingRecords(
  instrument: instrument,
  holding: holding,
  txns: txns,
  valuations: valuations,
);

Matcher _fails(
  InvestmentProblem problem, {
  TxnShapeProblem? shape,
  HoldingTermsProblem? terms,
  String? date,
  int? units,
}) => throwsA(
  isA<InvestmentException>()
      .having((e) => e.problem, 'problem', problem)
      .having((e) => e.shape, 'shape', shape)
      .having((e) => e.terms, 'terms', terms)
      .having((e) => e.date, 'date', date == null ? isNull : _d(date))
      .having((e) => e.units, 'units', units == null ? isNull : Units(units)),
);

final _fdHolding = _holding(
  rateBp: 725,
  compounding: Compounding.quarterly,
  payout: FdPayout.cumulative,
  maturityDate: '2025-01-01',
);

void main() {
  final nav = _instrument(ValuationMethod.nav);
  final manual = _instrument(ValuationMethod.manual);
  final fd = _instrument(ValuationMethod.fdAccrual);
  final principal = _instrument(ValuationMethod.principal);

  group('valid record sets pass', () {
    test('nav SIP history', () {
      _check(
        nav,
        _holding(),
        txns: [
          _txn(
            'a',
            '2024-01-05',
            _T.sip,
            units: 51234000,
            price: 48795000,
            amount: 250000,
          ),
          _txn('b', '2024-01-05', _T.charge, amount: 13),
          _txn('c', '2024-02-05', _T.sip, units: 50000000, amount: 250000),
          _txn('d', '2024-03-01', _T.dividendReinvest, units: 1000000),
          _txn('e', '2024-03-31', _T.sell, units: 100000000, amount: 510000),
          _txn('f', '2024-04-01', _T.adjustAdd, units: 5000),
        ],
      );
    });

    test('fd_accrual FD', () {
      _check(
        fd,
        _fdHolding,
        txns: [
          _txn('a', '2024-01-01', _T.buy, amount: 10000000),
          _txn('b', '2025-01-01', _T.maturity, amount: 10750000),
        ],
      );
    });

    test('principal loan with opening amount and maturity only', () {
      _check(
        principal,
        _holding(maturityDate: '2026-01-01'),
        txns: [
          _txn('a', '2024-01-01', _T.opening, amount: 5000000),
          _txn('b', '2026-01-01', _T.maturity, amount: 5000000),
        ],
      );
    });

    test('principal repayment above the money lent passes', () {
      _check(
        principal,
        _holding(),
        txns: [
          _txn('a', '2024-01-01', _T.opening, amount: 10000),
          _txn('b', '2024-06-01', _T.maturity, amount: 15000),
        ],
      );
    });

    test('manual PPF with valuations', () {
      _check(
        manual,
        _holding(),
        txns: [
          _txn('a', '2024-01-01', _T.buy, amount: 15000000),
          _txn('b', '2024-03-31', _T.interest, amount: 100000),
        ],
        valuations: [
          _val('v1', '2024-01-01', 15000000),
          _val('v2', '2024-03-31', 0),
        ],
      );
    });

    test('transaction dated on openedOn passes', () {
      _check(
        nav,
        _holding(openedOn: '2024-02-29'),
        txns: [_txn('a', '2024-02-29', _T.buy, units: 1, amount: 1)],
      );
    });

    test('sell and buy of the same units on one date pass in either order', () {
      final buy = _txn('a', '2024-03-31', _T.buy, units: 7000000, amount: 1);
      final sell = _txn('b', '2024-03-31', _T.sell, units: 7000000, amount: 1);
      _check(nav, _holding(), txns: [sell, buy]);
      _check(nav, _holding(), txns: [buy, sell]);
      // Ids sorted the other way round too.
      final buy2 = _txn('z', '2024-03-31', _T.buy, units: 7000000, amount: 1);
      _check(nav, _holding(), txns: [sell, buy2]);
      _check(nav, _holding(), txns: [buy2, sell]);
    });
  });

  group('failures', () {
    test('instrument mismatch → wrongHolding', () {
      expect(
        () => _check(_instrument(ValuationMethod.nav, id: 'i2'), _holding()),
        _fails(_P.wrongHolding),
      );
    });

    test('fd_accrual holding without terms → termsRequired', () {
      expect(
        () => _check(fd, _holding(maturityDate: '2025-01-01')),
        _fails(_P.invalidTerms, terms: HoldingTermsProblem.termsRequired),
      );
    });

    test('nav holding with terms → termsNotAllowed', () {
      expect(
        () => _check(
          nav,
          _holding(
            rateBp: 700,
            compounding: Compounding.none,
            payout: FdPayout.payout,
          ),
        ),
        _fails(_P.invalidTerms, terms: HoldingTermsProblem.termsNotAllowed),
      );
    });

    test('principal with cumulative terms → payoutRequired', () {
      expect(
        () => _check(
          principal,
          _holding(
            rateBp: 900,
            compounding: Compounding.none,
            payout: FdPayout.cumulative,
          ),
        ),
        _fails(_P.invalidTerms, terms: HoldingTermsProblem.payoutRequired),
      );
    });

    test('adjust_add on manual → typeNotAllowed', () {
      expect(
        () => _check(
          manual,
          _holding(),
          txns: [_txn('a', '2024-02-01', _T.adjustAdd)],
        ),
        _fails(
          _P.invalidTxnShape,
          shape: TxnShapeProblem.typeNotAllowed,
          date: '2024-02-01',
        ),
      );
    });

    test('buy on nav without units → unitsRequired', () {
      expect(
        () => _check(
          nav,
          _holding(),
          txns: [_txn('a', '2024-02-02', _T.buy, amount: 100)],
        ),
        _fails(
          _P.invalidTxnShape,
          shape: TxnShapeProblem.unitsRequired,
          date: '2024-02-02',
        ),
      );
    });

    test('transaction of another holding → wrongHolding', () {
      expect(
        () => _check(
          nav,
          _holding(),
          txns: [
            _txn('a', '2024-02-02', _T.buy, units: 1, amount: 1),
            _txn(
              'b',
              '2024-02-03',
              _T.buy,
              units: 1,
              amount: 1,
              holdingId: 'h2',
            ),
          ],
        ),
        _fails(_P.wrongHolding),
      );
    });

    test('transaction the day before openedOn → dateBeforeOpened', () {
      expect(
        () => _check(
          nav,
          _holding(openedOn: '2024-04-01'),
          txns: [_txn('a', '2024-03-31', _T.buy, units: 1, amount: 1)],
        ),
        _fails(_P.dateBeforeOpened, date: '2024-03-31'),
      );
    });

    test('a linked transaction passes checkHoldingRecords', () {
      expect(
        () => _check(
          nav,
          _holding(),
          txns: [
            _txn(
              'a',
              '2024-02-02',
              _T.buy,
              units: 1,
              amount: 1,
              ledgerEntryId: 'le1',
            ),
          ],
        ),
        returnsNormally,
      );
    });

    test('selling 10 more than held → unitsNegative with date and units', () {
      expect(
        () => _check(
          nav,
          _holding(),
          txns: [
            _txn('a', '2024-01-10', _T.buy, units: 40000000, amount: 100),
            _txn('b', '2024-03-31', _T.sell, units: 50000000, amount: 100),
            _txn('c', '2024-04-01', _T.buy, units: 90000000, amount: 100),
          ],
        ),
        _fails(_P.unitsNegative, date: '2024-03-31', units: -10000000),
      );
    });

    test('valuation on a nav holding → valuationNotManual', () {
      expect(
        () => _check(
          nav,
          _holding(),
          valuations: [_val('v1', '2024-02-01', 100)],
        ),
        _fails(_P.valuationNotManual),
      );
    });

    test('valuation of another holding → wrongHolding', () {
      expect(
        () => _check(
          manual,
          _holding(),
          valuations: [_val('v1', '2024-02-01', 100, holdingId: 'h2')],
        ),
        _fails(_P.wrongHolding),
      );
    });

    test('valuation before opening → dateBeforeOpened', () {
      expect(
        () => _check(
          manual,
          _holding(openedOn: '2024-03-01'),
          valuations: [_val('v1', '2024-02-29', 100)],
        ),
        _fails(_P.dateBeforeOpened, date: '2024-02-29'),
      );
    });

    test('two valuations on one date → duplicateValuationDate', () {
      expect(
        () => _check(
          manual,
          _holding(),
          valuations: [
            _val('v2', '2024-05-01', 100),
            _val('v1', '2024-05-01', 200),
          ],
        ),
        _fails(_P.duplicateValuationDate, date: '2024-05-01'),
      );
    });

    test('of two invalid transactions the earlier (date, id) is reported', () {
      final lateDate = _txn('a', '2024-06-01', _T.buy, amount: 1);
      final earlyDateHighId = _txn(
        'z',
        '2024-02-01',
        _T.adjustAdd,
        units: 1,
        amount: 5,
      );
      final earlyDateLowId = _txn('m', '2024-02-01', _T.buy, amount: 1);
      final txns = [lateDate, earlyDateHighId, earlyDateLowId];
      expect(
        () => _check(nav, _holding(), txns: txns),
        _fails(
          _P.invalidTxnShape,
          shape: TxnShapeProblem.unitsRequired,
          date: '2024-02-01',
        ),
      );
      expect(
        () => _check(nav, _holding(), txns: txns.reversed.toList()),
        _fails(
          _P.invalidTxnShape,
          shape: TxnShapeProblem.unitsRequired,
          date: '2024-02-01',
        ),
      );
    });

    test('rule order: terms before transactions, units before valuations', () {
      // Terms (step 2) win over a bad transaction (step 3).
      expect(
        () => _check(
          fd,
          _holding(),
          txns: [_txn('a', '2023-01-01', _T.buy, amount: 1)],
        ),
        _fails(_P.invalidTerms, terms: HoldingTermsProblem.termsRequired),
      );
      // Negative units (step 4) win over a bad valuation (step 5).
      expect(
        () => _check(
          nav,
          _holding(),
          txns: [_txn('a', '2024-02-01', _T.sell, units: 1, amount: 1)],
          valuations: [_val('v1', '2024-02-01', 1)],
        ),
        _fails(_P.unitsNegative, date: '2024-02-01', units: -1),
      );
    });
  });
}
