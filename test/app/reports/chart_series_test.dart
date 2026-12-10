import 'package:expense_manager/app/reports/chart_series.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('chartAmount is rupees', () {
    expect(chartAmount(const Money(123456)), 1234.56);
    expect(chartAmount(const Money(-5)), -0.05);
  });

  test('monthTick is MM/yy', () {
    expect(monthTick(YearMonth(2026, 4)), '04/26');
    expect(monthTick(YearMonth(5, 1)), '01/05');
  });

  test('trailingMonths ends at last, ascending', () {
    final months = trailingMonths(YearMonth(2026, 2), 12);
    expect(months, hasLength(12));
    expect(months.first, YearMonth(2025, 3));
    expect(months.last, YearMonth(2026, 2));
  });

  test('trailingMonths stops at year 1', () {
    expect(trailingMonths(YearMonth(1, 3), 12), [
      YearMonth(1, 1),
      YearMonth(1, 2),
      YearMonth(1, 3),
    ]);
  });

  test('trailingMonths rejects count < 1', () {
    expect(() => trailingMonths(YearMonth(2026, 2), 0), throwsArgumentError);
  });

  test('palette has 8 colours and wraps', () {
    expect(chartPalette, hasLength(8));
    expect(paletteColor(9), chartPalette[1]);
    expect(paletteColor(0), chartPalette[0]);
  });
}
