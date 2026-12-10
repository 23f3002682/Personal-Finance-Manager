import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/domain/budget.dart';
import 'package:expense_manager/features/budgets/domain/budget_month.dart';
import 'package:expense_manager/features/budgets/domain/budget_status.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:flutter_test/flutter_test.dart';

final _mar = YearMonth(2024, 3);
final _flags = ReportFlags(unclassifiedCount: 2, inTransit: true);

/// A line whose own part is [own] and whose single child (if any) adds
/// [child], so tests can tell `total` from `own`.
CategorySpend _line(String? id, int own, [int child = 0]) => CategorySpend(
  categoryId: id,
  own: Money(own),
  children: [
    if (child != 0) ChildSpend(categoryId: '$id-kid', amount: Money(child)),
  ],
  childrenTotal: Money(child),
  total: Money(own + child),
);

SpendingByCategory _spending(
  List<CategorySpend> lines, {
  ReportPeriod? period,
  String? tagId,
}) => SpendingByCategory(
  period: period ?? ReportPeriod.month(_mar),
  tagId: tagId,
  lines: lines,
  total: Money(lines.fold(0, (sum, line) => sum + line.total.paise)),
  flags: _flags,
);

Budget _budget(String id, int planned, [YearMonth? month]) =>
    Budget(month: month ?? _mar, categoryId: id, planned: Money(planned));

BudgetMonthView _build(List<Budget> budgets, SpendingByCategory spending) =>
    buildBudgetMonth(month: _mar, budgets: budgets, spending: spending);

void _expectInvariant(BudgetMonthView view, SpendingByCategory spending) {
  expect(view.actual + view.unbudgetedActual, spending.total);
}

void main() {
  test('a budget line takes the category total, own + children', () {
    final spending = _spending([_line('food', 1000, 4000)]);
    final view = _build([_budget('food', 10000)], spending);
    final line = view.lines.single;
    expect(line.categoryId, 'food');
    expect(line.planned, const Money(10000));
    expect(line.actual, const Money(5000));
    expect(line.status, BudgetStatus.ok);
    expect(line.usedBp, 5000);
    expect(view.exists, isTrue);
    expect(view.unbudgeted, isEmpty);
    _expectInvariant(view, spending);
  });

  test('a budget with no spending has actual 0 and status ok', () {
    final spending = _spending([]);
    final view = _build([_budget('travel', 5000)], spending);
    final line = view.lines.single;
    expect(line.actual, Money.zero);
    expect(line.status, BudgetStatus.ok);
    expect(line.usedBp, 0);
    expect(view.planned, const Money(5000));
    expect(view.actual, Money.zero);
    _expectInvariant(view, spending);
  });

  test('spending without a budget is unbudgeted, Uncategorized last', () {
    final spending = _spending([
      _line('shopping', 9000),
      _line('food', 3000, 2000),
      _line('bills', 1000),
      _line(null, 700),
    ]);
    final view = _build([_budget('food', 4000)], spending);
    expect(view.lines.single.actual, const Money(5000));
    expect(view.lines.single.status, BudgetStatus.over);
    expect(view.unbudgeted.map((u) => u.categoryId), [
      'shopping',
      'bills',
      null,
    ]);
    expect(view.unbudgeted.map((u) => u.actual), const [
      Money(9000),
      Money(1000),
      Money(700),
    ]);
    expect(view.unbudgetedActual, const Money(10700));
    _expectInvariant(view, spending);
  });

  test('Uncategorized is unbudgeted even when it is the only line', () {
    final spending = _spending([_line(null, 300)]);
    final view = _build([], spending);
    expect(view.exists, isFalse);
    expect(view.lines, isEmpty);
    expect(view.planned, Money.zero);
    expect(view.actual, Money.zero);
    expect(view.unbudgeted.single.categoryId, isNull);
    expect(view.unbudgetedActual, const Money(300));
    _expectInvariant(view, spending);
  });

  test('lines are ordered by category id and sums add up', () {
    final spending = _spending([
      _line('shopping', 9000),
      _line('food', 3000),
      _line('bills', -500),
      _line(null, 100),
    ]);
    final view = _build([
      _budget('shopping', 8000),
      _budget('food', 6000),
      _budget('bills', 1000),
      _budget('travel', 2000),
    ], spending);
    expect(view.lines.map((l) => l.categoryId), [
      'bills',
      'food',
      'shopping',
      'travel',
    ]);
    expect(view.lines.map((l) => l.status), [
      BudgetStatus.none,
      BudgetStatus.ok,
      BudgetStatus.over,
      BudgetStatus.ok,
    ]);
    expect(view.planned, const Money(17000));
    expect(view.actual, const Money(11500));
    expect(view.unbudgetedActual, const Money(100));
    _expectInvariant(view, spending);
  });

  test('a zero plan with no spending is none, with spending is over', () {
    final spending = _spending([_line('food', 1)]);
    final view = _build([_budget('food', 0), _budget('bills', 0)], spending);
    expect(view.lines.map((l) => l.status), [
      BudgetStatus.none,
      BudgetStatus.over,
    ]);
    expect(view.lines.map((l) => l.usedBp), [null, null]);
  });

  test('flags are the spending flags', () {
    final view = _build([], _spending([]));
    expect(view.flags, _flags);
    expect(view.month, _mar);
  });

  test('lists are unmodifiable', () {
    final view = _build([_budget('food', 1)], _spending([_line(null, 1)]));
    expect(() => view.lines.add(view.lines.first), throwsUnsupportedError);
    expect(
      () => view.unbudgeted.add(view.unbudgeted.first),
      throwsUnsupportedError,
    );
  });

  group('refuses', () {
    test('spending of another month', () {
      final spending = _spending([], period: ReportPeriod.month(_mar.next));
      expect(() => _build([], spending), throwsArgumentError);
    });

    test('spending of a custom period covering the same days', () {
      final spending = _spending(
        [],
        period: ReportPeriod.custom(_mar.firstDay, _mar.lastDay),
      );
      expect(() => _build([], spending), throwsArgumentError);
    });

    test('tag-filtered spending', () {
      final spending = _spending([], tagId: 'trip');
      expect(() => _build([], spending), throwsArgumentError);
    });

    test('a budget of another month', () {
      expect(
        () => _build([_budget('food', 1, _mar.previous)], _spending([])),
        throwsArgumentError,
      );
    });

    test('two budgets for one category', () {
      expect(
        () => _build([_budget('food', 1), _budget('food', 2)], _spending([])),
        throwsArgumentError,
      );
    });
  });

  test('sums that overflow throw ReportException(overflow)', () {
    const max = Money(0x7FFFFFFFFFFFFFFF);
    expect(
      () => _build([
        Budget(month: _mar, categoryId: 'a', planned: max),
        Budget(month: _mar, categoryId: 'b', planned: max),
      ], _spending([])),
      throwsA(
        isA<ReportException>().having(
          (e) => e.code,
          'code',
          ReportErrorCode.overflow,
        ),
      ),
    );
  });
}
