import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/xirr.dart';
import 'package:flutter_test/flutter_test.dart';

LocalDate _d(String iso) => LocalDate.parse(iso);

/// A flow in whole rupees.
CashFlow _cf(String date, int rupees) =>
    CashFlow(_d(date), Money.fromRupees(rupees));

Money _rs(int rupees) => Money.fromRupees(rupees);

XirrRate _rate(XirrResult r) {
  expect(r, isA<XirrRate>());
  return r as XirrRate;
}

void _expectReason(XirrResult r, XirrReason reason) {
  expect(r, isA<XirrNotAvailable>());
  expect((r as XirrNotAvailable).reason, reason);
}

Matcher _argError(String message) =>
    throwsA(isA<ArgumentError>().having((e) => e.message, 'message', message));

final _withdrawals = [
  _cf('2021-01-01', -200000),
  _cf('2021-07-01', -50000),
  _cf('2022-01-01', 30000),
  _cf('2022-06-30', -20000),
];

void main() {
  group('xirr reference values (actual/365)', () {
    test('spreadsheet example gives 3734 bp, not short', () {
      final r = _rate(
        xirr(
          flows: [
            _cf('2008-01-01', -10000),
            _cf('2008-03-01', 2750),
            _cf('2008-10-30', 4250),
            _cf('2009-02-15', 3250),
          ],
          finalValue: _rs(2750),
          asOf: _d('2009-04-01'),
        ),
      );
      expect(r.basisPoints, 3734);
      expect(r.shortPeriod, isFalse);
    });

    test('lump sum gives 999 bp', () {
      final r = _rate(
        xirr(
          flows: [_cf('2020-01-01', -100000)],
          finalValue: _rs(121000),
          asOf: _d('2022-01-01'),
        ),
      );
      expect(r.basisPoints, 999);
      expect(r.shortPeriod, isFalse);
    });

    test('monthly SIP over 3 years gives 1345 bp', () {
      final start = _d('2021-04-05');
      final flows = [
        for (var i = 0; i < 36; i++) CashFlow(start.addMonths(i), _rs(-5000)),
      ];
      expect(flows.last.date, _d('2024-03-05'));
      final r = _rate(
        xirr(flows: flows, finalValue: _rs(220000), asOf: _d('2024-04-05')),
      );
      expect(r.basisPoints, 1345);
      expect(r.shortPeriod, isFalse);
    });

    test('with withdrawals gives 845 bp', () {
      final r = _rate(
        xirr(
          flows: _withdrawals,
          finalValue: _rs(280000),
          asOf: _d('2023-01-01'),
        ),
      );
      expect(r.basisPoints, 845);
    });

    test('negative return gives -959 bp', () {
      final r = _rate(
        xirr(
          flows: [_cf('2022-01-01', -100000)],
          finalValue: _rs(86000),
          asOf: _d('2023-07-01'),
        ),
      );
      expect(r.basisPoints, -959);
      expect(r.shortPeriod, isFalse);
    });

    test('above 100% gives 19441 bp; exactly 365 days is not short', () {
      final r = _rate(
        xirr(
          flows: [_cf('2023-01-01', -50000), _cf('2023-04-01', -50000)],
          finalValue: _rs(260000),
          asOf: _d('2024-01-01'),
        ),
      );
      expect(r.basisPoints, 19441);
      expect(r.shortPeriod, isFalse);
    });

    test('Newton fails, bisection succeeds: -9900 bp', () {
      final r = _rate(
        xirr(
          flows: [_cf('2020-01-01', -1000)],
          finalValue: _rs(10),
          asOf: _d('2020-12-31'),
        ),
      );
      expect(r.basisPoints, -9900);
      expect(r.shortPeriod, isFalse);

      const points = <XirrPoint>[
        (days: 0, paise: -100000),
        (days: 365, paise: 1000),
      ];
      expect(newtonXirr(points), isNull);
      expect(bisectionXirr(points), closeTo(-0.99, 1e-6));
    });

    test('short period (364 days) gives 802 bp, short, absolute 800 bp', () {
      final flows = [_cf('2024-01-01', -100000)];
      final r = _rate(
        xirr(flows: flows, finalValue: _rs(108000), asOf: _d('2024-12-30')),
      );
      expect(r.basisPoints, 802);
      expect(r.shortPeriod, isTrue);
      expect(
        absoluteReturnBp(
          flows: flows,
          finalValue: _rs(108000),
          asOf: _d('2024-12-30'),
        ),
        800,
      );
    });

    test('beyond the bracket is notConverged, never a number', () {
      final r = xirr(
        flows: [_cf('2024-01-01', -100)],
        finalValue: _rs(1000),
        asOf: _d('2024-01-31'),
      );
      _expectReason(r, XirrReason.notConverged);
      const points = <XirrPoint>[
        (days: 0, paise: -10000),
        (days: 30, paise: 100000),
      ];
      expect(newtonXirr(points), isNull);
      expect(bisectionXirr(points), isNull);
    });
  });

  group('xirr not available', () {
    test('costComplete false gives costUnknown, before valueUnknown', () {
      _expectReason(
        xirr(
          flows: [_cf('2020-01-01', -100000)],
          finalValue: _rs(121000),
          asOf: _d('2022-01-01'),
          costComplete: false,
        ),
        XirrReason.costUnknown,
      );
      _expectReason(
        xirr(
          flows: [_cf('2020-01-01', -100000)],
          finalValue: null,
          asOf: _d('2022-01-01'),
          costComplete: false,
        ),
        XirrReason.costUnknown,
      );
    });

    test('null final value gives valueUnknown', () {
      _expectReason(
        xirr(
          flows: [_cf('2020-01-01', -100000)],
          finalValue: null,
          asOf: _d('2022-01-01'),
        ),
        XirrReason.valueUnknown,
      );
    });

    test('no flows and final value 0 gives noFlows', () {
      _expectReason(
        xirr(flows: const [], finalValue: Money.zero, asOf: _d('2024-01-01')),
        XirrReason.noFlows,
      );
    });

    test('flows that cancel to nothing with final 0 give noFlows', () {
      _expectReason(
        xirr(
          flows: [_cf('2023-05-01', -6000), _cf('2023-05-01', 6000)],
          finalValue: Money.zero,
          asOf: _d('2024-01-01'),
        ),
        XirrReason.noFlows,
      );
    });

    test('one flow on asOf plus final value on asOf gives singleDate', () {
      _expectReason(
        xirr(
          flows: [_cf('2024-01-01', -100000)],
          finalValue: _rs(100500),
          asOf: _d('2024-01-01'),
        ),
        XirrReason.singleDate,
      );
    });

    test('flows all on one earlier date with final 0 give singleDate', () {
      _expectReason(
        xirr(
          flows: [_cf('2023-01-01', -100000), _cf('2023-01-01', 30000)],
          finalValue: Money.zero,
          asOf: _d('2024-01-01'),
        ),
        XirrReason.singleDate,
      );
    });

    test('a cancelling date does not count as a second date', () {
      // Switch out and in on 2023-01-01 sums to zero and is dropped; only
      // 2024-06-30 remains.
      _expectReason(
        xirr(
          flows: [
            _cf('2023-01-01', 6000),
            _cf('2023-01-01', -6000),
            _cf('2024-06-30', -10000),
          ],
          finalValue: _rs(11000),
          asOf: _d('2024-06-30'),
        ),
        XirrReason.singleDate,
      );
    });

    test('all flows negative and final value 0 give sameSign', () {
      _expectReason(
        xirr(
          flows: [_cf('2023-01-01', -1000), _cf('2023-06-01', -2000)],
          finalValue: Money.zero,
          asOf: _d('2024-01-01'),
        ),
        XirrReason.sameSign,
      );
    });

    test('only positive flows give sameSign', () {
      _expectReason(
        xirr(
          flows: [_cf('2023-01-01', 1000), _cf('2023-06-01', 2000)],
          finalValue: _rs(500),
          asOf: _d('2024-01-01'),
        ),
        XirrReason.sameSign,
      );
    });
  });

  group('xirr merging', () {
    test('switch out and in on one date cancel without special code', () {
      final withSwitch = _rate(
        xirr(
          flows: [
            _cf('2023-01-01', -10000), // holding A buy
            _cf('2023-10-16', 6000), // holding A switch out
            _cf('2023-10-16', -6000), // holding B switch in
          ],
          finalValue: _rs(11000),
          asOf: _d('2024-06-30'),
        ),
      );
      final withoutSwitch = _rate(
        xirr(
          flows: [_cf('2023-01-01', -10000)],
          finalValue: _rs(11000),
          asOf: _d('2024-06-30'),
        ),
      );
      expect(withSwitch.basisPoints, withoutSwitch.basisPoints);
      expect(withSwitch.shortPeriod, withoutSwitch.shortPeriod);
    });

    test('a cancelling date before the first flow does not move it', () {
      // Without the drop, 2023-01-01 would become the first date and the
      // period would no longer be short.
      final r = _rate(
        xirr(
          flows: [
            _cf('2023-01-01', 6000),
            _cf('2023-01-01', -6000),
            _cf('2024-01-01', -100000),
          ],
          finalValue: _rs(108000),
          asOf: _d('2024-12-30'),
        ),
      );
      expect(r.basisPoints, 802);
      expect(r.shortPeriod, isTrue);
    });

    test('two flows on one date equal one merged flow', () {
      final split = _rate(
        xirr(
          flows: [_cf('2020-01-01', -60000), _cf('2020-01-01', -40000)],
          finalValue: _rs(121000),
          asOf: _d('2022-01-01'),
        ),
      );
      expect(split.basisPoints, 999);
    });

    test('a flow on asOf is summed with the final value', () {
      final merged = _rate(
        xirr(
          flows: [_cf('2020-01-01', -100000), _cf('2022-01-01', 21000)],
          finalValue: _rs(100000),
          asOf: _d('2022-01-01'),
        ),
      );
      expect(merged.basisPoints, 999);
    });

    test('fully redeemed (final 0) uses the two flows only', () {
      final r = _rate(
        xirr(
          flows: [_cf('2022-01-01', -100000), _cf('2023-01-01', 110000)],
          finalValue: Money.zero,
          asOf: _d('2023-06-30'),
        ),
      );
      expect(r.basisPoints, 1000);
      expect(r.shortPeriod, isFalse);
    });

    test('input order does not matter', () {
      final r = _rate(
        xirr(
          flows: _withdrawals.reversed,
          finalValue: _rs(280000),
          asOf: _d('2023-01-01'),
        ),
      );
      expect(r.basisPoints, 845);
    });
  });

  group('xirr argument errors', () {
    test('a flow after asOf throws', () {
      expect(
        () => xirr(
          flows: [_cf('2024-01-02', -1000)],
          finalValue: _rs(1000),
          asOf: _d('2024-01-01'),
        ),
        _argError('Cash flow after the as-of date.'),
      );
    });

    test('a flow after asOf throws even when cost is unknown', () {
      expect(
        () => xirr(
          flows: [_cf('2024-01-02', -1000)],
          finalValue: null,
          asOf: _d('2024-01-01'),
          costComplete: false,
        ),
        _argError('Cash flow after the as-of date.'),
      );
    });

    test('a negative final value throws', () {
      expect(
        () => xirr(
          flows: [_cf('2023-01-01', -1000)],
          finalValue: const Money(-1),
          asOf: _d('2024-01-01'),
        ),
        _argError('Final value must not be negative.'),
      );
    });
  });

  group('solvers', () {
    test('newtonXirr converges on the lump sum from 0.10', () {
      const points = <XirrPoint>[
        (days: 0, paise: -10000000),
        (days: 731, paise: 12100000),
      ];
      final r = newtonXirr(points)!;
      expect((r * 10000).round(), 999);
    });

    test('bisectionXirr finds the same root as Newton', () {
      const points = <XirrPoint>[
        (days: 0, paise: -10000000),
        (days: 731, paise: 12100000),
      ];
      expect(bisectionXirr(points), closeTo(newtonXirr(points)!, 1e-6));
    });

    test('bisectionXirr is null when both ends have the same sign', () {
      const points = <XirrPoint>[
        (days: 0, paise: 1000),
        (days: 100, paise: 2000),
      ];
      expect(bisectionXirr(points), isNull);
    });

    test('newtonXirr returns 0.10 when it is already the root', () {
      const points = <XirrPoint>[
        (days: 0, paise: -1000000),
        (days: 365, paise: 1100000),
      ];
      expect(newtonXirr(points), closeTo(0.10, 1e-12));
    });
  });

  group('absoluteReturnPaidIn (INV-1)', () {
    test('is the base of absoluteReturnBp: only money paid in', () {
      // 40,000 gain ÷ 2,70,000 paid in = 14.81% (absoluteReturnBp 1481).
      expect(
        absoluteReturnPaidIn(
          flows: _withdrawals,
          finalValue: _rs(280000),
          asOf: _d('2023-01-01'),
        ),
        _rs(270000),
      );
    });

    test('same-day flows net first, as absoluteReturnBp does', () {
      expect(
        absoluteReturnPaidIn(
          flows: [_cf('2023-01-01', -1000), _cf('2023-01-01', 400)],
          finalValue: _rs(700),
          asOf: _d('2024-01-01'),
        ),
        _rs(600),
      );
    });

    test('null exactly when absoluteReturnBp is null', () {
      for (final (flows, value) in [
        ([_cf('2023-01-01', 1000)], _rs(500)),
        (<CashFlow>[], Money.zero),
        (_withdrawals, null),
      ]) {
        final args = (flows: flows, value: value, asOf: _d('2024-01-01'));
        expect(
          absoluteReturnPaidIn(
            flows: args.flows,
            finalValue: args.value,
            asOf: args.asOf,
          ),
          isNull,
        );
        expect(
          absoluteReturnBp(
            flows: args.flows,
            finalValue: args.value,
            asOf: args.asOf,
          ),
          isNull,
        );
      }
    });
  });

  group('absoluteReturnBp', () {
    test('withdrawals case gives 1481 bp', () {
      expect(
        absoluteReturnBp(
          flows: _withdrawals,
          finalValue: _rs(280000),
          asOf: _d('2023-01-01'),
        ),
        1481,
      );
    });

    test('nothing paid in gives null', () {
      expect(
        absoluteReturnBp(
          flows: [_cf('2023-01-01', 1000)],
          finalValue: _rs(500),
          asOf: _d('2024-01-01'),
        ),
        isNull,
      );
      expect(
        absoluteReturnBp(
          flows: const [],
          finalValue: Money.zero,
          asOf: _d('2024-01-01'),
        ),
        isNull,
      );
    });

    test('null final value gives null', () {
      expect(
        absoluteReturnBp(
          flows: [_cf('2023-01-01', -1000)],
          finalValue: null,
          asOf: _d('2024-01-01'),
        ),
        isNull,
      );
    });

    test('half a basis point rounds away from zero', () {
      final flows = [CashFlow(_d('2023-01-01'), const Money(-20000))];
      expect(
        absoluteReturnBp(
          flows: flows,
          finalValue: const Money(20001),
          asOf: _d('2024-01-01'),
        ),
        1,
      );
      expect(
        absoluteReturnBp(
          flows: flows,
          finalValue: const Money(19999),
          asOf: _d('2024-01-01'),
        ),
        -1,
      );
    });

    test('exact result is not rounded', () {
      expect(
        absoluteReturnBp(
          flows: [CashFlow(_d('2023-01-01'), const Money(-2))],
          finalValue: const Money(3),
          asOf: _d('2024-01-01'),
        ),
        5000,
      );
    });

    test('paid in is counted per merged date', () {
      // -1,000 and +400 on one date merge to -600 paid in.
      expect(
        absoluteReturnBp(
          flows: [_cf('2023-01-01', -1000), _cf('2023-01-01', 400)],
          finalValue: _rs(660),
          asOf: _d('2024-01-01'),
        ),
        1000,
      );
    });

    test('a result beyond 64 bits throws RangeError, never clamps (ANA-3)', () {
      expect(
        () => absoluteReturnBp(
          flows: [CashFlow(_d('2023-01-01'), const Money(-1))],
          finalValue: const Money(5000000000000000000),
          asOf: _d('2024-01-01'),
        ),
        throwsRangeError,
      );
    });

    test('same argument errors as xirr', () {
      expect(
        () => absoluteReturnBp(
          flows: [_cf('2024-01-02', -1000)],
          finalValue: null,
          asOf: _d('2024-01-01'),
        ),
        _argError('Cash flow after the as-of date.'),
      );
      expect(
        () => absoluteReturnBp(
          flows: [_cf('2023-01-01', -1000)],
          finalValue: const Money(-1),
          asOf: _d('2024-01-01'),
        ),
        _argError('Final value must not be negative.'),
      );
    });
  });
}
