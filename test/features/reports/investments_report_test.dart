import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:expense_manager/features/investments/domain/xirr.dart';
import 'package:expense_manager/features/reports/domain/investments_report.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

final _date = LocalDate(2024, 1, 1);
final _start = LocalDate(2023, 1, 1);
var _txnCount = 0;

typedef _Txn = (LocalDate, InvestmentTxnType, int?);

/// A synthetic holding input; [value] null = unknown.
HoldingInput _in(
  String id, {
  String category = 'equity_mf',
  AssetClass assetClass = AssetClass.equity,
  String? instrumentId,
  int? value = 0,
  ValueBasis basis = ValueBasis.nav,
  bool stale = false,
  bool estimate = false,
  List<_Txn> txns = const [],
}) {
  final instrument = Instrument(
    id: instrumentId ?? 'ins-$id',
    categoryId: category,
    name: 'Synthetic $id',
    valuationMethod: ValuationMethod.nav,
  );
  return (
    holding: Holding(
      id: id,
      instrumentId: instrument.id,
      accountRef: '',
      openedOn: _start,
    ),
    instrument: instrument,
    assetClass: assetClass,
    value: HoldingValue(
      value: value == null ? null : Money(value),
      asOf: value == null ? null : _date,
      basis: value == null ? ValueBasis.unknown : basis,
      stale: stale,
      estimate: estimate,
    ),
    txns: [
      for (final (date, type, amount) in txns)
        InvestmentTxn(
          id: 'tx-${++_txnCount}',
          holdingId: id,
          date: date,
          type: type,
          amount: amount == null ? null : Money(amount),
          source: TxnSource.manual,
        ),
    ],
  );
}

/// A comparable view of an XIRR result.
Object? _x(XirrResult? r) => switch (r) {
  null => null,
  XirrRate(:final basisPoints, :final shortPeriod) => (
    basisPoints,
    shortPeriod,
  ),
  XirrNotAvailable(:final reason) => reason,
};

InvestmentsReport _build(List<HoldingInput> inputs) =>
    buildInvestmentsReport(date: _date, inputs: inputs);

const _buy = InvestmentTxnType.buy;
const _big = 5000000000000000000;

final _overflow = throwsA(
  isA<ReportException>().having(
    (e) => e.code,
    'code',
    ReportErrorCode.overflow,
  ),
);

void main() {
  test('loansGivenCategoryId is the seeded debt category', () {
    final seeded = defaultInstrumentCategories.where(
      (c) => c.id == loansGivenCategoryId,
    );
    expect(seeded.single.assetClass, AssetClass.debt);
  });

  test('one nav holding: invested, gain, return and the xirr() rate', () {
    final r = _build([
      _in(
        'h1',
        value: 120000,
        txns: [
          (_start, _buy, 100000),
          // After the report date: ignored.
          (LocalDate(2024, 1, 2), _buy, 5000),
        ],
      ),
    ]);
    final expected = xirr(
      flows: [CashFlow(_start, const Money(-100000))],
      finalValue: const Money(120000),
      asOf: _date,
    );
    expect(expected, isA<XirrRate>());
    final line = r.holdings.single;
    expect(line.costComplete, isTrue);
    expect(line.invested, const Money(100000));
    expect(line.gain, const Money(20000));
    expect(line.absoluteReturnBp, 2000);
    expect(_x(line.xirr), _x(expected));
    final category = r.categories.single;
    expect(category.value, const Money(120000));
    expect(category.invested, const Money(100000));
    expect(category.gain, const Money(20000));
    expect(_x(category.xirr), _x(expected));
    expect(r.value, const Money(120000));
    expect(r.hasUnknown, isFalse);
    expect(r.invested, const Money(100000));
    expect(r.gain, const Money(20000));
    expect(_x(r.xirr), _x(expected));
    expect(r.flags.isClean, isTrue);
  });

  test('a notHeld holding has no line, category or allocation', () {
    final r = _build([
      _in('open', value: 500, txns: [(_start, _buy, 400)]),
      _in(
        'closed',
        category: 'gold',
        assetClass: AssetClass.gold,
        basis: ValueBasis.notHeld,
        txns: [(_start, _buy, 400)],
      ),
    ]);
    expect(r.holdings.map((l) => l.holdingId), ['open']);
    expect(r.categories.map((c) => c.categoryId), ['equity_mf']);
    expect(r.allocation.map((a) => a.assetClass), [AssetClass.equity]);
    expect(r.invested, const Money(400));
  });

  test('an unknown value is kept as unknown, never 0', () {
    final r = _build([
      _in('known', value: 300, txns: [(_start, _buy, 200)]),
      _in('unknown', value: null, txns: [(_start, _buy, 100)]),
    ]);
    final unknown = r.holdings.singleWhere((l) => l.holdingId == 'unknown');
    expect(unknown.value.value, isNull);
    expect(unknown.invested, const Money(100));
    expect(unknown.gain, isNull);
    expect(unknown.absoluteReturnBp, isNull);
    expect(_x(unknown.xirr), XirrReason.valueUnknown);
    final category = r.categories.single;
    expect(category.value, const Money(300));
    expect(category.hasUnknown, isTrue);
    expect(category.invested, const Money(300));
    expect(category.gain, isNull);
    expect(_x(category.xirr), XirrReason.valueUnknown);
    expect(r.value, const Money(300));
    expect(r.hasUnknown, isTrue);
    expect(r.gain, isNull);
    expect(_x(r.xirr), XirrReason.valueUnknown);
    expect(r.flags.unknownValues, isTrue);
    expect(r.allocation.single.value, const Money(300));
    expect(r.allocation.single.shareBp, 10000);
  });

  for (final (name, txn) in [
    ('opening without an amount', (_start, InvestmentTxnType.opening, null)),
    ('adjust_add', (_start, InvestmentTxnType.adjustAdd, null)),
  ]) {
    test('cost unknown ($name): invested, gain and return are null', () {
      final r = _build([
        _in('a', value: 900, txns: [(_start, _buy, 500), txn]),
        _in('b', value: 300, txns: [(_start, _buy, 200)]),
      ]);
      final line = r.holdings.firstWhere((l) => l.holdingId == 'a');
      expect(line.costComplete, isFalse);
      expect(line.invested, isNull);
      expect(line.gain, isNull);
      expect(line.absoluteReturnBp, isNull);
      expect(_x(line.xirr), XirrReason.costUnknown);
      expect(r.categories.single.invested, isNull);
      expect(r.categories.single.gain, isNull);
      expect(_x(r.categories.single.xirr), XirrReason.costUnknown);
      expect(r.invested, isNull);
      expect(r.value, const Money(1200));
    });
  }

  test('a cost unknown only after the date does not count', () {
    final r = _build([
      _in(
        'a',
        value: 900,
        txns: [
          (_start, _buy, 500),
          (LocalDate(2024, 2, 1), InvestmentTxnType.adjustAdd, null),
        ],
      ),
    ]);
    expect(r.holdings.single.costComplete, isTrue);
    expect(r.holdings.single.invested, const Money(500));
  });

  group('loans given', () {
    HoldingInput loan() => _in(
      'loan',
      category: loansGivenCategoryId,
      assetClass: AssetClass.debt,
      value: 1000000,
      basis: ValueBasis.principal,
      txns: [(_start, InvestmentTxnType.opening, 1000000)],
    );
    HoldingInput fund() => _in(
      'fund',
      value: 130000,
      txns: [(_start, _buy, 100000), (LocalDate(2023, 7, 1), _buy, 20000)],
    );

    test('no XIRR or return, but value and invested count', () {
      final r = _build([loan(), fund()]);
      final line = r.holdings.firstWhere((l) => l.holdingId == 'loan');
      expect(line.value.value, const Money(1000000));
      expect(line.invested, const Money(1000000));
      expect(line.gain, Money.zero);
      expect(line.xirr, isNull);
      expect(line.absoluteReturnBp, isNull);
      final category = r.categories.firstWhere(
        (c) => c.categoryId == loansGivenCategoryId,
      );
      expect(category.value, const Money(1000000));
      expect(category.invested, const Money(1000000));
      expect(category.gain, Money.zero);
      expect(category.xirr, isNull);
      expect(r.value, const Money(1130000));
      expect(r.invested, const Money(1120000));
      expect(r.gain, const Money(10000));
    });

    test('the portfolio XIRR equals the XIRR without the loan', () {
      final withLoan = _build([loan(), fund()]);
      final without = _build([fund()]);
      expect(without.xirr, isA<XirrRate>());
      expect(_x(withLoan.xirr), _x(without.xirr));
    });

    test('a portfolio of only a loan has no XIRR', () {
      expect(_build([loan()]).xirr, isNull);
    });
  });

  test('a payout FD (principal) with interest inflows gets an XIRR', () {
    final r = _build([
      _in(
        'fd',
        category: 'fd',
        assetClass: AssetClass.debt,
        value: 300000,
        basis: ValueBasis.principal,
        txns: [
          (_start, _buy, 300000),
          (LocalDate(2023, 4, 1), InvestmentTxnType.interest, 5250),
          (LocalDate(2023, 7, 1), InvestmentTxnType.interest, 5250),
          (LocalDate(2023, 10, 1), InvestmentTxnType.interest, 5250),
        ],
      ),
    ]);
    final line = r.holdings.single;
    expect(line.xirr, isA<XirrRate>());
    expect(line.absoluteReturnBp, 525);
    expect(line.invested, const Money(300000 - 15750));
    expect(r.categories.single.xirr, isA<XirrRate>());
  });

  group('allocation', () {
    test('equity 300000 + debt 100000 → 7500 / 2500', () {
      final r = _build([
        _in('d', category: 'fd', assetClass: AssetClass.debt, value: 100000),
        _in('e', value: 300000),
      ]);
      expect(
        [for (final a in r.allocation) (a.assetClass, a.value, a.shareBp)],
        [
          (AssetClass.equity, const Money(300000), 7500),
          (AssetClass.debt, const Money(100000), 2500),
        ],
      );
    });

    test('three equal classes → 3333 each (sum 9999)', () {
      final r = _build([
        _in('g', category: 'gold', assetClass: AssetClass.gold, value: 1),
        _in('e', value: 1),
        _in('d', category: 'fd', assetClass: AssetClass.debt, value: 1),
      ]);
      expect(r.allocation.map((a) => a.assetClass), [
        AssetClass.equity,
        AssetClass.debt,
        AssetClass.gold,
      ]);
      expect(r.allocation.map((a) => a.shareBp), [3333, 3333, 3333]);
    });

    test('rounds half away from zero (2 : 1 → 6667 / 3333)', () {
      final r = _build([
        _in('e', value: 2),
        _in('d', category: 'fd', assetClass: AssetClass.debt, value: 1),
      ]);
      expect(r.allocation.map((a) => a.shareBp), [6667, 3333]);
    });

    for (final (small, large, smallBp, largeBp) in [
      (1, 19999, 1, 10000), // 0.5 bp and 9999.5 bp
      (5, 19995, 3, 9998), // 2.5 bp and 9997.5 bp
    ]) {
      test('exact tie $small : $large → $smallBp / $largeBp bp', () {
        final r = _build([
          _in('e', value: small),
          _in('d', category: 'fd', assetClass: AssetClass.debt, value: large),
        ]);
        expect(r.allocation.map((a) => a.shareBp), [smallBp, largeBp]);
      });
    }

    test('all values 0 → shareBp null', () {
      final r = _build([
        _in('e', value: 0),
        _in('d', category: 'fd', assetClass: AssetClass.debt, value: 0),
      ]);
      expect(r.allocation.map((a) => a.shareBp), [null, null]);
    });

    test('a class with only an unknown member is present with value 0', () {
      final r = _build([
        _in('e', value: 500),
        _in('g', category: 'gold', assetClass: AssetClass.gold, value: null),
      ]);
      expect(
        [for (final a in r.allocation) (a.assetClass, a.value, a.shareBp)],
        [
          (AssetClass.equity, const Money(500), 10000),
          (AssetClass.gold, Money.zero, 0),
        ],
      );
    });
  });

  test('stale and estimate flags come from the lines', () {
    final r = _build([
      _in('a', value: 1, stale: true),
      _in('b', category: 'fd', assetClass: AssetClass.debt, estimate: true),
    ]);
    expect(r.flags.staleValues, isTrue);
    expect(r.flags.estimatedValues, isTrue);
  });

  test('orders holdings by category, instrument, holding; lists are fixed', () {
    final r = _build([
      _in('h3', instrumentId: 'ins-b'),
      _in('h2', instrumentId: 'ins-a'),
      _in('h1', instrumentId: 'ins-b'),
      _in('h0', category: 'debt_mf', assetClass: AssetClass.debt),
    ]);
    expect(r.holdings.map((l) => l.holdingId), ['h0', 'h2', 'h1', 'h3']);
    expect(r.categories.map((c) => c.categoryId), ['debt_mf', 'equity_mf']);
    expect(() => r.holdings.clear(), throwsUnsupportedError);
    expect(() => r.categories.clear(), throwsUnsupportedError);
    expect(() => r.allocation.clear(), throwsUnsupportedError);
  });

  test('no inputs → an empty report with value 0', () {
    final r = _build([]);
    expect(r.holdings, isEmpty);
    expect(r.value, Money.zero);
    expect(r.invested, Money.zero);
    expect(r.xirr, isNull);
  });

  group('64-bit overflow → ReportException(overflow) (ANA-1)', () {
    test('cashFlows: two same-date buys of 5e18 (cost unknown)', () {
      final txns = [
        (_start, _buy, _big),
        (_start, _buy, _big),
        (_start, InvestmentTxnType.adjustAdd, null),
      ];
      expect(() => _build([_in('a', value: 1, txns: txns)]), _overflow);
    });

    test('netInvested: buys of 5e18 on two dates', () {
      final txns = [(_start, _buy, _big), (LocalDate(2023, 6, 1), _buy, _big)];
      expect(() => _build([_in('a', value: 1, txns: txns)]), _overflow);
    });

    test('absoluteReturnBp: 1 paisa paid in, value 5e18 (ANA-3)', () {
      final txns = [(_start, _buy, 1)];
      expect(() => _build([_in('a', value: _big, txns: txns)]), _overflow);
    });

    test('merged xirr: two holdings pay 5e18 on one date', () {
      final r = [
        _in(
          'a',
          txns: [
            (_start, _buy, _big),
            (LocalDate(2023, 6, 1), InvestmentTxnType.sell, _big),
          ],
        ),
        _in('b', value: 1, txns: [(_start, _buy, _big)]),
      ];
      expect(() => _build(r), _overflow);
    });
  });

  group('invalid input', () {
    test('members of one category with different asset classes', () {
      expect(
        () => _build([_in('a'), _in('b', assetClass: AssetClass.debt)]),
        throwsArgumentError,
      );
    });

    test('duplicate holding ids', () {
      expect(
        () => _build([_in('a'), _in('a', instrumentId: 'ins-z')]),
        throwsArgumentError,
      );
    });

    test('a holding of another instrument', () {
      final good = _in('a');
      final other = _in('b');
      expect(
        () => _build([
          (
            holding: good.holding,
            instrument: other.instrument,
            assetClass: good.assetClass,
            value: good.value,
            txns: good.txns,
          ),
        ]),
        throwsArgumentError,
      );
    });
  });
}
