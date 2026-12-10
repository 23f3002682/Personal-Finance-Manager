import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:flutter_test/flutter_test.dart';

const _min = -9223372036854775808;
const _max = 9223372036854775807;

void main() {
  group('valueOf (units × price in paise, half away from zero)', () {
    test('zero units or zero price gives zero', () {
      expect(valueOf(Units.zero, const UnitPrice(48123400)), Money.zero);
      expect(valueOf(const Units(12345000), const UnitPrice(0)), Money.zero);
      expect(valueOf(const Units(-12345000), const UnitPrice(0)), Money.zero);
    });

    test('1 unit × ₹1 = 100 paise', () {
      expect(
        valueOf(const Units(1000000), const UnitPrice(1000000)).paise,
        100,
      );
    });

    test('12.345 units × ₹48.1234 = 59408 paise (594.08337 rounds down)', () {
      expect(
        valueOf(const Units(12345000), const UnitPrice(48123400)).paise,
        59408,
      );
    });

    test('exactly half a paisa rounds away from zero (positive)', () {
      expect(valueOf(const Units(500000), const UnitPrice(10000)).paise, 1);
    });

    test('exactly half a paisa rounds away from zero (negative)', () {
      expect(valueOf(const Units(-500000), const UnitPrice(10000)).paise, -1);
    });

    test('1.5 paise → 2 and 2.5 paise → 3 (never banker\'s rounding)', () {
      expect(valueOf(const Units(1500000), const UnitPrice(10000)).paise, 2);
      expect(valueOf(const Units(2500000), const UnitPrice(10000)).paise, 3);
      expect(valueOf(const Units(-2500000), const UnitPrice(10000)).paise, -3);
    });

    test('just under half a paisa rounds toward zero on both signs', () {
      expect(valueOf(const Units(499999), const UnitPrice(10000)).paise, 0);
      final negative = valueOf(const Units(-499999), const UnitPrice(10000));
      expect(negative.paise, 0);
      expect(negative.isZero, isTrue);
    });

    test('64-bit edge: max units × ₹1 needs a BigInt product', () {
      expect(
        valueOf(const Units(_max), const UnitPrice(1000000)).paise,
        922337203685478,
      );
      expect(
        valueOf(const Units(_min), const UnitPrice(1000000)).paise,
        -922337203685478,
      );
    });

    test('a result outside the 64-bit range throws RangeError', () {
      expect(
        () => valueOf(const Units(_max), const UnitPrice(_max)),
        throwsA(
          isA<RangeError>().having(
            (e) => e.message,
            'message',
            'Money exceeds the signed SQLite 64-bit range',
          ),
        ),
      );
    });

    test('a negative price throws ArgumentError', () {
      expect(
        () => valueOf(const Units(1000000), const UnitPrice(-1)),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Price must not be negative.',
          ),
        ),
      );
    });
  });

  group('Units.tryParse', () {
    final valid = <String, int>{
      '0': 0,
      '0.000000': 0,
      '12.345': 12345000,
      '  12.5  ': 12500000,
      '007.50': 7500000,
      '1.500000': 1500000,
      '1,234.567': 1234567000,
      '1,23,456.5': 123456500000,
      '123,456': 123456000000,
      '-5': -5000000,
      '-0': 0,
      '-0.000': 0,
      '0.000001': 1,
      '-0.000001': -1,
      '9223372036854.775807': _max,
      '-9223372036854.775808': _min,
    };
    for (final entry in valid.entries) {
      test('accepts "${entry.key}"', () {
        expect(Units.tryParse(entry.key), Units(entry.value));
      });
    }

    const invalid = [
      '1.0000000',
      '12.3456789',
      '12,34.5',
      ',123',
      '1,,234',
      '1234,',
      '1.',
      '.5',
      '.',
      '',
      '   ',
      '-',
      '--5',
      '+5',
      '(5)',
      '1 2',
      '1e3',
      '12.3.4',
      'N.A.',
      'NaN',
      '₹5',
      '١٢',
      '１２',
      '1.2a',
      '1.-2',
      '- 5',
      '9223372036854.775808',
      '-9223372036854.775809',
      '99999999999999999999999',
    ];
    for (final text in invalid) {
      test('rejects "$text"', () {
        expect(Units.tryParse(text), isNull);
      });
    }
  });

  group('UnitPrice.tryParse', () {
    test('accepts plain and grouped decimals', () {
      expect(UnitPrice.tryParse('48.1234'), const UnitPrice(48123400));
      expect(UnitPrice.tryParse('1,234.5'), const UnitPrice(1234500000));
      expect(UnitPrice.tryParse(' 1,23,456 '), const UnitPrice(123456000000));
    });

    test('accepts zero (positivity is the caller\'s rule)', () {
      expect(UnitPrice.tryParse('0'), const UnitPrice(0));
    });

    test('rejects a minus sign, even on zero', () {
      expect(UnitPrice.tryParse('-5'), isNull);
      expect(UnitPrice.tryParse('-0'), isNull);
    });

    test('rejects 7 or more fraction digits', () {
      expect(UnitPrice.tryParse('48.1234567'), isNull);
      expect(UnitPrice.tryParse('1.0000000'), isNull);
    });

    test('accepts the 64-bit maximum and rejects one micro more', () {
      expect(UnitPrice.tryParse('9223372036854.775807'), const UnitPrice(_max));
      expect(UnitPrice.tryParse('9223372036854.775808'), isNull);
    });
  });

  group('toDecimalString', () {
    test('drops trailing zeros and the point when nothing is left', () {
      expect(const Units(5000000).toDecimalString(), '5');
      expect(const Units(12345000).toDecimalString(), '12.345');
      expect(const Units(-500000).toDecimalString(), '-0.5');
      expect(const Units(0).toDecimalString(), '0');
      expect(const Units(1).toDecimalString(), '0.000001');
      expect(const Units(-1).toDecimalString(), '-0.000001');
      expect(const Units(1234567000000).toDecimalString(), '1234567');
    });

    test('keeps at least minFractionDigits', () {
      expect(
        const Units(5000000).toDecimalString(minFractionDigits: 3),
        '5.000',
      );
      expect(const Units(0).toDecimalString(minFractionDigits: 6), '0.000000');
      expect(
        const UnitPrice(48123400).toDecimalString(minFractionDigits: 4),
        '48.1234',
      );
      expect(
        const UnitPrice(48123400).toDecimalString(minFractionDigits: 2),
        '48.1234',
      );
    });

    test('rejects minFractionDigits outside 0..6', () {
      final matcher = throwsA(
        isA<ArgumentError>().having(
          (e) => e.message,
          'message',
          'minFractionDigits must be 0 to 6.',
        ),
      );
      expect(
        () => const Units(1).toDecimalString(minFractionDigits: -1),
        matcher,
      );
      expect(
        () => const Units(1).toDecimalString(minFractionDigits: 7),
        matcher,
      );
      expect(
        () => const UnitPrice(1).toDecimalString(minFractionDigits: -1),
        matcher,
      );
      expect(
        () => const UnitPrice(1).toDecimalString(minFractionDigits: 7),
        matcher,
      );
    });

    test('handles both 64-bit edges', () {
      expect(const Units(_min).toDecimalString(), '-9223372036854.775808');
      expect(const Units(_max).toDecimalString(), '9223372036854.775807');
      expect(const UnitPrice(_max).toDecimalString(), '9223372036854.775807');
    });

    test('round-trips with the parser', () {
      const values = [
        _min,
        _min + 1,
        _max,
        _max - 1,
        0,
        1,
        -1,
        500000,
        -500000,
        1000000,
        -1000000,
        12345000,
        -12345000,
        48123400,
        100,
        999999,
        -999999,
        1000001,
        123456789012345,
        -123456789012345,
        10000000000000,
        7500000,
      ];
      for (final v in values) {
        final units = Units(v);
        expect(Units.tryParse(units.toDecimalString()), units, reason: '$v');
        for (var min = 0; min <= 6; min++) {
          expect(
            Units.tryParse(units.toDecimalString(minFractionDigits: min)),
            units,
            reason: '$v min $min',
          );
        }
        if (v >= 0) {
          final price = UnitPrice(v);
          expect(
            UnitPrice.tryParse(price.toDecimalString()),
            price,
            reason: 'price $v',
          );
        }
      }
    });
  });

  group('Units arithmetic', () {
    final overflow = throwsA(
      isA<RangeError>().having(
        (e) => e.message,
        'message',
        'Units exceed the signed SQLite 64-bit range',
      ),
    );

    test('adds, subtracts, negates and takes abs', () {
      const a = Units(12345000);
      const b = Units(2345000);
      expect(a + b, const Units(14690000));
      expect(a - b, const Units(10000000));
      expect(b - a, const Units(-10000000));
      expect(-a, const Units(-12345000));
      expect(const Units(-5).abs(), const Units(5));
      expect(const Units(5).abs(), const Units(5));
      expect(const Units(_min + 1).abs(), const Units(_max));
      expect(const Units(_max - 1) + const Units(1), const Units(_max));
      expect(const Units(_min + 1) - const Units(1), const Units(_min));
    });

    test('max + 1 micro and min − 1 micro throw RangeError', () {
      expect(() => const Units(_max) + const Units(1), overflow);
      expect(() => const Units(_min) - const Units(1), overflow);
    });

    test('negating or abs of the minimum throws instead of wrapping', () {
      expect(() => -const Units(_min), overflow);
      expect(() => const Units(_min).abs(), overflow);
    });

    test('sign helpers', () {
      expect(Units.zero.isZero, isTrue);
      expect(Units.zero.isNegative, isFalse);
      expect(Units.zero.isPositive, isFalse);
      expect(const Units(1).isPositive, isTrue);
      expect(const Units(-1).isNegative, isTrue);
      expect(const Units(-1).isZero, isFalse);
    });

    test('total: only the final sum must fit in 64 bits', () {
      expect(const [Units(_max), Units(1), Units(-1)].total, const Units(_max));
      expect(const <Units>[].total, Units.zero);
      expect(const [Units(5), Units(7)].total, const Units(12));
      expect(() => const [Units(_max), Units(1)].total, overflow);
    });

    test('comparisons and compareTo', () {
      const small = Units(-1);
      const big = Units(2);
      expect(small < big, isTrue);
      expect(small <= big, isTrue);
      expect(small <= small, isTrue);
      expect(big > small, isTrue);
      expect(big >= small, isTrue);
      expect(big >= big, isTrue);
      expect(big < small, isFalse);
      expect(small > big, isFalse);
      expect(small.compareTo(big), lessThan(0));
      expect(big.compareTo(small), greaterThan(0));
      expect(big.compareTo(const Units(2)), 0);
    });
  });

  group('UnitPrice comparisons', () {
    test('compare and compareTo', () {
      const low = UnitPrice(100);
      const high = UnitPrice(200);
      expect(low < high, isTrue);
      expect(low <= high, isTrue);
      expect(low <= low, isTrue);
      expect(high > low, isTrue);
      expect(high >= low, isTrue);
      expect(high >= high, isTrue);
      expect(high < low, isFalse);
      expect(low.compareTo(high), lessThan(0));
      expect(high.compareTo(low), greaterThan(0));
      expect(low.compareTo(const UnitPrice(100)), 0);
    });
  });
}
