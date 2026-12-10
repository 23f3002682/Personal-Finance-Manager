import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:flutter_test/flutter_test.dart';

LocalDate _d(String iso) => LocalDate.parse(iso);
YearMonth _m(String iso) => YearMonth.parse(iso);
FinancialYear _fy(int year, [int startMonth = 4]) =>
    FinancialYear(startYear: year, startMonth: startMonth);

void _expectRange(ReportPeriod? p, String from, String to) {
  expect(p, isNotNull);
  expect(p!.from, _d(from));
  expect(p.to, _d(to));
}

void main() {
  group('factories', () {
    test('month: Feb 2024 ends on the 29th, Feb 2023 on the 28th', () {
      final leap = ReportPeriod.month(_m('2024-02'));
      _expectRange(leap, '2024-02-01', '2024-02-29');
      expect(leap.kind, ReportPeriodKind.month);
      expect(leap.startMonth, isNull);
      _expectRange(
        ReportPeriod.month(_m('2023-02')),
        '2023-02-01',
        '2023-02-28',
      );
    });

    test('financial year 2024-25 with start month 4', () {
      final p = ReportPeriod.financialYear(_fy(2024));
      _expectRange(p, '2024-04-01', '2025-03-31');
      expect(p.kind, ReportPeriodKind.financialYear);
      expect(p.startMonth, 4);
    });

    test('quarters of an April financial year', () {
      final q1 = ReportPeriod.quarter(_fy(2024), 1);
      _expectRange(q1, '2024-04-01', '2024-06-30');
      expect(q1.kind, ReportPeriodKind.quarter);
      expect(q1.startMonth, 4);
      _expectRange(
        ReportPeriod.quarter(_fy(2024), 2),
        '2024-07-01',
        '2024-09-30',
      );
      _expectRange(
        ReportPeriod.quarter(_fy(2024), 3),
        '2024-10-01',
        '2024-12-31',
      );
      _expectRange(
        ReportPeriod.quarter(_fy(2024), 4),
        '2025-01-01',
        '2025-03-31',
      );
    });

    test('quarters of a January financial year', () {
      _expectRange(
        ReportPeriod.quarter(_fy(2024, 1), 1),
        '2024-01-01',
        '2024-03-31',
      );
      _expectRange(
        ReportPeriod.quarter(_fy(2024, 1), 4),
        '2024-10-01',
        '2024-12-31',
      );
    });

    test('quarter 0 and 5 throw RangeError', () {
      expect(() => ReportPeriod.quarter(_fy(2024), 0), throwsRangeError);
      expect(() => ReportPeriod.quarter(_fy(2024), 5), throwsRangeError);
    });

    test('calendar year covers 1 Jan..31 Dec; out of range throws', () {
      final p = ReportPeriod.calendarYear(2024);
      _expectRange(p, '2024-01-01', '2024-12-31');
      expect(p.kind, ReportPeriodKind.calendarYear);
      expect(p.startMonth, isNull);
      expect(() => ReportPeriod.calendarYear(0), throwsRangeError);
      expect(() => ReportPeriod.calendarYear(10000), throwsRangeError);
    });

    test('custom: from after to throws ArgumentError; single day is valid', () {
      expect(
        () => ReportPeriod.custom(_d('2024-03-02'), _d('2024-03-01')),
        throwsArgumentError,
      );
      final day = ReportPeriod.custom(_d('2024-03-01'), _d('2024-03-01'));
      _expectRange(day, '2024-03-01', '2024-03-01');
      expect(day.kind, ReportPeriodKind.custom);
      expect(day.months, [_m('2024-03')]);
    });
  });

  group('months and contains', () {
    test('months of 2024-01-31..2024-03-01 = Jan, Feb, Mar', () {
      final p = ReportPeriod.custom(_d('2024-01-31'), _d('2024-03-01'));
      expect(p.months, [_m('2024-01'), _m('2024-02'), _m('2024-03')]);
      expect(() => p.months.add(_m('2024-04')), throwsUnsupportedError);
    });

    test('months of a financial year spans two calendar years', () {
      final months = ReportPeriod.financialYear(_fy(2024)).months;
      expect(months.length, 12);
      expect(months.first, _m('2024-04'));
      expect(months.last, _m('2025-03'));
    });

    test('contains is inclusive on both ends', () {
      final p = ReportPeriod.custom(_d('2024-03-01'), _d('2024-03-10'));
      expect(p.contains(_d('2024-03-01')), isTrue);
      expect(p.contains(_d('2024-03-10')), isTrue);
      expect(p.contains(_d('2024-03-05')), isTrue);
      expect(p.contains(_d('2024-02-29')), isFalse);
      expect(p.contains(_d('2024-03-11')), isFalse);
    });
  });

  group('previous()', () {
    test('Jan 2024 -> Dec 2023', () {
      expect(
        ReportPeriod.month(_m('2024-01')).previous(),
        ReportPeriod.month(_m('2023-12')),
      );
    });

    test('Q1 FY 2024-25 -> Q4 FY 2023-24', () {
      final prev = ReportPeriod.quarter(_fy(2024), 1).previous();
      _expectRange(prev, '2024-01-01', '2024-03-31');
      expect(prev, ReportPeriod.quarter(_fy(2023), 4));
    });

    test('Q3 -> Q2 of the same financial year', () {
      expect(
        ReportPeriod.quarter(_fy(2024), 3).previous(),
        ReportPeriod.quarter(_fy(2024), 2),
      );
    });

    test('financial year -> previous financial year, same start month', () {
      final prev = ReportPeriod.financialYear(_fy(2024)).previous();
      expect(prev, ReportPeriod.financialYear(_fy(2023)));
      expect(prev!.startMonth, 4);
      expect(
        ReportPeriod.financialYear(_fy(2024, 7)).previous(),
        ReportPeriod.financialYear(_fy(2023, 7)),
      );
    });

    test('calendar year -> previous year', () {
      expect(
        ReportPeriod.calendarYear(2024).previous(),
        ReportPeriod.calendarYear(2023),
      );
    });

    test('custom 2024-03-01..2024-03-10 -> 2024-02-20..2024-02-29', () {
      final prev = ReportPeriod.custom(
        _d('2024-03-01'),
        _d('2024-03-10'),
      ).previous();
      expect(prev, ReportPeriod.custom(_d('2024-02-20'), _d('2024-02-29')));
    });

    test('single-day custom -> the day before', () {
      final prev = ReportPeriod.custom(
        _d('2024-03-01'),
        _d('2024-03-01'),
      ).previous();
      expect(prev, ReportPeriod.custom(_d('2024-02-29'), _d('2024-02-29')));
    });

    test('returns null before year 1', () {
      expect(ReportPeriod.month(_m('0001-01')).previous(), isNull);
      expect(
        ReportPeriod.custom(_d('0001-01-01'), _d('0001-01-05')).previous(),
        isNull,
      );
      // Ten days back from 0001-01-10 would start on 0000-12-31.
      expect(
        ReportPeriod.custom(_d('0001-01-10'), _d('0001-01-20')).previous(),
        isNull,
      );
      expect(ReportPeriod.calendarYear(1).previous(), isNull);
      expect(ReportPeriod.financialYear(_fy(1)).previous(), isNull);
    });

    test('year-1 quarter before the first full financial year is returned', () {
      // No FinancialYear contains 0001-01..03, but the shift stays >= year 1.
      final q1 = ReportPeriod.quarter(_fy(1), 1);
      final prev = q1.previous();
      _expectRange(prev, '0001-01-01', '0001-03-31');
      expect(prev!.kind, ReportPeriodKind.quarter);
      expect(prev.startMonth, 4);
      expect(prev.previous(), isNull);
      expect(q1.sameLastYear(), isNull);
    });

    test('custom period that just fits after year 1 is returned', () {
      final prev = ReportPeriod.custom(
        _d('0001-01-11'),
        _d('0001-01-20'),
      ).previous();
      expect(prev, ReportPeriod.custom(_d('0001-01-01'), _d('0001-01-10')));
    });
  });

  group('previousToDate() (REP-3)', () {
    test('running FY compares with last FY up to the same date', () {
      final fy = ReportPeriod.financialYear(_fy(2026));
      final p = fy.previousToDate(_d('2026-12-10'));
      _expectRange(p, '2025-04-01', '2025-12-10');
      expect(p!.kind, ReportPeriodKind.custom);
    });

    test('running calendar year and quarter', () {
      _expectRange(
        ReportPeriod.calendarYear(2026).previousToDate(_d('2026-03-15')),
        '2025-01-01',
        '2025-03-15',
      );
      _expectRange(
        ReportPeriod.quarter(_fy(2026), 3).previousToDate(_d('2026-11-20')),
        '2026-07-01',
        '2026-08-20',
      );
    });

    test('running month compares with the same days of the month before', () {
      _expectRange(
        ReportPeriod.month(_m('2026-12')).previousToDate(_d('2026-12-10')),
        '2026-11-01',
        '2026-11-10',
      );
    });

    test('the end day clamps to a shorter month, leap years included', () {
      _expectRange(
        ReportPeriod.month(_m('2023-03')).previousToDate(_d('2023-03-30')),
        '2023-02-01',
        '2023-02-28',
      );
      _expectRange(
        ReportPeriod.month(_m('2024-03')).previousToDate(_d('2024-03-30')),
        '2024-02-01',
        '2024-02-29',
      );
      _expectRange(
        ReportPeriod.financialYear(_fy(2027)).previousToDate(_d('2028-02-29')),
        '2026-04-01',
        '2027-02-28',
      );
    });

    test('first day of a running period compares with one day', () {
      _expectRange(
        ReportPeriod.financialYear(_fy(2026)).previousToDate(_d('2026-04-01')),
        '2025-04-01',
        '2025-04-01',
      );
    });

    test('on the last day, after the end, or before the start: whole '
        'previous period', () {
      final march = ReportPeriod.month(_m('2024-03'));
      for (final today in ['2024-03-31', '2024-06-01', '2024-01-15']) {
        expect(march.previousToDate(_d(today)), march.previous());
      }
    });

    test('custom periods are never cut', () {
      final custom = ReportPeriod.custom(_d('2026-12-01'), _d('2026-12-31'));
      expect(custom.previousToDate(_d('2026-12-10')), custom.previous());
    });

    test('null when there is no previous period', () {
      expect(
        ReportPeriod.month(_m('0001-01')).previousToDate(_d('0001-01-05')),
        isNull,
      );
    });
  });

  group('sameLastYear()', () {
    test('Feb 2024 -> Feb 2023 ending on the 28th', () {
      final p = ReportPeriod.month(_m('2024-02')).sameLastYear();
      expect(p, ReportPeriod.month(_m('2023-02')));
      expect(p!.to, _d('2023-02-28'));
    });

    test('quarter -> same quarter of the previous financial year', () {
      expect(
        ReportPeriod.quarter(_fy(2024), 2).sameLastYear(),
        ReportPeriod.quarter(_fy(2023), 2),
      );
    });

    test('financial year and calendar year -> previous()', () {
      final fy = ReportPeriod.financialYear(_fy(2024));
      expect(fy.sameLastYear(), fy.previous());
      final cy = ReportPeriod.calendarYear(2024);
      expect(cy.sameLastYear(), cy.previous());
    });

    test('custom 2024-02-29..2024-03-10 -> 2023-02-28..2023-03-10', () {
      final p = ReportPeriod.custom(
        _d('2024-02-29'),
        _d('2024-03-10'),
      ).sameLastYear();
      expect(p, ReportPeriod.custom(_d('2023-02-28'), _d('2023-03-10')));
    });

    test('returns null before year 1', () {
      expect(ReportPeriod.financialYear(_fy(1, 1)).sameLastYear(), isNull);
      expect(ReportPeriod.financialYear(_fy(1)).sameLastYear(), isNull);
      expect(ReportPeriod.month(_m('0001-12')).sameLastYear(), isNull);
      expect(
        ReportPeriod.custom(_d('0001-06-01'), _d('0002-01-01')).sameLastYear(),
        isNull,
      );
      expect(
        ReportPeriod.month(_m('0002-01')).sameLastYear(),
        ReportPeriod.month(_m('0001-01')),
      );
    });
  });

  group('equality and toString', () {
    test('equal on kind, from, to and start month', () {
      final cal = ReportPeriod.financialYear(_fy(2024, 1));
      final custom = ReportPeriod.custom(_d('2024-01-01'), _d('2024-12-31'));
      expect(cal, ReportPeriod.financialYear(_fy(2024, 1)));
      expect(cal.hashCode, ReportPeriod.financialYear(_fy(2024, 1)).hashCode);
      expect(ReportPeriod.calendarYear(2024) == cal, isFalse);
      expect(custom == ReportPeriod.calendarYear(2024), isFalse);
    });

    test('toString shows kind and range', () {
      expect(
        ReportPeriod.month(_m('2024-02')).toString(),
        'ReportPeriod(month 2024-02-01..2024-02-29)',
      );
    });
  });
}
