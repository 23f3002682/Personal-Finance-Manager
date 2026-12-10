import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('dates', () {
    for (final entry in {
      '01/04/2025': '2025-04-01',
      '1-4-2025': '2025-04-01',
      '2024-02-29': '2024-02-29',
      '29 Feb 2024': '2024-02-29',
      '02-September-2025': '2025-09-02',
      'September 2, 2025': '2025-09-02',
      ' 2 Sept 2025 ': '2025-09-02',
      '1.4.2025': '2025-04-01',
    }.entries) {
      test(
        entry.key,
        () => expect(parseStatementDate(entry.key)?.toIso(), entry.value),
      );
    }
    for (final value in [
      '29/02/2025',
      '31/04/2025',
      '2025-13-01',
      '00/01/2025',
      '01/01/0000',
      '1/4-2025',
      '04/13/2025',
      '1 Smarch 2025',
      '01/04/25',
      '1 Apr 25',
      '2025-04-01T00:00:00',
      '1/2/025',
      '1/2/2025 trailing',
      '',
    ]) {
      test('reject $value', () => expect(parseStatementDate(value), isNull));
    }
    test('order is explicit, never inferred', () {
      expect(parseStatementDate('04/05/2025')?.toIso(), '2025-05-04');
      expect(
        parseStatementDate('04/05/2025', order: DateOrder.monthFirst)?.toIso(),
        '2025-04-05',
      );
      expect(
        parseStatementDate('13/04/2025', order: DateOrder.monthFirst),
        isNull,
      );
    });
    test('two digit century is explicit and stable', () {
      expect(
        parseStatementDate('31-12-99', twoDigitYearCentury: 1900)?.toIso(),
        '1999-12-31',
      );
      expect(
        parseStatementDate('1 Jan 00', twoDigitYearCentury: 2000)?.toIso(),
        '2000-01-01',
      );
      expect(parseStatementDate('1/1/25', twoDigitYearCentury: 20), isNull);
      expect(parseStatementDate('1/1/00', twoDigitYearCentury: 0), isNull);
    });
    test(
      '02/04/2025 14:35 parses with allowTrailingTime and fails without',
      () {
        expect(parseStatementDate('02/04/2025 14:35'), isNull);
        expect(
          parseStatementDate(
            '02/04/2025 14:35',
            allowTrailingTime: true,
          )?.toIso(),
          '2025-04-02',
        );
      },
    );
    test(
      '02/04/2025 14:35:09 parses with allowTrailingTime and fails without',
      () {
        expect(parseStatementDate('02/04/2025 14:35:09'), isNull);
        expect(
          parseStatementDate(
            '02/04/2025 14:35:09',
            allowTrailingTime: true,
          )?.toIso(),
          '2025-04-02',
        );
      },
    );
    test('boundary times and extra spaces parse with allowTrailingTime; ISO T fails', () {
      expect(
        parseStatementDate(
          '2025-04-02 00:00:00',
          allowTrailingTime: true,
        )?.toIso(),
        '2025-04-02',
      );
      expect(
        parseStatementDate(
          '2 Apr 2025   23:59:59',
          allowTrailingTime: true,
        )?.toIso(),
        '2025-04-02',
      );
      expect(
        parseStatementDate('2025-04-02T14:35:00', allowTrailingTime: true),
        isNull,
      );
      expect(
        parseStatementDate('02/04/202514:35', allowTrailingTime: true),
        isNull,
      );
    });
    test('out-of-range time fails with allowTrailingTime', () {
      for (final value in [
        '02/04/2025 25:00',
        '02/04/2025 24:00',
        '02/04/2025 14:60',
        '02/04/2025 14:35:60',
        '02/04/2025 9:35',
      ]) {
        expect(
          parseStatementDate(value, allowTrailingTime: true),
          isNull,
          reason: value,
        );
      }
    });
    test('trailing text after time fails with allowTrailingTime', () {
      for (final value in [
        '02/04/2025 14:35 IST',
        '02/04/2025 14:35 PM',
        '02/04/2025 14:35:09.123',
        '02/04/2025 14:35 14:35',
      ]) {
        expect(
          parseStatementDate(value, allowTrailingTime: true),
          isNull,
          reason: value,
        );
      }
    });
  });
  group('amounts', () {
    final cases = <String, (int, EntryDirection?)>{
      '1,23,456.78': (12345678, null),
      '123456.7': (12345670, null),
      '1,234,567.89': (123456789, null),
      '0': (0, null),
      '₹ 1,000.00': (100000, null),
      'INR 12.34': (1234, null),
      'Rs. 12.34': (1234, null),
      '12.34 INR': (1234, null),
      '-100.00': (-10000, EntryDirection.debit),
      '100.00-': (-10000, EntryDirection.debit),
      '(100.00)': (-10000, EntryDirection.debit),
      '100.00 DR': (-10000, EntryDirection.debit),
      'DR INR 100': (-10000, EntryDirection.debit),
      'INR (1,000.00) DR': (-100000, EntryDirection.debit),
      '-100 DR': (-10000, EntryDirection.debit),
      '100 CR': (10000, EntryDirection.credit),
      '+100': (10000, EntryDirection.credit),
      '100+': (10000, EntryDirection.credit),
      '+₹100 CR': (10000, EntryDirection.credit),
      '92233720368547758.07': (9223372036854775807, null),
      '-92233720368547758.08': (-9223372036854775808, EntryDirection.debit),
    };
    for (final entry in cases.entries) {
      test(entry.key, () {
        final parsed = parseStatementAmount(entry.key);
        expect(parsed, isNotNull);
        expect(parsed!.value.paise, entry.value.$1);
        expect(parsed.direction, entry.value.$2);
      });
    }
    for (final value in [
      '',
      '-',
      '1,23',
      '1,234,56.78',
      '123,45,678',
      '1.234',
      '1 000',
      '1e3',
      'NaN',
      'USD 100',
      r'$100',
      '€100',
      '-100 CR',
      '+100 DR',
      '(100) CR',
      '(100)+',
      '100 DR CR',
      '--100',
      '100+-',
      '100CRCR',
      'INR INR 100',
      '((100))',
      '92233720368547758.08',
      '-92233720368547758.09',
      '9999999999999999999999999999999999999999999999999999999999',
    ]) {
      test('reject $value', () => expect(parseStatementAmount(value), isNull));
    }
  });
  group('credit-card row amounts (D-056f)', _creditCardRowAmounts);
}

void _creditCardRowAmounts() {
  // D-056f (B-3): on credit-card rows a minus sign or parentheses means credit.
  // Each input lists its (bank, card) results; null means rejected.
  final table = <String, ((int, EntryDirection?)?, (int, EntryDirection?)?)>{
    '-5,000.00': (
      (-500000, EntryDirection.debit),
      (500000, EntryDirection.credit),
    ),
    '5,000.00-': (
      (-500000, EntryDirection.debit),
      (500000, EntryDirection.credit),
    ),
    '(5,000.00)': (
      (-500000, EntryDirection.debit),
      (500000, EntryDirection.credit),
    ),
    '-5,000.00 Cr': (null, (500000, EntryDirection.credit)),
    '(500.00) CR': (null, (50000, EntryDirection.credit)),
    'Rs. -5,000.00': (
      (-500000, EntryDirection.debit),
      (500000, EntryDirection.credit),
    ),
    '+500.00': ((50000, EntryDirection.credit), (50000, EntryDirection.credit)),
    '-5,000.00 Dr': ((-500000, EntryDirection.debit), null),
    '(500.00) Dr': ((-50000, EntryDirection.debit), null),
    '-(500.00)': (
      (-50000, EntryDirection.debit),
      (50000, EntryDirection.credit),
    ),
    '5,000.00': ((500000, null), (500000, null)),
    '5,000.00 Dr': (
      (-500000, EntryDirection.debit),
      (-500000, EntryDirection.debit),
    ),
    '₹1,234.50 Cr': (
      (123450, EntryDirection.credit),
      (123450, EntryDirection.credit),
    ),
    '0.00': ((0, null), (0, null)),
    '-0.00': ((0, EntryDirection.debit), (0, EntryDirection.credit)),
  };
  for (final entry in table.entries) {
    for (final card in [false, true]) {
      final expected = card ? entry.value.$2 : entry.value.$1;
      test('${card ? 'card' : 'bank'} row: ${entry.key}', () {
        final parsed = parseStatementAmount(entry.key, creditCardRow: card);
        if (expected == null) {
          expect(parsed, isNull);
          return;
        }
        expect(parsed, isNotNull);
        expect(parsed!.value.paise, expected.$1);
        expect(parsed.direction, expected.$2);
      });
    }
  }
  test('default is the bank behaviour', () {
    final parsed = parseStatementAmount('-5,000.00');
    expect(parsed!.direction, EntryDirection.debit);
    expect(parsed.value.paise, -500000);
  });
  for (final value in ['--100', '((100))', '-100+', '100 DR CR', '-100 Dr']) {
    test('card row still rejects $value', () {
      expect(parseStatementAmount(value, creditCardRow: true), isNull);
    });
  }
}
