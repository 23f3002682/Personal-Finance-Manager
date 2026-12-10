import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/domain/spend_view.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:flutter_test/flutter_test.dart';

final _march = ReportPeriod.month(YearMonth(2024, 3));

/// `food` with children `groceries` and `restaurants`; `travel` top level.
const _parents = <String, String?>{
  'food': null,
  'groceries': 'food',
  'restaurants': 'food',
  'travel': null,
  'shopping': null,
};

LedgerFact _fact(
  TransactionKind kind,
  int paise, {
  String? category,
  String account = 'bank',
  AccountType type = AccountType.bank,
  EntryDirection direction = EntryDirection.debit,
  YearMonth? month,
}) => LedgerFact(
  accountId: account,
  accountType: type,
  kind: kind,
  direction: direction,
  categoryId: category,
  month: month ?? YearMonth(2024, 3),
  amount: Money(paise),
  count: 1,
);

LedgerFact _expense(
  int paise,
  String? category, {
  String account = 'bank',
  YearMonth? month,
}) => _fact(
  TransactionKind.expense,
  paise,
  category: category,
  account: account,
  month: month,
);

LedgerFact _refund(int paise, String? category) => _fact(
  TransactionKind.refund,
  paise,
  category: category,
  direction: EntryDirection.credit,
);

SpendingByCategory _build(
  List<LedgerFact> facts, {
  Map<String, String?> parentOf = _parents,
  ReportFlags? flags,
  String? tagId,
  ReportPeriod? period,
}) => buildSpendingByCategory(
  facts: FactSet(period: period ?? _march, facts: facts),
  parentOf: parentOf,
  flags: flags ?? ReportFlags.none,
  tagId: tagId,
);

CategorySpend _line(SpendingByCategory result, String? id) =>
    result.lines.singleWhere((line) => line.categoryId == id);

List<String?> _order(SpendingByCategory result) => [
  for (final line in result.lines) line.categoryId,
];

Map<String, Money> _kids(CategorySpend line) => {
  for (final child in line.children) child.categoryId: child.amount,
};

void main() {
  group('buildSpendingByCategory', () {
    test('a parent shows own + children; the grand total counts each leaf '
        'once', () {
      final result = _build([
        _expense(1000, 'food'),
        _expense(3000, 'groceries'),
        _expense(500, 'restaurants'),
      ]);
      final food = _line(result, 'food');
      expect(food.own, const Money(1000));
      expect(_kids(food), {
        'groceries': const Money(3000),
        'restaurants': const Money(500),
      });
      expect(_kids(food).keys, ['groceries', 'restaurants']);
      expect(food.childrenTotal, const Money(3500));
      expect(food.total, const Money(4500));
      expect(result.lines, hasLength(1));
      expect(result.total, const Money(4500));
    });

    test('refunds above spending give negative child and line amounts', () {
      final result = _build([
        _expense(200, 'groceries'),
        _refund(700, 'groceries'),
      ]);
      final food = _line(result, 'food');
      expect(food.own, Money.zero);
      expect(_kids(food), {'groceries': const Money(-500)});
      expect(food.childrenTotal, const Money(-500));
      expect(food.total, const Money(-500));
      expect(result.total, const Money(-500));
    });

    test('an expense cancelled by its refund is still listed at zero', () {
      final result = _build([
        _expense(100, 'restaurants'),
        _refund(100, 'restaurants'),
      ]);
      final food = _line(result, 'food');
      expect(_kids(food), {'restaurants': Money.zero});
      expect(food.total, Money.zero);
      expect(result.total, Money.zero);
    });

    test('a card purchase counts; card payment, income, transfer, investment, '
        'adjustment and unclassified do not', () {
      const card = AccountType.creditCard;
      const credit = EntryDirection.credit;
      final result = _build([
        _fact(TransactionKind.expense, 4000, category: 'shopping', type: card),
        _fact(TransactionKind.cardPayment, 4000, type: card, direction: credit),
        _fact(TransactionKind.cardPayment, 4000),
        _fact(TransactionKind.income, 9000, direction: credit),
        _fact(TransactionKind.transfer, 1500, category: 'travel'),
        _fact(TransactionKind.investment, 2500, category: 'travel'),
        _fact(TransactionKind.adjustment, 300, category: 'travel'),
        _fact(TransactionKind.unclassified, 700, category: 'travel'),
        _fact(TransactionKind.reimbursement, 600, direction: credit),
      ]);
      expect(_order(result), ['shopping']);
      expect(_line(result, 'shopping').own, const Money(4000));
      expect(result.total, const Money(4000));
    });

    test('a null category is Uncategorized, last even when the largest', () {
      final result = _build([
        _expense(90000, null),
        _expense(100, 'travel'),
        _expense(500, 'shopping'),
      ]);
      expect(_order(result), ['shopping', 'travel', null]);
      final none = result.lines.last;
      expect(none.own, const Money(90000));
      expect(none.children, isEmpty);
      expect(none.total, const Money(90000));
      expect(result.total, const Money(90600));
    });

    test('lines sort by total then id; children by amount then id', () {
      final result = _build([
        _expense(300, 'travel'),
        _expense(300, 'shopping'),
        _expense(100, 'food'),
        _expense(200, 'restaurants'),
        _expense(200, 'groceries'),
      ]);
      expect(_order(result), ['food', 'shopping', 'travel']);
      expect(_kids(_line(result, 'food')).keys, ['groceries', 'restaurants']);
      final mixed = _build([
        _expense(100, 'groceries'),
        _expense(900, 'restaurants'),
      ]);
      expect(_kids(_line(mixed, 'food')).keys, ['restaurants', 'groceries']);
    });

    test('results are unmodifiable and carry period, tag and flags', () {
      final flags = ReportFlags(unclassifiedCount: 2);
      final result = _build(
        [_expense(100, 'groceries')],
        flags: flags,
        tagId: 'tag-a',
      );
      expect(result.period, _march);
      expect(result.tagId, 'tag-a');
      expect(result.flags, same(flags));
      expect(() => result.lines.clear(), throwsUnsupportedError);
      expect(
        () => result.lines.single.children.clear(),
        throwsUnsupportedError,
      );
    });

    test('roll-up follows the current parent map', () {
      final facts = [_expense(800, 'groceries'), _expense(200, 'restaurants')];
      final before = _build(facts);
      expect(_order(before), ['food']);
      expect(_line(before, 'food').total, const Money(1000));

      final moved = _build(
        facts,
        parentOf: {..._parents, 'groceries': 'shopping'},
      );
      expect(_order(moved), ['shopping', 'food']);
      expect(_kids(_line(moved, 'shopping')), {'groceries': const Money(800)});
      expect(_line(moved, 'shopping').own, Money.zero);
      expect(_kids(_line(moved, 'food')), {'restaurants': const Money(200)});

      final topLevel = _build(
        facts,
        parentOf: {..._parents, 'groceries': null},
      );
      expect(_line(topLevel, 'groceries').own, const Money(800));
      expect(topLevel.total, const Money(1000));
    });

    test('an unknown category or a third level throws StateError', () {
      expect(
        () => _build([_expense(100, 'pets')]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Invalid report row',
          ),
        ),
      );
      expect(
        () => _build(
          [_expense(100, 'organic')],
          parentOf: {..._parents, 'organic': 'groceries'},
        ),
        throwsStateError,
      );
      expect(
        () => _build(
          [_expense(100, 'groceries')],
          parentOf: {'groceries': 'food'},
        ),
        throwsStateError,
      );
    });

    test('the grand total equals spendTotal (purchases) on a mixed set', () {
      final facts = FactSet(
        period: _march,
        facts: [
          _expense(1000, 'food'),
          _expense(3000, 'groceries'),
          _expense(2500, 'groceries', account: 'wallet'),
          _refund(400, 'groceries'),
          _expense(700, null),
          _fact(
            TransactionKind.expense,
            5000,
            category: 'restaurants',
            account: 'card',
            type: AccountType.creditCard,
          ),
          _fact(TransactionKind.cardPayment, 5000),
          _fact(
            TransactionKind.income,
            99000,
            direction: EntryDirection.credit,
          ),
        ],
      );
      final result = buildSpendingByCategory(
        facts: facts,
        parentOf: _parents,
        flags: ReportFlags.none,
      );
      expect(result.total, spendTotal(facts, LedgerView.purchases));
      expect(result.total, const Money(11800));
      expect(result.total, reportSum(result.lines.map((l) => l.total)));
    });

    test('empty facts give no lines and a zero total', () {
      final result = _build([]);
      expect(result.lines, isEmpty);
      expect(result.total, Money.zero);
    });
  });

  group('growthBp', () {
    test('not available over a zero or negative base', () {
      expect(growthBp(const Money(500), Money.zero), isNull);
      expect(growthBp(const Money(500), const Money(-100)), isNull);
    });

    test('exact, truncating and half-away-from-zero cases', () {
      expect(growthBp(const Money(12500), const Money(10000)), 2500);
      expect(growthBp(const Money(4), const Money(3)), 3333);
      expect(growthBp(const Money(2), const Money(3)), -3333);
      expect(growthBp(const Money(20001), const Money(20000)), 1);
      expect(growthBp(const Money(19999), const Money(20000)), -1);
      expect(growthBp(const Money(8001), const Money(8000)), 1);
      expect(growthBp(const Money(5), const Money(3)), 6667);
      expect(growthBp(Money.zero, const Money(100)), -10000);
      expect(growthBp(const Money(-100), const Money(100)), -20000);
    });

    test('a result beyond 64 bits throws ReportException(overflow)', () {
      expect(
        () => growthBp(const Money(0x7fffffffffffffff), const Money(1)),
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

  group('compareSpending', () {
    test('categories are the union of both sides with zeros', () {
      final current = _build([
        _expense(15500, 'groceries'),
        _expense(300, 'travel'),
        _expense(50, null),
      ]);
      final previous = _build([
        _expense(10000, 'groceries', month: YearMonth(2024, 2)),
        _expense(400, 'shopping', month: YearMonth(2024, 2)),
      ], period: ReportPeriod.month(YearMonth(2024, 2)));
      final result = compareSpending(current, previous);
      expect(result.current, same(current));
      expect(result.previous, same(previous));
      expect(result.previousTotal, const Money(10400));
      expect(result.totalGrowthBp, 5240);
      final lines = {for (final c in result.categories) c.categoryId: c};
      expect(result.categories.map((c) => c.categoryId), [
        'food',
        'shopping',
        'travel',
        null,
      ]);
      expect(lines['food']!.current, const Money(15500));
      expect(lines['food']!.previous, const Money(10000));
      expect(lines['food']!.growthBp, 5500);
      expect(lines['shopping']!.current, Money.zero);
      expect(lines['shopping']!.previous, const Money(400));
      expect(lines['shopping']!.growthBp, -10000);
      expect(lines['travel']!.previous, Money.zero);
      expect(lines['travel']!.growthBp, isNull);
      expect(lines[null]!.current, const Money(50));
      expect(lines[null]!.previous, Money.zero);
      expect(() => result.categories.clear(), throwsUnsupportedError);
    });

    test('no comparable period: every previous and growth is null', () {
      final period = ReportPeriod.month(YearMonth(1, 1));
      expect(period.previous(), isNull);
      expect(period.sameLastYear(), isNull);
      final current = _build([
        _expense(100, 'groceries', month: YearMonth(1, 1)),
        _expense(5, null, month: YearMonth(1, 1)),
      ], period: period);
      final result = compareSpending(current, null);
      expect(result.previous, isNull);
      expect(result.previousTotal, isNull);
      expect(result.totalGrowthBp, isNull);
      expect(result.categories.map((c) => c.categoryId), ['food', null]);
      for (final line in result.categories) {
        expect(line.previous, isNull);
        expect(line.growthBp, isNull);
      }
      expect(result.categories.first.current, const Money(100));
    });

    test('different tags throw ArgumentError', () {
      final tagged = _build([], tagId: 'tag-a');
      expect(
        () => compareSpending(tagged, _build([], tagId: 'tag-b')),
        throwsArgumentError,
      );
      expect(() => compareSpending(tagged, _build([])), throwsArgumentError);
      expect(
        compareSpending(tagged, _build([], tagId: 'tag-a')).totalGrowthBp,
        isNull,
      );
    });
  });
}
