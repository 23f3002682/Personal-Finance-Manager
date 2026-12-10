import 'package:expense_manager/core/dates/local_date.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LocalDate', () {
    test('parses and formats ISO dates', () {
      final d = LocalDate.parse('2025-03-07');
      expect(d.year, 2025);
      expect(d.month, 3);
      expect(d.day, 7);
      expect(d.toIso(), '2025-03-07');
    });

    test('rejects invalid dates', () {
      expect(LocalDate.tryParse('2025-02-30'), isNull);
      expect(LocalDate.tryParse('2025-13-01'), isNull);
      expect(LocalDate.tryParse('2025-1-1'), isNull);
      expect(LocalDate.tryParse('01/02/2025'), isNull);
      expect(() => LocalDate(2025, 4, 31), throwsRangeError);
      expect(() => LocalDate.parse('nope'), throwsFormatException);
    });

    test('enforces persistence-safe years in constructors and parsers', () {
      for (final year in [
        -9223372036854775808,
        -1,
        0,
        10000,
        9223372036854775807,
      ]) {
        expect(() => LocalDate(year, 1, 1), throwsRangeError);
        expect(() => LocalDate.daysInMonth(year, 2), throwsRangeError);
      }
      for (final iso in [
        '0000-01-01',
        '-001-01-01',
        '10000-01-01',
        '2025-03-07\n',
        ' 2025-03-07',
        '2025-03-07 ',
      ]) {
        expect(LocalDate.tryParse(iso), isNull, reason: iso);
        expect(() => LocalDate.parse(iso), throwsFormatException, reason: iso);
      }
      expect(
        () => LocalDate.fromDateTime(DateTime.utc(0, 1, 1)),
        throwsRangeError,
      );
      expect(
        () => LocalDate.fromDateTime(DateTime.utc(10000, 1, 1)),
        throwsRangeError,
      );
      expect(LocalDate.parse('0001-01-01').toIso(), '0001-01-01');
      expect(LocalDate.parse('9999-12-31').toIso(), '9999-12-31');
      expect(() => LocalDate.daysInMonth(2025, 0), throwsRangeError);
      expect(() => LocalDate.daysInMonth(2025, 13), throwsRangeError);
    });

    test(
      'day arithmetic cannot leave the supported years or wrap Duration',
      () {
        final first = LocalDate(1, 1, 1);
        final last = LocalDate(9999, 12, 31);
        final span = last.differenceInDays(first);
        expect(span, 3652058);
        expect(first.addDays(span), last);
        expect(last.addDays(-span), first);
        expect(first.addDays(0), first);
        expect(last.addDays(0), last);
        expect(first.addDays(1), LocalDate(1, 1, 2));
        expect(last.addDays(-1), LocalDate(9999, 12, 30));
        for (final operation in <LocalDate Function()>[
          () => first.addDays(-1),
          () => last.addDays(1),
          () => first.addDays(span + 1),
          () => last.addDays(-span - 1),
          () => first.addDays(-9223372036854775808),
          () => first.addDays(9223372036854775807),
          () => first.addDays(72057594037927936),
        ]) {
          expect(operation, throwsRangeError);
        }
      },
    );

    test('month arithmetic stays within supported years', () {
      final first = LocalDate(1, 1, 1);
      final last = LocalDate(9999, 12, 31);
      expect(first.addMonths(119987), LocalDate(9999, 12, 1));
      expect(last.addMonths(-119987), LocalDate(1, 1, 31));
      expect(first.addMonths(0), first);
      expect(last.addMonths(0), last);
      for (final operation in <LocalDate Function()>[
        () => first.addMonths(-1),
        () => last.addMonths(1),
        () => first.addMonths(119988),
        () => last.addMonths(-119988),
        () => first.addMonths(-9223372036854775808),
        () => first.addMonths(9223372036854775807),
      ]) {
        expect(operation, throwsRangeError);
      }
    });

    test('leap years', () {
      expect(LocalDate.isLeapYear(2024), isTrue);
      expect(LocalDate.isLeapYear(1900), isFalse);
      expect(LocalDate.isLeapYear(2000), isTrue);
      expect(LocalDate.tryParse('2024-02-29'), isNotNull);
      expect(LocalDate.tryParse('2023-02-29'), isNull);
    });

    test('addDays crosses month and year boundaries', () {
      expect(LocalDate(2024, 12, 31).addDays(1), LocalDate(2025, 1, 1));
      expect(LocalDate(2025, 1, 1).addDays(-1), LocalDate(2024, 12, 31));
      expect(LocalDate(2024, 2, 28).addDays(1), LocalDate(2024, 2, 29));
      expect(LocalDate(2023, 2, 28).addDays(1), LocalDate(2023, 3, 1));
    });

    test('addMonths clamps the day', () {
      expect(LocalDate(2025, 1, 31).addMonths(1), LocalDate(2025, 2, 28));
      expect(LocalDate(2024, 1, 31).addMonths(1), LocalDate(2024, 2, 29));
      expect(LocalDate(2025, 12, 15).addMonths(1), LocalDate(2026, 1, 15));
      expect(LocalDate(2025, 1, 15).addMonths(-2), LocalDate(2024, 11, 15));
      expect(LocalDate(2025, 3, 31).addMonths(-1), LocalDate(2025, 2, 28));
    });

    test('comparison and difference', () {
      final a = LocalDate(2025, 3, 1);
      final b = LocalDate(2025, 3, 10);
      expect(a.isBefore(b), isTrue);
      expect(b.isAfter(a), isTrue);
      expect(b.differenceInDays(a), 9);
      expect(a.differenceInDays(b), -9);
      expect(a == LocalDate(2025, 3, 1), isTrue);
      expect(a.hashCode, LocalDate(2025, 3, 1).hashCode);
      expect(
        LocalDate(2025, 1, 1).differenceInDays(LocalDate(2024, 1, 1)),
        366,
      );
    });

    test('ISO string sorts chronologically', () {
      final dates = [
        LocalDate(2025, 12, 31),
        LocalDate(2024, 1, 5),
        LocalDate(2025, 2, 1),
      ]..sort();
      final iso = dates.map((d) => d.toIso()).toList();
      final sortedIso = [...iso]..sort();
      expect(iso, sortedIso);
    });

    test('does not shift with DateTime timezone', () {
      final local = DateTime(2025, 6, 15, 23, 59);
      expect(LocalDate.fromDateTime(local), LocalDate(2025, 6, 15));
    });

    test('weekday is ISO (Mon=1)', () {
      expect(LocalDate(2025, 1, 6).weekday, DateTime.monday);
      expect(LocalDate(2025, 1, 5).weekday, DateTime.sunday);
    });
  });

  group('YearMonth', () {
    test('constructors and parsing enforce years 1 through 9999', () {
      for (final year in [
        -9223372036854775808,
        -1,
        0,
        10000,
        9223372036854775807,
      ]) {
        expect(() => YearMonth(year, 1), throwsRangeError);
      }
      for (final iso in [
        '0000-01',
        '-001-01',
        '10000-01',
        '2025-00',
        '2025-13',
        '2025-07\n',
        ' 2025-07',
        '2025-07 ',
      ]) {
        expect(() => YearMonth.parse(iso), throwsFormatException, reason: iso);
      }
      final first = YearMonth.parse('0001-01');
      final last = YearMonth.parse('9999-12');
      expect(first.toIso(), '0001-01');
      expect(last.toIso(), '9999-12');
      expect(first.firstDay, LocalDate(1, 1, 1));
      expect(last.lastDay, LocalDate(9999, 12, 31));
      expect(first.firstDay.yearMonth, first);
      expect(last.lastDay.yearMonth, last);
      expect(first.isBefore(last), isTrue);
    });

    test('month navigation checks bounds before adding huge offsets', () {
      final first = YearMonth(1, 1);
      final last = YearMonth(9999, 12);
      expect(last.monthsSince(first), 119987);
      expect(first.addMonths(119987), last);
      expect(last.addMonths(-119987), first);
      expect(first.addMonths(0), first);
      expect(last.addMonths(0), last);
      for (final operation in <YearMonth Function()>[
        () => first.previous,
        () => last.next,
        () => first.addMonths(119988),
        () => last.addMonths(-119988),
        () => first.addMonths(-9223372036854775808),
        () => first.addMonths(9223372036854775807),
      ]) {
        expect(operation, throwsRangeError);
      }
    });

    test('first/last day and navigation', () {
      final feb = YearMonth(2024, 2);
      expect(feb.firstDay, LocalDate(2024, 2, 1));
      expect(feb.lastDay, LocalDate(2024, 2, 29));
      expect(feb.next, YearMonth(2024, 3));
      expect(YearMonth(2025, 1).previous, YearMonth(2024, 12));
      expect(YearMonth(2024, 12).next, YearMonth(2025, 1));
      expect(YearMonth(2025, 3).monthsSince(YearMonth(2024, 11)), 4);
      expect(feb.contains(LocalDate(2024, 2, 10)), isTrue);
      expect(feb.contains(LocalDate(2024, 3, 1)), isFalse);
      expect(YearMonth.parse('2025-07').toIso(), '2025-07');
      expect(() => YearMonth.parse('2025-7'), throwsFormatException);
      expect(() => YearMonth(2025, 13), throwsRangeError);
    });
  });

  group('FinancialYear', () {
    test('rejects unbounded start years at construction', () {
      for (var startMonth = 1; startMonth <= 12; startMonth++) {
        for (final startYear in [
          -9223372036854775808,
          -1,
          0,
          10000,
          9223372036854775807,
        ]) {
          expect(
            () => FinancialYear(startYear: startYear, startMonth: startMonth),
            throwsRangeError,
            reason: 'year $startYear, month $startMonth',
          );
        }
      }
    });

    test('validates startMonth before deriving the containing start year', () {
      final invalidMonth = throwsA(
        isA<RangeError>().having((error) => error.name, 'name', 'startMonth'),
      );
      for (final startMonth in [
        -9223372036854775808,
        -1,
        0,
        13,
        9223372036854775807,
      ]) {
        expect(
          () => FinancialYear(startYear: 0, startMonth: startMonth),
          invalidMonth,
        );
        for (final date in [LocalDate(1, 1, 1), LocalDate(9999, 12, 31)]) {
          expect(
            () => FinancialYear.containing(date, startMonth: startMonth),
            invalidMonth,
          );
        }
      }
    });

    test('non-January years require their full span to fit', () {
      for (var startMonth = 2; startMonth <= 12; startMonth++) {
        expect(
          () => FinancialYear(startYear: 9999, startMonth: startMonth),
          throwsRangeError,
        );
        final first = FinancialYear(startYear: 1, startMonth: startMonth);
        final last = FinancialYear(startYear: 9998, startMonth: startMonth);
        expect(first.firstDay, LocalDate(1, startMonth, 1));
        expect(first.lastDay, LocalDate(2, startMonth, 1).addDays(-1));
        expect(last.firstDay, LocalDate(9998, startMonth, 1));
        expect(last.lastDay, LocalDate(9999, startMonth, 1).addDays(-1));
        for (final fy in [first, last]) {
          expect(fy.months, hasLength(12));
          expect(fy.months.first, fy.firstMonth);
          expect(fy.months.last, fy.lastMonth);
          expect(fy.contains(fy.firstDay), isTrue);
          expect(fy.contains(fy.lastDay), isTrue);
        }
      }
    });

    test('containing rejects partial years at both supported limits', () {
      for (var startMonth = 2; startMonth <= 12; startMonth++) {
        final earliest = LocalDate(1, startMonth, 1);
        final tooLate = LocalDate(9999, startMonth, 1);
        for (final date in [
          LocalDate(1, 1, 1),
          earliest.addDays(-1),
          tooLate,
          LocalDate(9999, 12, 31),
        ]) {
          expect(
            () => FinancialYear.containing(date, startMonth: startMonth),
            throwsRangeError,
            reason: 'date $date, month $startMonth',
          );
        }
        final first = FinancialYear.containing(
          earliest,
          startMonth: startMonth,
        );
        final last = FinancialYear.containing(
          tooLate.addDays(-1),
          startMonth: startMonth,
        );
        expect(first.startYear, 1);
        expect(first.firstDay, earliest);
        expect(last.startYear, 9998);
        expect(last.lastDay, tooLate.addDays(-1));
      }
    });

    test('January containing accepts the earliest and latest dates', () {
      final first = FinancialYear.containing(LocalDate(1, 1, 1));
      final last = FinancialYear.containing(LocalDate(9999, 12, 31));
      expect(first.firstDay, LocalDate(1, 1, 1));
      expect(first.lastDay, LocalDate(1, 12, 31));
      expect(last.firstDay, LocalDate(9999, 1, 1));
      expect(last.lastDay, LocalDate(9999, 12, 31));
    });

    test('calendar year', () {
      final fy = FinancialYear.containing(LocalDate(2025, 6, 1));
      expect(fy.startYear, 2025);
      expect(fy.firstDay, LocalDate(2025, 1, 1));
      expect(fy.lastDay, LocalDate(2025, 12, 31));
      expect(fy.label, '2025');
      expect(fy.months.length, 12);
    });

    test('April–March year', () {
      final march = FinancialYear.containing(
        LocalDate(2026, 3, 31),
        startMonth: 4,
      );
      expect(march.startYear, 2025);
      expect(march.label, '2025-26');
      expect(march.firstDay, LocalDate(2025, 4, 1));
      expect(march.lastDay, LocalDate(2026, 3, 31));

      final april = FinancialYear.containing(
        LocalDate(2026, 4, 1),
        startMonth: 4,
      );
      expect(april.startYear, 2026);
      expect(april.label, '2026-27');
      expect(april.contains(LocalDate(2026, 4, 1)), isTrue);
      expect(april.contains(LocalDate(2026, 3, 31)), isFalse);
    });

    test('India FY (April start): boundaries, label and months', () {
      final march = FinancialYear.containing(
        LocalDate(2025, 3, 31),
        startMonth: 4,
      );
      expect(march.startYear, 2024);
      expect(march.label, '2024-25');
      final april = FinancialYear.containing(
        LocalDate(2025, 4, 1),
        startMonth: 4,
      );
      expect(april.startYear, 2025);
      expect(april.label, '2025-26');

      final fy = FinancialYear(startYear: 2023, startMonth: 4);
      expect(fy.firstDay, LocalDate(2023, 4, 1));
      expect(fy.lastDay, LocalDate(2024, 3, 31));
      expect(fy.contains(LocalDate(2024, 2, 29)), isTrue);
      expect(fy.months.first, YearMonth(2023, 4));
      expect(fy.months.last, YearMonth(2024, 3));

      expect(FinancialYear(startYear: 2099, startMonth: 4).label, '2099-00');
    });

    test('calendar-year helpers work at both persistence boundaries', () {
      for (final year in [1, 9999]) {
        final fy = FinancialYear.containing(LocalDate(year, 6, 15));
        expect(fy.firstDay, LocalDate(year, 1, 1));
        expect(fy.lastDay, LocalDate(year, 12, 31));
        expect(fy.months, hasLength(12));
      }
    });

    test('months list spans the year boundary', () {
      final fy = FinancialYear(startYear: 2025, startMonth: 4);
      expect(fy.months.first, YearMonth(2025, 4));
      expect(fy.months.last, YearMonth(2026, 3));
    });
  });
}
