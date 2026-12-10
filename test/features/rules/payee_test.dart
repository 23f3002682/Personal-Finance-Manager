import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('conservative payee normalization', () {
    final examples = <String, String>{
      '  UPI/DR/123456789012/Swiggy  ': 'swiggy',
      'UPI/123456789012/7 Eleven': '7 eleven',
      'REF: ABC123 / Cafe 24': 'cafe 24',
      'UPI / DR / REF: ABC123 / Shop 42': 'shop 42',
      'RRN:123456789012 / Merchant': 'merchant',
      'UTR:ABC123 / Merchant': 'merchant',
      '  CORNER   SHOP\n42  ': 'corner shop 42',
      '7 ELEVEN': '7 eleven',
      '123456 Shop': '123456 shop',
      '123456@upi': '123456@upi',
      'UPI/DR/merchant123@okbank': 'merchant123@okbank',
      'UPI/DR/123456@upi': '123456@upi',
      'SHOP/123456789012': 'shop/123456789012',
      'Cafe ref: ABC123': 'cafe ref: abc123',
      'Reference books 24': 'reference books 24',
      'DRAGON 99': 'dragon 99',
      'foo.bar+42@okbank': 'foo.bar+42@okbank',
      '': '',
      ' \n ': '',
    };
    for (final example in examples.entries) {
      test('normalizes "${example.key}" without losing merchant identity', () {
        expect(normalizePayee(example.key), example.value);
        expect(normalizePayee(normalizePayee(example.key)), example.value);
      });
    }
  });
}
