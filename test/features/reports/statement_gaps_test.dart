import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/imports/services/coverage.dart';
import 'package:expense_manager/features/reports/services/statement_gaps.dart';
import 'package:flutter_test/flutter_test.dart';

final _months = [YearMonth(2024, 1), YearMonth(2024, 2), YearMonth(2024, 3)];

CoverageGrid _grid(Map<String, List<CoverageStatus>> rows) => CoverageGrid(
  accountIds: rows.keys.toList(),
  months: _months,
  cells: {
    for (final row in rows.entries)
      row.key: {
        for (var i = 0; i < _months.length; i++) _months[i]: row.value[i],
      },
  },
);

const _missing = CoverageStatus.missing;
const _incomplete = CoverageStatus.incomplete;
const _reconciled = CoverageStatus.reconciled;

void main() {
  final opened = {'a': LocalDate(2024, 1, 1)};
  final afterMarch = LocalDate(2024, 4, 15);

  test('incomplete and missing are counted separately', () {
    final grid = _grid({
      'a': [_missing, _incomplete, _reconciled],
      'b': [_incomplete, _incomplete, _missing],
    });
    final gaps = statementGaps(
      grid: grid,
      openingDates: {...opened, 'b': LocalDate(2023, 12, 31)},
      today: afterMarch,
    );
    expect(gaps, (incomplete: 3, missing: 2));
  });

  test('an account opened after the 1st skips its first month', () {
    final grid = _grid({
      'a': [_missing, _missing, _missing],
    });
    final gaps = statementGaps(
      grid: grid,
      openingDates: {'a': LocalDate(2024, 1, 2)},
      today: afterMarch,
    );
    expect(gaps, (incomplete: 0, missing: 2));
  });

  test('an account opened on the 1st counts its first month', () {
    final grid = _grid({
      'a': [_missing, _reconciled, _reconciled],
    });
    final gaps = statementGaps(
      grid: grid,
      openingDates: opened,
      today: afterMarch,
    );
    expect(gaps, (incomplete: 0, missing: 1));
  });

  test('the running month is skipped', () {
    final grid = _grid({
      'a': [_reconciled, _reconciled, _missing],
    });
    final gaps = statementGaps(
      grid: grid,
      openingDates: opened,
      today: LocalDate(2024, 3, 15),
    );
    expect(gaps, (incomplete: 0, missing: 0));
  });

  test("today on the month's last day still skips it", () {
    final grid = _grid({
      'a': [_reconciled, _incomplete, _missing],
    });
    expect(
      statementGaps(
        grid: grid,
        openingDates: opened,
        today: LocalDate(2024, 3, 31),
      ),
      (incomplete: 1, missing: 0),
    );
    expect(
      statementGaps(
        grid: grid,
        openingDates: opened,
        today: LocalDate(2024, 4, 1),
      ),
      (incomplete: 1, missing: 1),
    );
  });

  test('an empty grid has no gaps', () {
    final grid = CoverageGrid(accountIds: [], months: _months, cells: {});
    expect(
      statementGaps(grid: grid, openingDates: const {}, today: afterMarch),
      (incomplete: 0, missing: 0),
    );
  });

  test('an account missing from openingDates throws StateError', () {
    final grid = _grid({
      'a': [_reconciled, _reconciled, _reconciled],
      'ghost': [_reconciled, _reconciled, _reconciled],
    });
    expect(
      () => statementGaps(grid: grid, openingDates: opened, today: afterMarch),
      throwsStateError,
    );
  });
}
