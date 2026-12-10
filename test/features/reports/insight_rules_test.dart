import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insight_rules.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:flutter_test/flutter_test.dart';

import 'insight_fixtures.dart';

final _march = YearMonth(2024, 3);

List<CategoryChangeInsight> _categories(
  List<Map<String?, int>> previous,
  Map<String?, int> current, {
  YearMonth? first,
}) => rankedOf(
  inputsOf(spending: current, previous: previous, firstEntryMonth: first),
).whereType<CategoryChangeInsight>().toList();

List<Map<String?, int>> _same(String? id, int paise) => [
  {id: paise},
  {id: paise},
  {id: paise},
];

SavingsRateInsight? _savings(
  int? current,
  List<int?> previous, {
  YearMonth? first,
}) {
  final shown = buildMonthlyInsights(
    inputsOf(
      savingsRateBp: current,
      previousRates: previous,
      firstEntryMonth: first,
    ),
  ).shown;
  return shown.whereType<SavingsRateInsight>().firstOrNull;
}

void main() {
  group('categoryUp / categoryDown', () {
    test('exactly ₹2,000 and exactly 25% → fires', () {
      final c = _categories(_same('food', 800000), {'food': 1000000}).single;
      expect(c.code, InsightCode.categoryUp);
      expect(c.categoryId, 'food');
      expect(c.current, const Money(1000000));
      expect(c.previousAverage, const Money(800000));
      expect(c.change, const Money(200000));
      expect(c.changeBp, 2500);
      expect(c.rankAmount, const Money(200000));
      expect(c.sortKey, 'food');
    });

    test('₹1,999.99 (over 25%) → nothing', () {
      expect(_categories(_same('food', 400000), {'food': 599999}), isEmpty);
    });

    test('24.99% (over ₹2,000) → nothing', () {
      expect(_categories(_same('food', 1000000), {'food': 1249900}), isEmpty);
    });

    test('a fall of the same size → categoryDown', () {
      final c = _categories(_same('food', 800000), {'food': 600000}).single;
      expect(c.code, InsightCode.categoryDown);
      expect(c.change, const Money(-200000));
      expect(c.changeBp, -2500);
      expect(c.rankAmount, const Money(200000));
    });

    test('a category missing this month falls to zero', () {
      final c = _categories(_same('food', 800000), {}).single;
      expect(c.code, InsightCode.categoryDown);
      expect(c.current, Money.zero);
    });

    test('average 0 (new category) → nothing', () {
      expect(_categories([{}, {}, {}], {'food': 5000000}), isEmpty);
    });

    test('average negative (net refunds) → nothing', () {
      expect(
        _categories(
          [
            {'food': -300000},
            {},
            {},
          ],
          {'food': 5000000},
        ),
        isEmpty,
      );
    });

    test('uncategorised (null id) line → nothing', () {
      expect(_categories(_same(null, 800000), {null: 5000000}), isEmpty);
    });

    test('average with a remainder rounds half away from zero', () {
      Money average(List<int> previous) => _categories(
        [
          for (final p in previous) {'food': p},
        ],
        {'food': 5000000},
      ).single.previousAverage;
      expect(average([1000000, 1000000, 1000001]), const Money(1000000));
      expect(average([1000000, 1000001, 1000001]), const Money(1000001));
    });
  });

  group('history guard', () {
    test('first entry in M−3 → category rules run', () {
      final found = _categories(_same('food', 800000), {
        'food': 1000000,
      }, first: insightMonth.addMonths(-3));
      expect(found, hasLength(1));
    });

    test('first entry in M−2 → category rules do not run', () {
      final found = _categories(_same('food', 800000), {
        'food': 1000000,
      }, first: insightMonth.addMonths(-2));
      expect(found, isEmpty);
    });

    test('newMerchant: first entry in M → nothing, in M−1 → runs', () {
      List<Insight> found(YearMonth first) => rankedOf(
        inputsOf(merchants: {'Shop': (500000, 2)}, firstEntryMonth: first),
      );
      expect(found(insightMonth), isEmpty);
      expect(
        found(insightMonth.addMonths(-1)).single,
        isA<NewMerchantInsight>(),
      );
    });

    test('savings rate: first entry in M−2 → nothing', () {
      expect(
        _savings(3000, [1000, 1000, 1000], first: insightMonth.addMonths(-2)),
        isNull,
      );
      expect(
        _savings(3000, [1000, 1000, 1000], first: insightMonth.addMonths(-3)),
        isNotNull,
      );
    });
  });

  group('savingsRateChange', () {
    test('change exactly 500 bp → fires', () {
      final s = _savings(1500, [1000, 1000, 1000])!;
      expect(s.code, InsightCode.savingsRateChange);
      expect(s.currentBp, 1500);
      expect(s.previousAverageBp, 1000);
      expect(s.changeBp, 500);
      expect(s.rankAmount, Money.zero);
      expect(s.sortKey, '');
    });

    test('499 bp → nothing', () {
      expect(_savings(1499, [1000, 1000, 1000]), isNull);
    });

    test('−500 bp → fires', () {
      expect(_savings(500, [1000, 1000, 1000])!.changeBp, -500);
    });

    test('one previous month with income ≤ 0 (rate null) → nothing', () {
      expect(_savings(3000, [1000, null, 1000]), isNull);
    });

    test('this month null → nothing', () {
      expect(_savings(null, [1000, 1000, 1000]), isNull);
    });

    test('average rounds half away from zero, negatives included', () {
      expect(_savings(3000, [100, 100, 101])!.previousAverageBp, 100);
      expect(_savings(3000, [100, 101, 101])!.previousAverageBp, 101);
      expect(_savings(3000, [-1, -1, -2])!.previousAverageBp, -1);
      expect(_savings(3000, [-1, -2, -2])!.previousAverageBp, -2);
    });
  });

  group('netWorthSplit and empty months', () {
    test('always first, from the net-worth change', () {
      final result = buildMonthlyInsights(inputsOf());
      final split = result.shown.single as NetWorthSplitInsight;
      expect(split.code, InsightCode.netWorthSplit);
      expect(split.change, const Money(30000));
      expect(split.saved, const Money(30000));
      expect(split.market, Money.zero);
      expect(split.other, Money.zero);
      expect(split.rankAmount, Money.zero);
      expect(split.sortKey, '');
      expect(result.hiddenCount, 0);
      expect(result.month, insightMonth);
    });

    test('unknown market and other stay null, never 0', () {
      final split =
          buildMonthlyInsights(
                inputsOf(
                  netWorthOverride: netWorthOf(
                    insightMonth,
                    knownValues: false,
                  ),
                ),
              ).shown.single
              as NetWorthSplitInsight;
      expect(split.market, isNull);
      expect(split.other, isNull);
    });

    test('empty ledger month with history → only netWorthSplit', () {
      // Small earlier spending: a fall to zero stays under ₹2,000.
      final result = buildMonthlyInsights(
        inputsOf(
          previous: _same('food', 150000),
          seenBefore: {'Shop'},
          previousRates: [1000, 1000, 1000],
        ),
      );
      expect(result.shown.single, isA<NetWorthSplitInsight>());
    });

    test('no entries at all (firstEntryMonth null) → only netWorthSplit', () {
      final result = buildMonthlyInsights(
        inputsOf(
          noEntries: true,
          spending: {'food': 5000000},
          previous: _same('food', 800000),
          merchants: {'Shop': (500000, 1)},
          savingsRateBp: 5000,
          previousRates: [1000, 1000, 1000],
        ),
      );
      expect(result.shown.single, isA<NetWorthSplitInsight>());
    });

    test('flags are the month\'s own', () {
      final flags = ReportFlags(unclassifiedCount: 2, staleValues: true);
      expect(buildMonthlyInsights(inputsOf(flags: flags)).flags, flags);
    });
  });

  group('hostile input → ArgumentError', () {
    test('wrong list lengths', () {
      expect(
        () => buildMonthlyInsights(inputsOf(previous: [{}, {}])),
        throwsArgumentError,
      );
      expect(
        () => buildMonthlyInsights(inputsOf(previous: [{}, {}, {}, {}])),
        throwsArgumentError,
      );
      expect(
        () => buildMonthlyInsights(inputsOf(previousRates: [1, 2])),
        throwsArgumentError,
      );
    });

    test('mismatched periods', () {
      for (final inputs in [
        inputsOf(spendingOverride: spendingOf(_march, {})),
        inputsOf(merchantsOverride: merchantsOf(_march, {})),
        inputsOf(netWorthOverride: netWorthOf(_march)),
        inputsOf(budget: budgetOf(_march)),
      ]) {
        expect(() => buildMonthlyInsights(inputs), throwsArgumentError);
      }
    });

    test('expense outside M−6..M', () {
      for (final date in [LocalDate(2023, 9, 30), LocalDate(2024, 5, 1)]) {
        expect(
          () => buildMonthlyInsights(
            inputsOf(expenses: [expenseOf('x', date, 100)]),
          ),
          throwsArgumentError,
        );
      }
    });

    test('duplicate entry ids', () {
      expect(
        () => buildMonthlyInsights(
          inputsOf(
            expenses: [
              expenseOf('x', LocalDate(2024, 1, 5), 100),
              expenseOf('x', LocalDate(2024, 2, 5), 200),
            ],
          ),
        ),
        throwsArgumentError,
      );
    });
  });
}
