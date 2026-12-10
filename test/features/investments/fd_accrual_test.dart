import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/fd_accrual.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:flutter_test/flutter_test.dart';

// ₹1,00,000 in paise.
const Money _p = Money(10000000);

Money _accrue(
  LocalDate start,
  LocalDate end, {
  Money principal = _p,
  int rateBp = 725,
  Compounding compounding = Compounding.quarterly,
}) => accrueCumulative(
  principal: principal,
  rateBp: rateBp,
  compounding: compounding,
  start: start,
  end: end,
);

Matcher _argumentError(String message) =>
    throwsA(isA<ArgumentError>().having((e) => e.message, 'message', message));

void main() {
  group('accrueCumulative quarterly', () {
    test('one full quarter', () {
      expect(
        _accrue(LocalDate(2024, 1, 1), LocalDate(2024, 4, 1)).paise,
        10181250,
      );
    });

    test('one quarter plus 10 days of simple interest on the balance', () {
      expect(
        _accrue(LocalDate(2024, 1, 1), LocalDate(2024, 4, 11)).paise,
        10201473,
      );
    });

    test('two quarters compound', () {
      expect(
        _accrue(LocalDate(2024, 1, 1), LocalDate(2024, 7, 1)).paise,
        10365785,
      );
    });

    test('60 days across a leap February, no full quarter', () {
      expect(
        _accrue(LocalDate(2024, 1, 1), LocalDate(2024, 3, 1)).paise,
        10119178,
      );
    });

    test('59 days across a non-leap February', () {
      expect(
        _accrue(LocalDate(2023, 1, 1), LocalDate(2023, 3, 1)).paise,
        10117192,
      );
    });

    test('31 Jan start: the first boundary clamps to 30 Apr', () {
      expect(
        _accrue(LocalDate(2024, 1, 31), LocalDate(2024, 4, 30)).paise,
        10181250,
      );
    });

    test('31 Jan start: the second boundary is 31 Jul (from the start, '
        'not chained from 30 Apr)', () {
      expect(
        _accrue(LocalDate(2024, 1, 31), LocalDate(2024, 7, 31)).paise,
        10365785,
      );
      // Chaining would have made 30 Jul a boundary and added a day after it.
      expect(
        _accrue(LocalDate(2024, 1, 31), LocalDate(2024, 7, 30)).paise,
        lessThan(10365785),
      );
    });

    test('rounds half away from zero: 200 paise at 1% for a quarter', () {
      expect(
        _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2024, 4, 1),
          principal: const Money(200),
          rateBp: 100,
        ).paise,
        201,
      );
    });

    test('end == start returns the principal', () {
      expect(_accrue(LocalDate(2024, 1, 1), LocalDate(2024, 1, 1)), _p);
    });

    test('zero principal stays zero', () {
      expect(
        _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2025, 1, 1),
          principal: Money.zero,
        ),
        Money.zero,
      );
    });

    test('a result past the 64-bit range is a RangeError', () {
      expect(
        () => _accrue(
          LocalDate(2000, 1, 1),
          LocalDate(2200, 1, 1),
          principal: const Money(9000000000000000000),
          rateBp: 10000,
        ),
        throwsRangeError,
      );
    });
  });

  group('accrueCumulative simple (compounding none)', () {
    test('366 days of a leap year', () {
      expect(
        _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2025, 1, 1),
          compounding: Compounding.none,
        ).paise,
        10726986,
      );
    });

    test('end == start returns the principal', () {
      expect(
        _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2024, 1, 1),
          compounding: Compounding.none,
        ),
        _p,
      );
    });
  });

  group('accrueCumulative argument checks', () {
    test('end before start', () {
      expect(
        () => _accrue(LocalDate(2024, 1, 2), LocalDate(2024, 1, 1)),
        _argumentError('End is before start.'),
      );
    });

    test('negative principal', () {
      expect(
        () => _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2024, 4, 1),
          principal: const Money(-1),
        ),
        _argumentError('Principal must not be negative.'),
      );
    });

    test('rate outside 1..10000', () {
      for (final rate in [0, -5, 10001]) {
        expect(
          () => _accrue(
            LocalDate(2024, 1, 1),
            LocalDate(2024, 4, 1),
            rateBp: rate,
          ),
          _argumentError('Rate out of range.'),
        );
      }
      expect(
        _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2024, 4, 1),
          principal: const Money(40000),
          rateBp: 10000,
        ).paise,
        50000,
      );
      expect(
        _accrue(
          LocalDate(2024, 1, 1),
          LocalDate(2024, 4, 1),
          principal: const Money(40000),
          rateBp: 1,
        ).paise,
        40001,
      );
    });
  });
}
