import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/domain/budget_month.dart';
import 'package:expense_manager/features/budgets/domain/budget_status.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:flutter_test/flutter_test.dart';

import 'insight_fixtures.dart';

// April 2024: samples come from 2023-10-01 … 2024-03-31.
final _oct1 = LocalDate(2023, 10, 1);
final _jan = LocalDate(2024, 1, 10);
final _mar31 = LocalDate(2024, 3, 31);
final _apr1 = LocalDate(2024, 4, 1);
final _apr30 = LocalDate(2024, 4, 30);

List<LargeTransactionInsight> _large(List<InsightExpense> expenses) =>
    rankedOf(inputsOf(expenses: expenses))
        .whereType<LargeTransactionInsight>()
        .toList();

List<InsightExpense> _samples(
  List<int> paise, {
  String category = 'food',
  LocalDate? on,
}) => [
  for (var i = 0; i < paise.length; i++)
    expenseOf('s$category$i', on ?? _jan, paise[i], category: category),
];

List<NewMerchantInsight> _merchants(
  Map<String?, (int, int)> lines, {
  Set<String> seen = const {},
}) =>
    rankedOf(inputsOf(merchants: lines, seenBefore: seen))
        .whereType<NewMerchantInsight>()
        .toList();

BudgetLine _line(String id, int planned, int actual) => BudgetLine(
  categoryId: id,
  planned: Money(planned),
  actual: Money(actual),
  status: budgetStatus(planned: Money(planned), actual: Money(actual)),
  usedBp: usedBp(planned: Money(planned), actual: Money(actual)),
);

void main() {
  group('largeTransaction', () {
    test('exactly ₹10,000 at more than 3× the median → fires', () {
      final found = _large([
        ..._samples([300000, 300000, 300000]),
        expenseOf('big', _apr30, 1000000, merchant: 'Shop'),
      ]).single;
      expect(found.entryId, 'big');
      expect(found.date, _apr30);
      expect(found.categoryId, 'food');
      expect(found.merchant, 'Shop');
      expect(found.amount, const Money(1000000));
      expect(found.median, const Money(300000));
      expect(found.timesMedian, 3);
      expect(found.rankAmount, const Money(1000000));
      expect(found.sortKey, 'big');
    });

    test('₹9,999.99 → nothing', () {
      expect(
        _large([
          ..._samples([1, 1, 1]),
          expenseOf('big', _apr1, 999999),
        ]),
        isEmpty,
      );
    });

    test('exactly 3× the median → fires; 3× − 1 paisa → not', () {
      final samples = _samples([400000, 500000, 600000]);
      expect(
        _large([...samples, expenseOf('big', _apr1, 1500000)]),
        hasLength(1),
      );
      expect(_large([...samples, expenseOf('big', _apr1, 1499999)]), isEmpty);
    });

    test('2 samples → nothing', () {
      expect(
        _large([
          ..._samples([1, 1]),
          expenseOf('big', _apr1, 5000000),
        ]),
        isEmpty,
      );
    });

    test('samples only from the month itself → nothing', () {
      expect(
        _large([
          ..._samples([1, 1, 1], on: _apr1),
          expenseOf('big', _apr30, 5000000),
        ]),
        isEmpty,
      );
    });

    test('even sample count: middle sum 3 paise → median 2 (half up)', () {
      final found = _large([
        ..._samples([1, 1, 2, 2]),
        expenseOf('big', _apr1, 1000000),
      ]).single;
      expect(found.median, const Money(2));
      expect(found.timesMedian, 500000);
    });

    test('odd sample count takes the middle, unsorted input', () {
      final found = _large([
        ..._samples([900000, 100000, 200000]),
        expenseOf('big', _apr1, 1000000),
      ]).single;
      expect(found.median, const Money(200000));
      expect(found.timesMedian, 5);
    });

    test('a sample on M−6.firstDay counts', () {
      final found = _large([
        expenseOf('early', _oct1, 100),
        expenseOf('late', _mar31, 100),
        expenseOf('mid', _jan, 100),
        expenseOf('big', _apr1, 1000000),
      ]);
      expect(found, hasLength(1));
    });

    test('a different category\'s expenses are not samples', () {
      expect(
        _large([
          ..._samples([1, 1, 1], category: 'travel'),
          expenseOf('big', _apr1, 5000000),
        ]),
        isEmpty,
      );
    });

    test('an uncategorised expense is neither checked nor a sample', () {
      expect(
        _large([
          ..._samples([1, 1, 1]),
          expenseOf('big', _apr1, 5000000, category: null),
        ]),
        isEmpty,
      );
      expect(
        _large([
          for (var i = 0; i < 3; i++) expenseOf('u$i', _jan, 1, category: null),
          expenseOf('big', _apr1, 5000000),
        ]),
        isEmpty,
      );
    });
  });

  group('newMerchant', () {
    test('exactly ₹1,000 → fires with its count', () {
      final found = _merchants({'Shop': (100000, 3)}).single;
      expect(found.merchant, 'Shop');
      expect(found.amount, const Money(100000));
      expect(found.count, 3);
      expect(found.rankAmount, const Money(100000));
      expect(found.sortKey, 'Shop');
    });

    test('₹999.99 → nothing', () {
      expect(_merchants({'Shop': (99999, 1)}), isEmpty);
    });

    test('seen before → not new; exact, case-sensitive match', () {
      expect(_merchants({'Shop': (500000, 1)}, seen: {'Shop'}), isEmpty);
      expect(_merchants({'Shop': (500000, 1)}, seen: {'shop'}), hasLength(1));
    });

    test('null merchant → nothing', () {
      expect(_merchants({null: (500000, 1)}), isEmpty);
    });
  });

  group('budgetOver / budgetNear', () {
    test('no budget month (exists == false) → nothing', () {
      final found = rankedOf(
        inputsOf(
          budget: budgetOf(insightMonth, [_line('food', 100, 500)], false),
        ),
      );
      expect(found, isEmpty);
    });

    test('over, warning, ok and none lines → only the first two', () {
      final found = rankedOf(
        inputsOf(
          budget: budgetOf(insightMonth, [
            _line('a-over', 100000, 130000),
            _line('b-near', 100000, 90000),
            _line('c-ok', 100000, 10000),
            _line('d-none', 100000, -5000),
          ]),
        ),
      ).cast<BudgetInsight>();
      expect(found.map((i) => (i.code, i.categoryId, i.rankAmount.paise)), [
        (InsightCode.budgetNear, 'b-near', 90000),
        (InsightCode.budgetOver, 'a-over', 30000),
      ]);
      final over = found.last;
      expect(over.planned, const Money(100000));
      expect(over.actual, const Money(130000));
      expect(over.usedBp, 13000);
    });

    test('plan 0 with spending → budgetOver ranked by actual', () {
      final found =
          rankedOf(
                inputsOf(budget: budgetOf(insightMonth, [_line('x', 0, 7000)])),
              ).single
              as BudgetInsight;
      expect(found.code, InsightCode.budgetOver);
      expect(found.rankAmount, const Money(7000));
      expect(found.usedBp, isNull);
    });
  });

  group('recurringChanged', () {
    RecurringDifference diff(String id, int expected, int actual) =>
        RecurringDifference(
          scheduleId: id,
          scheduleName: 'Name $id',
          expected: Money(expected),
          actual: Money(actual),
        );

    test('different amounts → signed difference, positive rank', () {
      final found = rankedOf(
        inputsOf(
          recurring: [diff('up', 100000, 120000), diff('down', 100000, 70000)],
        ),
      ).cast<RecurringChangedInsight>();
      expect(
        found.map(
          (i) => (i.scheduleId, i.difference.paise, i.rankAmount.paise),
        ),
        [('down', -30000, 30000), ('up', 20000, 20000)],
      );
      expect(found.first.scheduleName, 'Name down');
      expect(found.first.expected, const Money(100000));
      expect(found.first.actual, const Money(70000));
      expect(found.first.sortKey, 'down');
    });

    test('equal amounts → nothing', () {
      expect(
        rankedOf(inputsOf(recurring: [diff('same', 5000, 5000)])),
        isEmpty,
      );
    });
  });
}
