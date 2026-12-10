import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MaskingService.structure (Level 1)', () {
    test('handles empty, whitespace-only, and single-rune inputs', () {
      final empty = MaskingService.structure('');
      expect(empty.value, '');
      expect(empty.level, MaskLevel.structure);

      expect(MaskingService.structure('   \t\n\r ').value, '   \t\n\r ');
      expect(MaskingService.structure('a').value, 'x');
      expect(MaskingService.structure('Z').value, 'X');
      expect(MaskingService.structure('5').value, '9');
      expect(MaskingService.structure('₹').value, '₹');
      expect(MaskingService.structure('अ').value, 'x');
      expect(MaskingService.structure('/').value, '/');
    });

    test('preserves tabs, multiple spaces, and rune count exactly', () {
      const input = 'Date\t\t  01-Apr-2025   ₹1,250.00\nCafé  😀';
      final masked = MaskingService.structure(input);
      expect(masked.value, 'Date\t\t  99-Apr-9999   ₹9,999.99\nXxxx  x');
      expect(masked.value.runes.length, input.runes.length);
    });

    test('matches all card Level 1 examples', () {
      expect(
        MaskingService.structure(
          'Date Narration Chq./Ref.No. Withdrawal Amt. Balance',
        ).value,
        'Date Narration Chq./Ref.No. Withdrawal Amt. Balance',
      );
      expect(MaskingService.structure('HDFC0001234').value, 'XXXX9999999');

      final upi = MaskingService.structure('UPI/RAHUL SHARMA/rahul@okhdfc')
          .value;
      expect(upi, 'XXX/XXXXX XXXXXX/xxxxx@xxxxxx');
      expect(upi.contains('rahul'), isFalse);
      expect(upi.contains('RAHUL'), isFalse);
      expect(upi.contains('SHARMA'), isFalse);
      expect(upi.contains('okhdfc'), isFalse);

      expect(MaskingService.structure('12-Jan-2025').value, '99-Jan-9999');
      expect(MaskingService.structure('12Jan25').value, '99Jan99');
      expect(MaskingService.structure('JUNE DSOUZA').value, 'XXXX XXXXXX');
      expect(MaskingService.structure('01 Apr 2025').value, '99 Apr 9999');
      expect(MaskingService.structure('₹1,250.00Cr').value, '₹9,999.99Cr');
    });

    test('masks Devanagari, accented letters, and non-ASCII digits', () {
      expect(MaskingService.structure('नमस्ते १२३').value, 'xxxxxx xxx');
      expect(MaskingService.structure('José Álvaro').value, 'Xxxx xxxxxx');
      expect(MaskingService.structure('foo\u00A0bar').value, 'xxxxxxx');
    });

    test('keeps month names only in date context', () {
      expect(MaskingService.structure('Jan-2025').value, 'Jan-9999');
      expect(MaskingService.structure('Jan,25').value, 'Jan,99');
      expect(MaskingService.structure('01-Apr,2025').value, '99-Apr,9999');
      expect(
        MaskingService.structure('01, Apr, 2025.').value,
        '99, Apr, 9999.',
      );
      expect(MaskingService.structure('Apr 2025').value, 'Apr 9999');
      expect(MaskingService.structure('01 Apr').value, '99 Apr');
      expect(MaskingService.structure('(12-Jan-2025)').value, '(99-Jan-9999)');

      // Non-date contexts must mask the month word.
      expect(MaskingService.structure('may').value, 'xxx');
      expect(MaskingService.structure('May I help').value, 'Xxx X xxxx');
      expect(
        MaskingService.structure('September 2, 2025').value,
        'Xxxxxxxxx 9, 9999',
      );
      expect(MaskingService.structure('123-Jan').value, '999-Xxx');
      expect(MaskingService.structure('Jan-123').value, 'Xxx-999');
      expect(MaskingService.structure('Jan-20250').value, 'Xxx-99999');
      expect(MaskingService.structure('rahul12jan').value, 'xxxxx99xxx');
      expect(MaskingService.structure('may2025user').value, 'xxx9999xxxx');
      expect(MaskingService.structure('01; Apr').value, '99; Xxx');
      expect(MaskingService.structure('Apr,, 2025').value, 'Xxx,, 9999');
    });

    test('isKeptWord matches kept words and months case-insensitively', () {
      const kept = [
        'date',
        'txn',
        'transaction',
        'tran',
        'value',
        'dt',
        'description',
        'narration',
        'particulars',
        'remarks',
        'ref',
        'reference',
        'no',
        'cheque',
        'chq',
        'debit',
        'debits',
        'credit',
        'credits',
        'withdrawal',
        'withdrawals',
        'deposit',
        'deposits',
        'amt',
        'amount',
        'balance',
        'running',
        'closing',
        'opening',
        'inr',
        'rs',
        'dr',
        'cr',
        'direction',
        'total',
        'due',
        'minimum',
        'payment',
        'payments',
        'previous',
        'statement',
        'period',
        'from',
        'to',
        'of',
        'brought',
        'carried',
        'forward',
        'purchases',
        'fees',
        'charges',
        'interest',
        'limit',
        'available',
      ];
      const months = [
        'jan',
        'feb',
        'mar',
        'apr',
        'may',
        'jun',
        'jul',
        'aug',
        'sep',
        'sept',
        'oct',
        'nov',
        'dec',
        'january',
        'february',
        'march',
        'april',
        'june',
        'july',
        'august',
        'september',
        'october',
        'november',
        'december',
      ];

      for (final word in [...kept, ...months]) {
        expect(MaskingService.isKeptWord(word), isTrue, reason: word);
        expect(
          MaskingService.isKeptWord(word.toUpperCase()),
          isTrue,
          reason: word.toUpperCase(),
        );
      }

      expect(MaskingService.isKeptWord('page'), isFalse);
      expect(MaskingService.isKeptWord('rahul'), isFalse);
      expect(MaskingService.isKeptWord(''), isFalse);
      expect(MaskingService.isKeptWord('K'), isFalse);
    });
  });

  group('MaskingService.datesAndAmounts (Level 2)', () {
    test('handles empty, whitespace, and preserves rune count', () {
      final empty = MaskingService.datesAndAmounts('');
      expect(empty.value, '');
      expect(empty.level, MaskLevel.datesAndAmounts);

      const input = '01/04/2025\t\t₹1,250.00   नमस्ते';
      final masked = MaskingService.datesAndAmounts(input);
      expect(masked.value, '01/04/2025\t\t₹1,250.00   xxxxxx');
      expect(masked.value.runes.length, input.runes.length);
    });

    test('keeps all card Level 2 date, time, and amount examples', () {
      const kept = <String>[
        '01/04/2025',
        '01-04-25',
        '2025-04-01',
        '01-Apr-25',
        '01 Apr 2025',
        '10:22:33',
        '1,23,456.78',
        '1,250.00Cr',
        '(500.00)',
        '₹1,250.00',
        'Rs.1,250.00',
        '-45.50',
        '1234.5',
        '12,500',
      ];
      for (final sample in kept) {
        expect(
          MaskingService.datesAndAmounts(sample).value,
          sample,
          reason: sample,
        );
      }

      // Additional valid variants.
      expect(MaskingService.datesAndAmounts('04/13/2025').value, '04/13/2025');
      expect(MaskingService.datesAndAmounts('29/02/2024').value, '29/02/2024');
      expect(MaskingService.datesAndAmounts('12Jan25').value, '12Jan25');
      expect(MaskingService.datesAndAmounts('1:05').value, '1:05');
      expect(
        MaskingService.datesAndAmounts('(₹-1,250.00Cr.)').value,
        '(₹-1,250.00Cr.)',
      );
      expect(
        MaskingService.datesAndAmounts('INR1,250.00').value,
        'INR1,250.00',
      );
      expect(MaskingService.datesAndAmounts('rs500.00').value, 'rs500.00');
      expect(MaskingService.datesAndAmounts('Dr1,250.00').value, 'Dr1,250.00');
      expect(MaskingService.datesAndAmounts('12.50;').value, '12.50;');
      expect(MaskingService.datesAndAmounts('1,250.00,').value, '1,250.00,');
      expect(
        MaskingService.datesAndAmounts('01, Apr 2025').value,
        '01, Apr 2025',
      );
      expect(MaskingService.datesAndAmounts('Jan 2025').value, 'Jan 2025');
    });

    test('masks all card Level 2 non-date/non-amount/long-digit examples', () {
      final expectedMasked = <String, String>{
        '50100123456789': '99999999999999',
        '4321 5678 9012 3456': '9999 9999 9999 9999',
        '4321-5678-9012-3456': '9999-9999-9999-9999',
        'XXXXXXXX1234': 'XXXXXXXX9999',
        '9876543210': '9999999999',
        '+91 98765 43210': '+99 99999 99999',
        '1234 5678 9012': '9999 9999 9999',
        '123456.78': '999999.99',
        '12345': '99999',
        '2025': '9999',
        '1234': '9999',
        '12-34-56': '99-99-99',
        '32/13/2025': '99/99/9999',
        'xx1234.56': 'xx9999.99',
        'UPI/412345678901/NAME': 'XXX/999999999999/XXXX',
        '29/02/2025': '99/99/9999',
        '00-Jan-2025': '99-Jan-9999',
        '32-Jan-2025': '99-Jan-9999',
        '01/04-2025': '99/99-9999',
        '1234.567': '9999.999',
        '12345.67': '99999.99',
        '₹(1,250.00)': '₹(9,999.99)',
        '-₹1,250.00': '-₹9,999.99',
        'Dr1,250.00Cr': 'Dr9,999.99Cr',
        '1,250.00-+': '9,999.99-+',
        '123:45': '999:99',
      };
      for (final entry in expectedMasked.entries) {
        expect(
          MaskingService.datesAndAmounts(entry.key).value,
          entry.value,
          reason: entry.key,
        );
      }
    });
  });

  group('MaskingService.document', () {
    ExtractedWord word(
      String text, {
      double left = 10,
      double right = 50,
      double top = 10,
      double bottom = 20,
    }) => ExtractedWord(
      text: text,
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    );

    ExtractedPage makePage(int number, List<List<ExtractedWord>> lines) =>
        ExtractedPage(
          pageNumber: number,
          width: 600,
          height: 800,
          lines: [for (final ws in lines) ExtractedLine(ws)],
        );

    test(
      'produces p<page>l<n> ids, rounds coordinates, and skips empty pages',
      () {
        final page2Lines = List<List<ExtractedWord>>.generate(
          15,
          (i) => [
            word('01/04/2025', left: 12.4, right: 48.5),
            word('RAHUL', left: 60.6, right: 120.2),
          ],
        );
        final doc = ExtractedDocument(
          sourceName: 'statement.pdf',
          pages: [
            makePage(1, [
              [word('Date'), word('Balance')],
            ]),
            makePage(2, page2Lines),
            makePage(3, const []),
            makePage(4, [
              [word('1,250.00')],
            ]),
          ],
        );

        final masked = MaskingService.document(
          doc,
          level: MaskLevel.datesAndAmounts,
          maxPages: 4,
          maxLinesPerPage: 20,
        );

        expect(masked.level, MaskLevel.datesAndAmounts);
        expect(masked.lines.first.id, 'p1l1');
        expect(masked.lines.first.text, 'Date Balance');
        expect(masked.lines[14].id, 'p2l14');
        expect(masked.lines[14].words[0].text, '01/04/2025');
        expect(masked.lines[14].words[0].left, 12);
        expect(masked.lines[14].words[0].right, 49);
        expect(masked.lines[14].words[1].text, 'XXXXX');
        expect(masked.lines[14].words[1].left, 61);
        expect(masked.lines[14].words[1].right, 120);
        // Empty page 3 contributed nothing; page 4 line is p4l1.
        expect(masked.lines.last.id, 'p4l1');
        expect(masked.lines.last.text, '1,250.00');
        expect(masked.lines.length, 1 + 15 + 1);

        // Lists are unmodifiable.
        expect(() => masked.lines.clear(), throwsUnsupportedError);
        expect(() => masked.lines.first.words.clear(), throwsUnsupportedError);
      },
    );

    test('applies maxPages and maxLinesPerPage cut-offs', () {
      final doc = ExtractedDocument(
        sourceName: 'cut.pdf',
        pages: [
          makePage(1, const []),
          makePage(2, [
            [word('A')],
            [word('B')],
            [word('C')],
          ]),
          makePage(3, [
            [word('D')],
          ]),
        ],
      );

      final page1Only = MaskingService.document(
        doc,
        level: MaskLevel.structure,
        maxPages: 1,
        maxLinesPerPage: 10,
      );
      expect(page1Only.lines, isEmpty);

      final capped = MaskingService.document(
        doc,
        level: MaskLevel.structure,
        maxPages: 2,
        maxLinesPerPage: 2,
      );
      expect(capped.lines.map((l) => l.id).toList(), ['p2l1', 'p2l2']);
      expect(capped.lines.map((l) => l.text).toList(), ['X', 'X']);
    });

    test('handles split dates within a line but never across lines', () {
      final doc = ExtractedDocument(
        sourceName: 'split.pdf',
        pages: [
          makePage(1, [
            [
              word('01'),
              word('Apr', left: 30, right: 60),
              word('2025', left: 70, right: 110),
            ],
            [word('01')],
            [word('Apr')],
            [word('2025')],
          ]),
        ],
      );

      final masked = MaskingService.document(
        doc,
        level: MaskLevel.datesAndAmounts,
        maxPages: 1,
        maxLinesPerPage: 10,
      );
      expect(masked.lines[0].text, '01 Apr 2025');
      expect(masked.lines[1].text, '99');
      expect(masked.lines[2].text, 'Xxx');
      expect(masked.lines[3].text, '9999');
    });

    test('validates bounds on maxPages, maxLinesPerPage, and rune limit', () {
      final emptyDoc = ExtractedDocument(sourceName: 'e.pdf', pages: const []);
      expect(
        () => MaskingService.document(
          emptyDoc,
          level: MaskLevel.structure,
          maxPages: 0,
          maxLinesPerPage: 1,
        ),
        throwsArgumentError,
      );
      expect(
        () => MaskingService.document(
          emptyDoc,
          level: MaskLevel.structure,
          maxPages: 1,
          maxLinesPerPage: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => MaskingService.document(
          emptyDoc,
          level: MaskLevel.structure,
          maxPages: -2,
          maxLinesPerPage: 1,
        ),
        throwsArgumentError,
      );

      // Selected slice > 200,000 runes throws; unselected extra pages do not.
      final bigPageDoc = ExtractedDocument(
        sourceName: 'big.pdf',
        pages: [
          makePage(1, [
            [word('Date')],
          ]),
          makePage(2, [
            [word('a' * 200001)],
          ]),
        ],
      );
      expect(
        MaskingService.document(
          bigPageDoc,
          level: MaskLevel.structure,
          maxPages: 1,
          maxLinesPerPage: 10,
        ).lines.single.text,
        'Date',
      );
      expect(
        () => MaskingService.document(
          bigPageDoc,
          level: MaskLevel.structure,
          maxPages: 2,
          maxLinesPerPage: 10,
        ),
        throwsArgumentError,
      );
    });
  });

  group('Hostile inputs and rune limits', () {
    test('handles 200,000 runes quickly and rejects 200,001 runes', () {
      final maxA = 'a' * 200000;
      final max1 = '1' * 200000;
      final sw = Stopwatch()..start();
      expect(MaskingService.structure(maxA).value.length, 200000);
      expect(MaskingService.structure(max1).value.length, 200000);
      expect(MaskingService.datesAndAmounts(maxA).value.length, 200000);
      expect(MaskingService.datesAndAmounts(max1).value.length, 200000);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));

      expect(() => MaskingService.structure('a' * 200001), throwsArgumentError);
      expect(
        () => MaskingService.datesAndAmounts('1' * 200001),
        throwsArgumentError,
      );
    });

    test(
      'counts runes rather than UTF-16 code units for supplementary chars',
      () {
        final maxEmoji = '😀' * 200000;
        final tooManyEmoji = '😀' * 200001;
        expect(MaskingService.structure(maxEmoji).value.length, 200000);
        expect(
          () => MaskingService.structure(tooManyEmoji),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Text too long.',
            ),
          ),
        );
      },
    );

    test('default toString does not leak masked content', () {
      final text = MaskingService.structure('SECRET_PAYEE_12345');
      expect(text.toString(), "Instance of 'MaskedText'");
      final doc = MaskingService.document(
        ExtractedDocument(
          sourceName: 's.pdf',
          pages: [
            ExtractedPage(
              pageNumber: 1,
              width: 100,
              height: 100,
              lines: [
                ExtractedLine([
                  const ExtractedWord(
                    text: 'SECRET',
                    left: 10,
                    top: 10,
                    right: 50,
                    bottom: 20,
                  ),
                ]),
              ],
            ),
          ],
        ),
        level: MaskLevel.structure,
        maxPages: 1,
        maxLinesPerPage: 1,
      );
      expect(doc.toString(), "Instance of 'MaskedDocument'");
      expect(doc.lines.single.toString(), "Instance of 'MaskedLine'");
      expect(
        doc.lines.single.words.single.toString(),
        "Instance of 'MaskedWord'",
      );
    });
  });
}
