import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/money_format.dart';
import 'package:flutter_test/flutter_test.dart';

const _minPaise = -9223372036854775808;
const _maxPaise = 9223372036854775807;

void main() {
  group('Money arithmetic', () {
    test('stores integer paise and never uses doubles', () {
      expect(const Money(12345).paise, 12345);
      expect(Money.fromRupees(12, 34).paise, 1234);
      expect(Money.fromRupees(-12, 34).paise, -1234);
    });

    test('rejects invalid paise part', () {
      expect(() => Money.fromRupees(1, 100), throwsRangeError);
      expect(() => Money.fromRupees(1, -1), throwsRangeError);
    });

    test('adds, subtracts, negates and scales', () {
      const a = Money(1000);
      const b = Money(250);
      expect((a + b).paise, 1250);
      expect((a - b).paise, 750);
      expect((b - a).paise, -750);
      expect((-a).paise, -1000);
      expect((b * 3).paise, 750);
    });

    test('accepts exact signed SQLite 64-bit arithmetic boundaries', () {
      expect((const Money(_maxPaise - 1) + const Money(1)).paise, _maxPaise);
      expect((const Money(_minPaise + 1) - const Money(1)).paise, _minPaise);
      expect((const Money(_minPaise) + const Money(_maxPaise)).paise, -1);
      expect((const Money(_minPaise) - const Money(_minPaise)).paise, 0);
      expect((const Money(_maxPaise) * 1).paise, _maxPaise);
      expect((const Money(_minPaise) * 1).paise, _minPaise);
      expect((const Money(1) * _minPaise).paise, _minPaise);
      expect((const Money(_minPaise) * 0).paise, 0);
      expect((const Money(-4611686018427387904) * 2).paise, _minPaise);
      expect((-const Money(_maxPaise)).paise, -_maxPaise);
      expect(const Money(_maxPaise).abs().paise, _maxPaise);
    });

    test('throws instead of wrapping overflowing arithmetic', () {
      final overflowing = <Money Function()>[
        () => const Money(_maxPaise) + const Money(1),
        () => const Money(_minPaise) + const Money(-1),
        () => const Money(_minPaise) - const Money(1),
        () => const Money(_maxPaise) - const Money(-1),
        () => const Money(0) - const Money(_minPaise),
        () => -const Money(_minPaise),
        () => const Money(_minPaise).abs(),
        () => const Money(_maxPaise) * 2,
        () => const Money(_minPaise) * -1,
        () => const Money(_minPaise) * 2,
        () => const Money(-1) * _minPaise,
        () => const Money(_maxPaise) * _maxPaise,
      ];
      for (final operation in overflowing) {
        expect(operation, throwsRangeError);
      }
    });

    test('fromRupees checks both signed boundaries before int conversion', () {
      expect(Money.fromRupees(92233720368547758, 7).paise, _maxPaise);
      expect(Money.fromRupees(-92233720368547758, 8).paise, _minPaise);
      expect(Money.fromRupees(0, 99).paise, 99);
      for (final operation in <Money Function()>[
        () => Money.fromRupees(92233720368547758, 8),
        () => Money.fromRupees(-92233720368547758, 9),
        () => Money.fromRupees(92233720368547759),
        () => Money.fromRupees(-92233720368547759),
        () => Money.fromRupees(_maxPaise),
        () => Money.fromRupees(_minPaise),
      ]) {
        expect(operation, throwsRangeError);
      }
    });

    test('total validates the final sum, not intermediate cancellation', () {
      expect(
        const [Money(_maxPaise), Money(1), Money(-1)].total.paise,
        _maxPaise,
      );
      expect(
        const [Money(_minPaise), Money(-1), Money(1)].total.paise,
        _minPaise,
      );
      expect(
        const [
          Money(_maxPaise),
          Money(_maxPaise),
          Money(_minPaise),
        ].total.paise,
        _maxPaise - 1,
      );
      expect(() => const [Money(_maxPaise), Money(1)].total, throwsRangeError);
      expect(() => const [Money(_minPaise), Money(-1)].total, throwsRangeError);
    });

    test('0.1 + 0.2 style accumulation is exact', () {
      final values = List.generate(10, (_) => const Money(10)); // 10 x 0.10
      expect(values.total.paise, 100);
    });

    test('sums large values without loss', () {
      final values = List.generate(1000000, (_) => const Money(99999));
      expect(values.total.paise, 99999 * 1000000);
    });

    test('comparison, min/max, abs, sign helpers', () {
      expect(const Money(5) < const Money(6), isTrue);
      expect(const Money(6) >= const Money(6), isTrue);
      expect(Money.min(const Money(5), const Money(-1)).paise, -1);
      expect(Money.max(const Money(5), const Money(-1)).paise, 5);
      expect(const Money(-7).abs().paise, 7);
      expect(Money.zero.isZero, isTrue);
      expect(const Money(-1).isNegative, isTrue);
      expect(const Money(1).isPositive, isTrue);
    });

    test('empty total is zero', () {
      expect(const <Money>[].total, Money.zero);
    });
  });

  group('MoneyFormat.format', () {
    test('uses Indian grouping', () {
      expect(MoneyFormat.format(const Money(0)), '₹0.00');
      expect(MoneyFormat.format(const Money(99)), '₹0.99');
      expect(MoneyFormat.format(const Money(100000)), '₹1,000.00');
      expect(MoneyFormat.format(const Money(12345678)), '₹1,23,456.78');
      expect(MoneyFormat.format(const Money(12345678912)), '₹12,34,56,789.12');
      expect(
        MoneyFormat.format(const Money(123456789012)),
        '₹1,23,45,67,890.12',
      );
      expect(MoneyFormat.format(const Money(999)), '₹9.99');
    });

    test('formats both signed SQLite 64-bit limits without taking int abs', () {
      expect(
        MoneyFormat.format(const Money(_maxPaise)),
        '₹92,23,37,20,36,85,47,758.07',
      );
      expect(
        MoneyFormat.format(const Money(_minPaise)),
        '-₹92,23,37,20,36,85,47,758.08',
      );
      expect(
        MoneyFormat.format(const Money(_minPaise), symbol: false),
        '-92,23,37,20,36,85,47,758.08',
      );
    });

    test('handles negatives, sign display and options', () {
      expect(MoneyFormat.format(const Money(-5000)), '-₹50.00');
      expect(MoneyFormat.format(const Money(5000), showSign: true), '+₹50.00');
      expect(MoneyFormat.format(Money.zero, showSign: true), '₹0.00');
      expect(
        MoneyFormat.format(const Money(100000), symbol: false),
        '1,000.00',
      );
      expect(
        MoneyFormat.format(const Money(100000), hideZeroPaise: true),
        '₹1,000',
      );
      expect(
        MoneyFormat.format(const Money(100050), hideZeroPaise: true),
        '₹1,000.50',
      );
    });
  });

  group('MoneyFormat.tryParse', () {
    test('parses plain and grouped amounts', () {
      expect(MoneyFormat.tryParse('1234')?.paise, 123400);
      expect(MoneyFormat.tryParse('1,234.50')?.paise, 123450);
      expect(MoneyFormat.tryParse('1,23,456.7')?.paise, 12345670);
      expect(MoneyFormat.tryParse('123,456')?.paise, 12345600);
      expect(MoneyFormat.tryParse('0.05')?.paise, 5);
      expect(MoneyFormat.tryParse('.5')?.paise, 50);
    });

    test('accepts currency prefixes and signs', () {
      expect(MoneyFormat.tryParse('₹ 500')?.paise, 50000);
      expect(MoneyFormat.tryParse('Rs. 500')?.paise, 50000);
      expect(MoneyFormat.tryParse('rs 500')?.paise, 50000);
      expect(MoneyFormat.tryParse('INR 500.25')?.paise, 50025);
      expect(MoneyFormat.tryParse('-200')?.paise, -20000);
      expect(MoneyFormat.tryParse('+200')?.paise, 20000);
      expect(MoneyFormat.tryParse('(200.00)')?.paise, -20000);
    });

    test('parses signed 64-bit limits and rejects overflowing amounts', () {
      expect(MoneyFormat.tryParse('92233720368547758.07')?.paise, _maxPaise);
      expect(MoneyFormat.tryParse('-92233720368547758.08')?.paise, _minPaise);
      expect(MoneyFormat.tryParse('(92233720368547758.08)')?.paise, _minPaise);
      expect(
        MoneyFormat.tryParse('+₹92,23,37,20,36,85,47,758.07')?.paise,
        _maxPaise,
      );
      for (final input in [
        '92233720368547758.08',
        '+92233720368547758.08',
        '-92233720368547758.09',
        '(92233720368547758.09)',
        '92233720368547759',
        '-92233720368547759',
        '184467440737095516.16',
        '9223372036854775808',
        '999999999999999999999999999999999999999999999999.99',
      ]) {
        expect(MoneyFormat.tryParse(input), isNull, reason: input);
      }
    });

    test('rejects invalid input instead of guessing', () {
      for (final bad in [
        '',
        '   ',
        'abc',
        '12.345',
        '1.2.3',
        '1,2,3',
        '12,34',
        ',123',
        '12a',
        '--5',
        '(-5)',
        '(+5)',
        '1.',
        '₹-5',
        '1\n.20',
        '1,234\n.20',
        '1.2\n3',
        '1 234',
        '₹₹5',
        '0x10',
        '₹',
        '.',
        '1e5',
        'NaN',
      ]) {
        expect(MoneyFormat.tryParse(bad), isNull, reason: 'input "$bad"');
      }
    });

    test('format → parse round-trips', () {
      for (final paise in [
        0,
        1,
        99,
        100,
        123456,
        99999999,
        -4500,
        _minPaise,
        _minPaise + 1,
        _maxPaise - 1,
        _maxPaise,
      ]) {
        final text = MoneyFormat.format(Money(paise));
        expect(MoneyFormat.tryParse(text)?.paise, paise, reason: text);
      }
    });
  });
}
