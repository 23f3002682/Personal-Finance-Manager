// F15-2 / F15-3 (TASK-129): defensive input checks and 64-bit guards of
// `buildMonthlyInsights`.
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/reports/domain/insight_rules.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:expense_manager/features/reports/domain/spending_breakdowns.dart';
import 'package:flutter_test/flutter_test.dart';

import 'insight_fixtures.dart';

const _minInt64 = -0x7FFFFFFFFFFFFFFF - 1;
const _maxInt64 = 0x7FFFFFFFFFFFFFFF;

/// [base] with [spending], [previousSpending] or [merchants] swapped in.
InsightInputs _with(
  InsightInputs base, {
  SpendingByCategory? spending,
  List<SpendingByCategory>? previousSpending,
  MerchantSpending? merchants,
}) => InsightInputs(
  month: base.month,
  firstEntryMonth: base.firstEntryMonth,
  spending: spending ?? base.spending,
  previousSpending: previousSpending ?? base.previousSpending,
  merchants: merchants ?? base.merchants,
  merchantsSeenBefore: base.merchantsSeenBefore,
  expenses: base.expenses,
  budget: base.budget,
  savingsRateBp: base.savingsRateBp,
  previousSavingsRatesBp: base.previousSavingsRatesBp,
  netWorthChange: base.netWorthChange,
  recurring: base.recurring,
  flags: base.flags,
);

SpendingByCategory _tagged(SpendingByCategory s) => SpendingByCategory(
  period: s.period,
  tagId: 'tag-trip',
  lines: s.lines,
  total: s.total,
  flags: s.flags,
);

YearMonth _previous(int i) => insightMonth.addMonths(-1 - i);

Matcher get _overflow => throwsA(
  isA<ReportException>().having(
    (e) => e.code,
    'code',
    ReportErrorCode.overflow,
  ),
);

void main() {
  final base = inputsOf();

  test('the untouched inputs are accepted', () {
    expect(() => buildMonthlyInsights(_with(base)), returnsNormally);
  });

  group('previous spending must be M−1, M−2, M−3 in order', () {
    test('out of order (M−2, M−1, M−3) → ArgumentError', () {
      final p = base.previousSpending;
      expect(
        () => buildMonthlyInsights(
          _with(base, previousSpending: [p[1], p[0], p[2]]),
        ),
        throwsArgumentError,
      );
    });

    test('a month outside the window (M−4) → ArgumentError', () {
      expect(
        () => buildMonthlyInsights(
          _with(
            base,
            previousSpending: [
              spendingOf(_previous(0), {}),
              spendingOf(_previous(1), {}),
              spendingOf(_previous(3), {}),
            ],
          ),
        ),
        throwsArgumentError,
      );
    });

    test('the insight month itself as M−1 → ArgumentError', () {
      expect(
        () => buildMonthlyInsights(
          _with(
            base,
            previousSpending: [
              spendingOf(insightMonth, {}),
              spendingOf(_previous(1), {}),
              spendingOf(_previous(2), {}),
            ],
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('tag-filtered spending is refused', () {
    test('tagged spending → ArgumentError', () {
      expect(
        () =>
            buildMonthlyInsights(_with(base, spending: _tagged(base.spending))),
        throwsArgumentError,
      );
    });

    test('tagged merchants → ArgumentError', () {
      final m = base.merchants;
      expect(
        () => buildMonthlyInsights(
          _with(
            base,
            merchants: MerchantSpending(
              period: m.period,
              tagId: 'tag-trip',
              lines: m.lines,
              total: m.total,
              flags: m.flags,
            ),
          ),
        ),
        throwsArgumentError,
      );
    });

    for (var i = 0; i < 3; i++) {
      test('tagged previous spending M−${i + 1} → ArgumentError', () {
        final p = [...base.previousSpending];
        p[i] = _tagged(p[i]);
        expect(
          () => buildMonthlyInsights(_with(base, previousSpending: p)),
          throwsArgumentError,
        );
      });
    }
  });

  group('64-bit guards → ReportException(overflow)', () {
    test('savings-rate change of exactly −2^63', () {
      // average 1, current −2^63 + 1: the change fits, its size does not.
      expect(
        () => buildMonthlyInsights(
          inputsOf(savingsRateBp: _minInt64 + 1, previousRates: [1, 1, 1]),
        ),
        _overflow,
      );
    });

    test('savings-rate change of 2^63', () {
      expect(
        () => buildMonthlyInsights(
          inputsOf(savingsRateBp: _maxInt64, previousRates: [-1, -1, -1]),
        ),
        _overflow,
      );
    });

    test('savings-rate change of 2^63 − 1 still works', () {
      final shown = buildMonthlyInsights(
        inputsOf(savingsRateBp: _maxInt64, previousRates: [0, 0, 0]),
      ).shown;
      expect(shown, hasLength(2));
    });

    test('category change whose size leaves 64 bits', () {
      expect(
        () => buildMonthlyInsights(
          inputsOf(
            spending: {'food': _minInt64},
            previous: [
              {'food': 1},
              {'food': 1},
              {'food': 1},
            ],
          ),
        ),
        _overflow,
      );
    });
  });
}
