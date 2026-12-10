import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IncomeSourceType', () {
    test('names equal the SQL CHECK values', () {
      expect(IncomeSourceType.values.map((t) => t.name).toList(), [
        'salary',
        'bonus',
        'interest',
        'dividend',
        'rent',
        'freelance',
        'business',
        'other',
      ]);
    });
  });

  group('IncomeSource', () {
    test('keeps fields and defaults archived to false', () {
      final s = IncomeSource(
        id: 'i1',
        name: 'Acme',
        type: IncomeSourceType.salary,
      );
      expect(s.id, 'i1');
      expect(s.name, 'Acme');
      expect(s.type, IncomeSourceType.salary);
      expect(s.archived, isFalse);
    });

    test('trims the name', () {
      final s = IncomeSource(
        id: 'i1',
        name: '  Acme Ltd  ',
        type: IncomeSourceType.bonus,
        archived: true,
      );
      expect(s.name, 'Acme Ltd');
      expect(s.archived, isTrue);
    });

    test('refuses a blank id', () {
      expect(
        () =>
            IncomeSource(id: '  ', name: 'Acme', type: IncomeSourceType.other),
        throwsArgumentError,
      );
    });

    test('refuses a blank name', () {
      expect(
        () => IncomeSource(id: 'i1', name: '   ', type: IncomeSourceType.other),
        throwsArgumentError,
      );
    });

    test('accepts 80 characters and refuses 81', () {
      expect(
        IncomeSource(
          id: 'i1',
          name: 'a' * 80,
          type: IncomeSourceType.other,
        ).name.length,
        80,
      );
      expect(
        () => IncomeSource(
          id: 'i1',
          name: 'a' * 81,
          type: IncomeSourceType.other,
        ),
        throwsArgumentError,
      );
    });

    test('error messages never contain the name', () {
      try {
        IncomeSource(
          id: 'i1',
          name: 'SecretPayer${'x' * 80}',
          type: IncomeSourceType.other,
        );
        fail('should throw');
      } on ArgumentError catch (e) {
        expect(e.toString(), isNot(contains('SecretPayer')));
      }
    });
  });
}
