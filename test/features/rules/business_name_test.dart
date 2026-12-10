import 'package:expense_manager/features/rules/domain/business_name.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:flutter_test/flutter_test.dart';

// All narrations below are synthetic.

const _rahulNarration =
    'UPI/DR/412345678901/RAHUL KUMAR/SBIN/rahulk@okaxis/Payment';
const _priyaNarration =
    'UPI-PRIYA SHARMA-priya.s@okhdfcbank-HDFC0001234-512345678901-UPI';
const _swiggyNarration =
    'UPI/DR/412345678901/SWIGGY FOODS/YESB/swiggy.foods@ybl/Payment';
const _medicalNarration =
    'UPI-SHREE GANESH MEDICAL-gpay-11223344@okbizaxis-UTIB0000123-'
    '612345678901-UPI';

String? _name(String key, {bool cardSpend = false}) =>
    businessNameFor(key, cardSpend: cardSpend)?.value;

void main() {
  group('businessMarkerWords', () {
    test('has exactly 156 lower-case ASCII words', () {
      expect(businessMarkerWords.length, 156);
      final word = RegExp(r'^[a-z]+$');
      for (final w in businessMarkerWords) {
        expect(word.hasMatch(w), isTrue, reason: w);
      }
    });
  });

  group('businessNameFor', () {
    test('person-to-person UPI payees are never sent', () {
      final rahul = normalizePayee(_rahulNarration);
      final priya = normalizePayee(_priyaNarration);
      expect(rahul, startsWith('rahul kumar/'));
      expect(priya, startsWith('priya sharma-'));
      expect(_name(rahul), isNull);
      expect(_name(priya), isNull);
    });

    test('UPI business payees send only the cleaned name field', () {
      expect(_name(normalizePayee(_swiggyNarration)), 'swiggy foods');
      expect(_name(normalizePayee(_medicalNarration)), 'shree ganesh medical');
    });

    test('card spend is evidence on its own; bank spend is not', () {
      expect(_name('swiggy bangalore', cardSpend: true), 'swiggy bangalore');
      expect(_name('swiggy bangalore'), isNull);
    });

    test('marker words count only as whole words', () {
      // "storehouse" and "clinical" are not marker words.
      expect(_name('rahul storehouse'), isNull);
      expect(_name('sharma clinical'), isNull);
      expect(_name('sharma clinic'), 'sharma clinic');
    });

    test('a title in a business name is never sent', () {
      expect(_name('dr sharma clinic', cardSpend: true), isNull);
    });

    test('digits: short runs masked to 9, long runs rejected', () {
      expect(_name('7 eleven store 1234'), '9 eleven store 9999');
      expect(_name('apollo pharmacy 123456'), isNull);
      expect(_name('store 9876543210'), isNull);
    });

    test('a rail word left in a non-UPI key is never sent', () {
      expect(_name('neft acme technologies pvt ltd'), isNull);
      expect(_name('neft 1234 rahul sharma general'), isNull);
      expect(_name('neft rahul & priya general'), isNull);
      expect(
        _name('neft rahul kumar sharma rent payment to auto general'),
        isNull,
      );
      expect(_name('imps 1234 rahul sharma', cardSpend: true), isNull);
    });

    test('keys a rule could not be learned for are never sent', () {
      expect(_name('payment transfer', cardSpend: true), isNull);
      expect(_name('ab', cardSpend: true), isNull);
      final tooLong = '${'a' * 75} store';
      expect(tooLong.length, 81);
      expect(_name(tooLong, cardSpend: true), isNull);
      expect(_name('', cardSpend: true), isNull);
    });

    test('a key that is not already normalised is never sent', () {
      // proposeRule would learn "swiggy foods", not this exact key.
      expect(_name('upi/swiggy foods', cardSpend: true), isNull);
      expect(_name('SWIGGY FOODS', cardSpend: true), isNull);
    });

    test('non-ASCII and punctuation follow the merchant gate', () {
      expect(_name('café coffee day', cardSpend: true), isNull);
      expect(_name('m&m store'), 'm&m store');
      expect(_name('coca-cola store'), 'coca-cola store');
    });

    test('non-UPI keys keep text before the first slash only', () {
      expect(_name('big bazaar/andheri', cardSpend: false), 'big bazaar');
    });
  });
}
