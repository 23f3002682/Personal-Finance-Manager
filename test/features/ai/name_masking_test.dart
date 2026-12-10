import 'dart:math';

import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:flutter_test/flutter_test.dart';

// All values below are synthetic.

String? _merchant(String text) => MaskingService.merchantName(text)?.value;

String? _category(String text) => MaskingService.categoryName(text)?.value;

void main() {
  group('MaskingService.merchantName', () {
    test('folds case and whitespace runs (tab, newline) to one space', () {
      expect(_merchant('  SWIGGY   FOODS '), 'swiggy foods');
      expect(_merchant('Sharda\tGeneral\n\nStore'), 'sharda general store');
      expect(MaskingService.merchantName('swiggy foods')!.level, isNull);
    });

    test('length bounds: 3 and 60 pass, 2 and 61 fail', () {
      expect(_merchant('kfc'), 'kfc');
      expect(_merchant('ab'), isNull);
      final sixty = '${'a' * 54} store';
      expect(sixty.length, 60);
      expect(_merchant(sixty), sixty);
      final sixtyOne = '${'a' * 55} store';
      expect(sixtyOne.length, 61);
      expect(_merchant(sixtyOne), isNull);
    });

    test('length bounds apply after folding', () {
      // 65 raw characters, 60 after the spaces are folded.
      final padded = '   ${'a' * 54}   store  ';
      expect(_merchant(padded), '${'a' * 54} store');
    });

    test('input over 200 characters is rejected without throwing', () {
      expect(_merchant('a' * 201), isNull);
      expect(_merchant('${'a' * 194} store'), isNull);
    });

    test('fewer than 3 ASCII letters is rejected', () {
      expect(_merchant('a1 2'), isNull);
      expect(_merchant('7 e 1'), isNull);
      expect(_merchant('abc'), 'abc');
    });

    test('characters outside the ASCII name set are rejected', () {
      expect(_merchant('[name] store'), isNull);
      expect(_merchant('swiggy@ybl'), isNull);
      expect(_merchant('swiggy/foods'), isNull);
      expect(_merchant('swiggy|foods'), isNull);
      expect(_merchant('swiggy: foods'), isNull);
      expect(_merchant('store #12'), isNull);
      expect(_merchant('xx**1234 store'), isNull);
      expect(_merchant('café coffee day'), isNull);
      expect(_merchant('कॉफी store'), isNull);
    });

    test('keeps & . \' - in business names', () {
      expect(_merchant('m&m store'), 'm&m store');
      expect(_merchant('coca-cola store'), 'coca-cola store');
      expect(_merchant("domino's pizza"), "domino's pizza");
      expect(_merchant('st. johns pharmacy'), 'st. johns pharmacy');
    });

    test('digits are masked to 9; 5+ digit runs are rejected', () {
      expect(_merchant('7 eleven store 1234'), '9 eleven store 9999');
      expect(_merchant('apollo pharmacy 123456'), isNull);
      expect(_merchant('store 9876543210'), isNull);
      expect(_merchant('store 98765'), isNull);
    });

    test('personal-data patterns found by semantic masking reject', () {
      expect(_merchant('dr sharma clinic'), isNull);
      expect(_merchant('mr gupta store'), isNull);
      expect(_merchant('neft acme technologies pvt ltd'), isNull);
      expect(_merchant('upi rahul kumar'), isNull);
      expect(_merchant('abcde1234f traders'), isNull); // PAN shape
      // NA-6 regression: payment-rail words with short digits, '&', or >40 tail.
      expect(_merchant('neft 1234 rahul sharma general'), isNull);
      expect(_merchant('neft rahul & priya general'), isNull);
      expect(
        _merchant('neft rahul kumar sharma rent payment to auto general'),
        isNull,
      );
    });
  });

  group('MaskingService.categoryName', () {
    test('keeps case, accents and allowed punctuation', () {
      expect(_category('Restaurants & cafés'), 'Restaurants & cafés');
      expect(_category('Kids (school, books)'), 'Kids (school, books)');
      expect(_category('Phone/Internet'), 'Phone/Internet');
      expect(_category('Health + fitness'), 'Health + fitness');
      expect(_category('Rent 2'), 'Rent 2');
      expect(MaskingService.categoryName('Food')!.level, isNull);
    });

    test('folds whitespace runs and trims', () {
      expect(_category('  Fuel   costs '), 'Fuel costs');
    });

    test('rejects personal data and unsafe characters', () {
      expect(_category('Rent to Mr Sharma'), isNull);
      expect(_category('Food|Drinks'), isNull);
      expect(_category('a@b'), isNull);
      expect(_category('Food: misc'), isNull);
      expect(_category('Food\u0007'), isNull);
      expect(_category('Loan 1234567890'), isNull);
      // NA-6 regression: payment-rail words in category names.
      expect(_category('IMPS 2026 Rahul Sharma'), isNull);
      expect(_category('NEFT (Rahul Sharma)'), isNull);
    });

    test('empty, whitespace-only and length bounds', () {
      expect(_category(''), isNull);
      expect(_category('   '), isNull);
      expect(_category('F'), 'F');
      final sixty = 'G' * 60;
      expect(_category(sixty), sixty);
      expect(_category('G' * 61), isNull);
      expect(_category('G' * 201), isNull);
    });
  });

  group('merchantName property', () {
    test('every accepted name is lower-case ASCII with only 9 as a digit', () {
      const alphabet =
          'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'
          'abcdefghijklmnopqrstuvwxyz0123456789     @./-|&\'éñü';
      final allowed = RegExp(r"^[a-z9 &.'\-]{3,60}$");
      final rng = Random(64);
      var accepted = 0;
      for (var i = 0; i < 2000; i++) {
        final length = 1 + rng.nextInt(40);
        final buffer = StringBuffer();
        for (var j = 0; j < length; j++) {
          buffer.write(alphabet[rng.nextInt(alphabet.length)]);
        }
        final input = buffer.toString();
        final out = _merchant(input);
        if (out == null) continue;
        accepted++;
        expect(allowed.hasMatch(out), isTrue, reason: out);
        expect(out.contains('@'), isFalse);
        expect(out.contains('['), isFalse);
        expect(RegExp('[0-8]').hasMatch(out), isFalse);
      }
      // The generator must exercise the accepting path, not only rejections.
      expect(accepted, greaterThan(100));
    });
  });
}
