import 'dart:math';

import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:flutter_test/flutter_test.dart';

// All values below are synthetic.

final _digitSeparators = RegExp(r'[\s\-./]');
final _nineDigits = RegExp(r'\d{9,}');

/// Fails when [out], with digit separators removed, still holds 9+ digits in
/// a row or the digits of [number].
void _expectNumberGone(String out, String number) {
  final stripped = out.replaceAll(_digitSeparators, '');
  expect(_nineDigits.hasMatch(stripped), isFalse, reason: '9+ digit run');
  expect(stripped.contains(number), isFalse, reason: 'number survived');
}

void main() {
  group('MaskingService.semantic', () {
    test('handles empty, whitespace, plain narration, and amounts', () {
      final empty = MaskingService.semantic('');
      expect(empty.value, '');
      expect(empty.level, isNull);

      expect(MaskingService.semantic('   \t\n ').value, '   \t\n ');
      expect(
        MaskingService.semantic('ATM CASH WITHDRAWAL').value,
        'ATM CASH WITHDRAWAL',
      );
      expect(
        MaskingService.semantic('GROCERY STORE 1,250.00').value,
        'GROCERY STORE 1,250.00',
      );
    });

    test('rule 1: masks email addresses (positive and negative)', () {
      expect(
        MaskingService.semantic('Sent to rahul.s+bill@ok-bank.co.in today')
            .value,
        'Sent to [email] today',
      );
      // Missing TLD dot -> not email; handled by rule 2 as UPI instead.
      expect(MaskingService.semantic('rahul@okhdfc').value, '[upi]');
    });

    test('rule 2: masks UPI IDs and any remaining @-tokens (pos & neg)', () {
      expect(
        MaskingService.semantic('Paid rahul_12@okhdfc for order').value,
        'Paid [upi] for order',
      );
      // Remaining token containing @ that does not fit email or UPI grammar.
      expect(
        MaskingService.semantic('Ref foo@1234 done').value,
        'Ref [id] done',
      );
      expect(MaskingService.semantic('UPI/x@y/pay').value, '[id]');
      // No '@' present.
      expect(MaskingService.semantic('AT HOME').value, 'AT HOME');
    });

    test('rule 3: masks PAN (positive and negative)', () {
      expect(
        MaskingService.semantic('PAN ABCDE1234F verified').value,
        'PAN [pan] verified',
      );
      // Too many letters before digits -> not a whole-word PAN.
      expect(
        MaskingService.semantic('Code XABCDE1234F').value,
        'Code XABCDE1234F',
      );
    });

    test('rule 4: masks masked numbers (positive and negative)', () {
      expect(
        MaskingService.semantic('Card XXXXXXXX1234 and **-5678 and xx 90')
            .value,
        'Card [number] and [number] and [number]',
      );
      // Single X or double space does not match [Xx*]{2,}[ -]?\d{2,}.
      expect(
        MaskingService.semantic('Ref X1234 and XX  12').value,
        'Ref X1234 and XX  12',
      );
    });

    test('rule 5: masks 9+ spaced/hyphenated digits, 5+ digit runs, and optional +', () {
      expect(
        MaskingService.semantic(
          'Call +91 98765 43210 card 4321-5678-9012-3456 ref 12345 +98765',
        ).value,
        'Call [number] card [number] ref [number]',
      );
      // Negative: 8 digits with hyphen, 4 digits with +, and grouped amount.
      expect(
        MaskingService.semantic('Code 1234-5678 +1234 amt 1,250.00').value,
        'Code 1234-5678 +1234 amt 1,250.00',
      );
    });

    test('rule 6: masks ownNames (3+ letters whole-word, case-insensitive)', () {
      final masked = MaskingService.semantic(
        'SAHDEV paid mehta and Mehta, for sahdevment and sahdev123',
        ownNames: const ['Sahdev Mehta', 'Al'],
      );
      expect(
        masked.value,
        '[name] paid [name] and [name], for sahdevment and sahdev123',
      );

      // Punctuated own-name part (e.g. apostrophe) works case-insensitively and
      // never corrupts existing placeholders like [pan].
      expect(
        MaskingService.semantic(
          "Code ABCDE1234F for O'Brien and Pan",
          ownNames: const ["O'Brien", 'Pan'],
        ).value,
        'Code [pan] for [name] and [name]',
      );
    });

    test('rule 7: masks titles + 1..3 letter-starting words (pos & neg)', () {
      expect(
        MaskingService.semantic(
          'Paid Mr. Rahul Sharma; dr. a. k. nair; smt sita; Mr. A B C D',
        ).value,
        'Paid [name]; [name]; [name]; [name] D',
      );
      // Negative: DR followed by '/' or digits is not a title + name.
      expect(
        MaskingService.semantic('HDFC DR 500.00 and Dr. 1234').value,
        'HDFC DR 500.00 and Dr. 1234',
      );
    });

    test(
      'rule 8: masks payment-rail name segments while keeping rail keywords',
      () {
        expect(
          MaskingService.semantic(
            'UPI/DR/412345678901/RAHUL SHARMA/HDFC/rahul@okhdfc/Payment',
          ).value,
          'UPI/DR/[number]/[name]/[name]/[upi]/Payment',
        );
        expect(
          MaskingService.semantic('  imps-1234567890-priya verma-ref-pay')
              .value,
          '  imps-[number]-[name]-ref-pay',
        );
        // Negative: does not start with rail+separator, or segment too short/long.
        // TASK-058: a rail keyword after a space now fires too; the text
        // before it is kept, the name after it is masked.
        expect(
          MaskingService.semantic('PAID VIA UPI/RAHUL SHARMA').value,
          'PAID VIA UPI/[name]',
        );
        expect(
          MaskingService.semantic('UPI/A/${'X' * 41}/Payment').value,
          'UPI/A/${'X' * 41}/Payment',
        );
      },
    );

    test(
      'collapses adjacent identical placeholders separated only by spaces',
      () {
        expect(
          MaskingService.semantic(
            'Sahdev   Mehta 12345 67890',
            ownNames: const ['Sahdev Mehta'],
          ).value,
          '[name] [number]',
        );
        // Different separators (slash, newline) must not collapse.
        expect(
          MaskingService.semantic(
            'UPI/SAHDEV/MEHTA\nSAHDEV',
            ownNames: const ['Sahdev Mehta'],
          ).value,
          'UPI/[name]/[name]\n[name]',
        );
      },
    );

    test(
      'handles 200,000-rune hostile patterns quickly and rejects 200,001',
      () {
        final sw = Stopwatch()..start();
        expect(MaskingService.semantic('a' * 200000).value.length, 200000);
        expect(MaskingService.semantic('1' * 200000).value, '[number]');
        expect(MaskingService.semantic('${'a' * 199990}@').value, '[id]');
        expect(
          MaskingService.semantic('${'X' * 199999}1').value.length,
          200000,
        );
        expect(
          MaskingService.semantic('${'a' * 100000} ${'b' * 99998}@').value,
          '${'a' * 100000} [id]',
        );
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(2000));

        expect(
          () => MaskingService.semantic('a' * 200001),
          throwsArgumentError,
        );
      },
    );
  });

  group('MaskingService.semantic gaps (TASK-058)', () {
    test('digit groups split by dots, double spaces, NBSP or tabs', () {
      final cases = {
        'Card 4321.5678.9012.3456': 'Card [number]',
        'A/c 5010  0123  4567  89': 'A/c [number]',
        'A/c 5010\u00A00123\u00A04567\u00A089': 'A/c [number]',
        'A/c 5010\t0123\t4567\t89': 'A/c [number]',
        'A/c 5010 \u00A0-0123/\t4567. 89 paid': 'A/c [number] paid',
      };
      for (final entry in cases.entries) {
        final out = MaskingService.semantic(entry.key).value;
        expect(out, entry.value);
        _expectNumberGone(out, '50100123456789');
      }
      _expectNumberGone(
        MaskingService.semantic('Card 4321.5678.9012.3456').value,
        '4321567890123456',
      );
    });

    test('fewer than 9 digits and line breaks leave digits unchanged', () {
      expect(
        MaskingService.semantic('Paid on 31.05.2025').value,
        'Paid on 31.05.2025',
      );
      expect(
        MaskingService.semantic('Ref 1234 5678\n1234 5678').value,
        'Ref 1234 5678\n1234 5678',
      );
    });

    test('payment-rail names after start, slash, space or hyphen', () {
      for (final input in [
        'NEFT CR-HDFC0000123-RAHUL SHARMA-NETBANK',
        'MMT/IMPS/412345678901/RAHUL SHARMA/HDFC',
        "UPI/DR/412345678901/D'SOUZA JOHN/YESB",
        'PAID VIA IMPS RAHUL SHARMA',
        'UPI/412345678901/RAHUL SHARMA\nGROCERY',
        'POS PURCHASE\nUPI/412345678901/RAHUL SHARMA',
        'IMPS 412345678901 RAHUL SHARMA',
        'NEFT (Rahul Sharma)',
        'neft rahul kumar sharma rent payment to auto general',
      ]) {
        final out = MaskingService.semantic(input).value;
        for (final name in [
          'RAHUL',
          'SHARMA',
          'Rahul',
          'Sharma',
          'rahul',
          'sharma',
          'SOUZA',
          'JOHN',
        ]) {
          expect(out, isNot(contains(name)));
        }
        _expectNumberGone(out, '412345678901');
      }
    });

    test('property: random separators never let a 9-18 digit number '
        'survive', () {
      final rng = Random(2026111858);
      const separators = [' ', '  ', '\u00A0', '\t', '-', '.', '/'];
      const prefixes = ['', 'Ref ', 'Card ', 'A/c ', 'PAID TO '];
      const suffixes = ['', ' paid', ' DR', '.', ' ON ACCOUNT'];
      for (var i = 0; i < 2000; i++) {
        final length = 9 + rng.nextInt(10);
        final number = [for (var d = 0; d < length; d++) rng.nextInt(10)]
            .join();
        final grouped = StringBuffer();
        var at = 0;
        while (at < number.length) {
          final size = 1 + rng.nextInt(5);
          final end = min(at + size, number.length);
          if (at > 0) {
            grouped.write(separators[rng.nextInt(separators.length)]);
          }
          grouped.write(number.substring(at, end));
          at = end;
        }
        final input =
            '${prefixes[rng.nextInt(prefixes.length)]}$grouped'
            '${suffixes[rng.nextInt(suffixes.length)]}';
        _expectNumberGone(MaskingService.semantic(input).value, number);
      }
    });
  });
}
