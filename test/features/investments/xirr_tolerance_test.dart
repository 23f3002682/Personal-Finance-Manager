import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/xirr.dart';
import 'package:flutter_test/flutter_test.dart';

/// TASK-091 (D-060 c): scaled stop tolerance and half-basis-point rounding.

LocalDate _d(String iso) => LocalDate.parse(iso);

XirrRate _rate(XirrResult r) {
  expect(r, isA<XirrRate>());
  return r as XirrRate;
}

/// One paid-in flow of [paidPaise] on 2023-01-01, [finalPaise] on 2024-01-01 (365 days).
XirrRate _oneYear(int paidPaise, int finalPaise) => _rate(
  xirr(
    flows: [CashFlow(_d('2023-01-01'), Money(-paidPaise))],
    finalValue: Money(finalPaise),
    asOf: _d('2024-01-01'),
  ),
);

void main() {
  group('half a basis point rounds away from zero', () {
    test('+0.5 bp: 10.005% → 1001, not short', () {
      final r = _oneYear(100000, 110005);
      expect(r.basisPoints, 1001);
      expect(r.shortPeriod, isFalse);
    });

    test('−0.5 bp: −10.005% → −1001', () {
      expect(_oneYear(100000, 89995).basisPoints, -1001);
    });
  });

  group('tiny flows use the scaled tolerance', () {
    test('−2 paise, final 3 paise after one year → 5000', () {
      expect(_oneYear(2, 3).basisPoints, 5000);
    });

    test('−50 paise, final 58 paise after one year → 1600', () {
      expect(_oneYear(50, 58).basisPoints, 1600);
    });

    test('newtonXirr no longer stops at the 0.10 start on tiny flows', () {
      // With a fixed 1-paisa tolerance, |NPV(0.10)| < 1 returned 0.10.
      final r = newtonXirr([(days: 0, paise: -2), (days: 365, paise: 3)]);
      expect(r, closeTo(0.5, 1e-6));
    });

    test('bisectionXirr finds 16% on −50 / +58 paise', () {
      final r = bisectionXirr([(days: 0, paise: -50), (days: 365, paise: 58)]);
      expect(r, closeTo(0.16, 1e-6));
    });
  });

  test('a normal holding is unchanged: lump sum over two years → 999', () {
    final r = _rate(
      xirr(
        flows: [CashFlow(_d('2020-01-01'), Money.fromRupees(-1000))],
        finalValue: Money.fromRupees(1210),
        asOf: _d('2022-01-01'),
      ),
    );
    expect(r.basisPoints, 999);
    expect(r.shortPeriod, isFalse);
  });
}
