import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:flutter_test/flutter_test.dart';

final LocalDate _day = LocalDate(2024, 4, 30);

({String categoryId, HoldingValue value}) _item(
  String categoryId,
  int? paise, {
  ValueBasis basis = ValueBasis.nav,
  bool stale = false,
  bool estimate = false,
}) => (
  categoryId: categoryId,
  value: HoldingValue(
    value: paise == null ? null : Money(paise),
    asOf: paise == null ? null : _day,
    basis: paise == null ? ValueBasis.unknown : basis,
    stale: stale,
    estimate: estimate,
  ),
);

({String categoryId, HoldingValue value}) _notHeld(String categoryId) => (
  categoryId: categoryId,
  value: const HoldingValue(
    value: Money.zero,
    asOf: null,
    basis: ValueBasis.notHeld,
  ),
);

void main() {
  test('empty input → zeros and no flags', () {
    final t = totalOf(const []);
    expect(t.knownTotal, Money.zero);
    expect(t.byCategory, isEmpty);
    expect(t.categoriesWithUnknown, isEmpty);
    expect(t.unknownCount, 0);
    expect(t.hasUnknown, isFalse);
    expect(t.hasStale, isFalse);
    expect(t.hasEstimate, isFalse);
  });

  test('known members sum overall and per category, keys ascending', () {
    final t = totalOf([
      _item('stocks', 500),
      _item('mutual_funds', 1000),
      _item('stocks', 250),
    ]);
    expect(t.knownTotal, const Money(1750));
    expect(t.byCategory.keys, ['mutual_funds', 'stocks']);
    expect(t.byCategory['mutual_funds'], const Money(1000));
    expect(t.byCategory['stocks'], const Money(750));
    expect(t.hasUnknown, isFalse);
  });

  test('an unknown member is flagged, never added as complete', () {
    final t = totalOf([
      _item('mutual_funds', 1000),
      _item('stocks', 500),
      _item('stocks', null),
    ]);
    expect(t.knownTotal, const Money(1500));
    expect(t.hasUnknown, isTrue);
    expect(t.unknownCount, 1);
    expect(t.categoriesWithUnknown, ['stocks']);
    expect(t.byCategory['stocks'], const Money(500));
    expect(t.byCategory['mutual_funds'], const Money(1000));
  });

  test('a category whose members are all unknown has 0 and is listed', () {
    final t = totalOf([
      _item('zeta', null),
      _item('alpha', null),
      _item('mid', 300),
    ]);
    expect(t.byCategory, {
      'alpha': Money.zero,
      'mid': const Money(300),
      'zeta': Money.zero,
    });
    expect(t.byCategory.keys, ['alpha', 'mid', 'zeta']);
    expect(t.categoriesWithUnknown, ['alpha', 'zeta']);
    expect(t.unknownCount, 2);
    expect(t.knownTotal, const Money(300));
  });

  test('stale and estimate flags OR over known members', () {
    final t = totalOf([
      _item('a', 100, stale: true),
      _item('b', 200, basis: ValueBasis.accrual, estimate: true),
      _item('c', 300),
    ]);
    expect(t.hasStale, isTrue);
    expect(t.hasEstimate, isTrue);
    expect(t.hasUnknown, isFalse);

    final plain = totalOf([_item('a', 100), _item('b', 200)]);
    expect(plain.hasStale, isFalse);
    expect(plain.hasEstimate, isFalse);
  });

  test('unknown members carry no stale/estimate flag', () {
    final t = totalOf([
      (
        categoryId: 'a',
        value: const HoldingValue(
          value: null,
          asOf: null,
          basis: ValueBasis.unknown,
          stale: true,
          estimate: true,
        ),
      ),
    ]);
    expect(t.hasUnknown, isTrue);
    expect(t.hasStale, isFalse);
    expect(t.hasEstimate, isFalse);
  });

  test('notHeld members add nothing and set no flags', () {
    final t = totalOf([_item('a', 400), _notHeld('a'), _notHeld('b')]);
    expect(t.knownTotal, const Money(400));
    expect(t.byCategory['a'], const Money(400));
    expect(t.byCategory['b'], Money.zero);
    expect(t.hasUnknown, isFalse);
    expect(t.unknownCount, 0);
    expect(t.categoriesWithUnknown, isEmpty);
    expect(t.hasStale, isFalse);
    expect(t.hasEstimate, isFalse);
  });

  test('the result collections cannot be changed', () {
    final t = totalOf([_item('a', null)]);
    expect(() => t.byCategory['x'] = Money.zero, throwsUnsupportedError);
    expect(() => t.categoriesWithUnknown.add('x'), throwsUnsupportedError);
  });
}
