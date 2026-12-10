import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';

void main() {
  group('AiPayload', () {
    test('body equals MaskedText value', () {
      final masked = MaskingService.structure(
        'Date Amount\n01-Jan-2025 ₹100.00',
      );
      final payload = AiPayload.text(masked);
      expect(payload.body, masked.value);
    });

    test('renderMaskedDocument formats a two-line document exactly', () {
      final doc = ExtractedDocument(
        sourceName: 'statement.pdf',
        pages: [
          ExtractedPage(
            pageNumber: 1,
            width: 600,
            height: 800,
            lines: [
              ExtractedLine(const [
                ExtractedWord(
                  text: 'Date',
                  left: 10.2,
                  top: 10,
                  right: 40.8,
                  bottom: 20,
                ),
                ExtractedWord(
                  text: 'Amount',
                  left: 100.4,
                  top: 10,
                  right: 160.6,
                  bottom: 20,
                ),
              ]),
              ExtractedLine(const [
                ExtractedWord(
                  text: '01-Jan-2025',
                  left: 10.0,
                  top: 30,
                  right: 80.0,
                  bottom: 40,
                ),
                ExtractedWord(
                  text: '1,250.00',
                  left: 100.0,
                  top: 30,
                  right: 160.0,
                  bottom: 40,
                ),
              ]),
            ],
          ),
        ],
      );

      final maskedDoc = MaskingService.document(
        doc,
        level: MaskLevel.structure,
        maxPages: 2,
        maxLinesPerPage: 20,
      );

      const expected =
          'p1l1 | 0@10-41:Date 1@100-161:Amount\n'
          'p1l2 | 0@10-80:99-Jan-9999 1@100-160:9,999.99';
      expect(renderMaskedDocument(maskedDoc), expected);
      expect(AiPayload.document(maskedDoc).body, expected);
    });

    test('sha256Hex returns lower-case SHA-256 hex of UTF-8 bytes', () {
      final empty = AiPayload.text(MaskingService.structure(''));
      expect(
        empty.sha256Hex,
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );

      // 'Date' is preserved verbatim by MaskingService.structure.
      // SHA-256('Date') = 94b3f74d44d8f29e57c0f60dc0e47f0a8fb8d6c993d7ef2d4e8d2d29a4f1b4c8? Let's verify against known 'Date' or '999':
      // Known NIST SHA-256('999') or '000' -> '999' is produced by MaskingService.structure('123').
      // Even simpler: MaskingService.structure('a') -> 'x'; SHA-256('x') = 2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881.
      final x = AiPayload.text(MaskingService.structure('a'));
      expect(x.body, 'x');
      expect(
        x.sha256Hex,
        '2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881',
      );
    });

    test('accepts 400,000-character body and rejects 400,001 characters', () {
      // Build a MaskedDocument whose rendered output is near 400,000 chars
      // while staying well within MaskingService's 200,000-rune input cap.
      MaskedDocument makeDocWithExtra(int extraChars) {
        final lines = <ExtractedLine>[
          for (var lineIdx = 0; lineIdx < 800; lineIdx++)
            ExtractedLine([
              for (var w = 0; w < 38; w++)
                ExtractedWord(
                  text: '1',
                  left: 100 + w * 10,
                  top: lineIdx * 10 + 1,
                  right: 105 + w * 10,
                  bottom: lineIdx * 10 + 8,
                ),
            ]),
        ];
        final baseDoc = MaskingService.document(
          ExtractedDocument(
            sourceName: 'big.pdf',
            pages: [
              ExtractedPage(
                pageNumber: 1,
                width: 1000,
                height: 10000,
                lines: lines,
              ),
            ],
          ),
          level: MaskLevel.structure,
          maxPages: 1,
          maxLinesPerPage: 1000,
        );
        final baseLen = renderMaskedDocument(baseDoc).length;
        // Adjust with one final line containing a single word of exact length.
        const headerLen = 'p1l801 | 0@100-105:'.length + 1; // +1 for '\n'
        final wordLen = (400000 + extraChars) - baseLen - headerLen;
        final fullDoc = ExtractedDocument(
          sourceName: 'big.pdf',
          pages: [
            ExtractedPage(
              pageNumber: 1,
              width: 1000,
              height: 10000,
              lines: [
                ...lines,
                ExtractedLine([
                  ExtractedWord(
                    text: '9' * wordLen,
                    left: 100,
                    top: 8010,
                    right: 105,
                    bottom: 8018,
                  ),
                ]),
              ],
            ),
          ],
        );
        return MaskingService.document(
          fullDoc,
          level: MaskLevel.structure,
          maxPages: 1,
          maxLinesPerPage: 1000,
        );
      }

      final atLimit = makeDocWithExtra(0);
      expect(renderMaskedDocument(atLimit).length, 400000);
      expect(AiPayload.document(atLimit).body.length, 400000);

      final tooLong = makeDocWithExtra(1);
      expect(renderMaskedDocument(tooLong).length, 400001);
      expect(() => AiPayload.document(tooLong), throwsArgumentError);
    });
  });

  group('AiException', () {
    test('toString contains only code name', () {
      for (final code in AiErrorCode.values) {
        expect(AiException(code).toString(), 'AiException(${code.name})');
      }
    });
  });

  group('FakeAiClient', () {
    test(
      'queues results and exceptions, records calls, throws when empty',
      () async {
        final fake = FakeAiClient();
        fake.enqueueJson({'ok': true});
        fake.enqueueJsonError(const AiException(AiErrorCode.quota));
        fake.enqueueModels(['gemini-2.5-flash']);
        fake.enqueueModelsError(const AiException(AiErrorCode.unauthorized));

        final payload = AiPayload.text(MaskingService.structure('Date'));
        const prompt = AiPrompt.statementLayoutV1;

        expect(await fake.generateJson(prompt: prompt, payload: payload), {
          'ok': true,
        });
        expect(fake.calls, hasLength(1));
        expect(fake.calls.single.prompt, prompt);
        expect(fake.calls.single.systemInstruction, prompt.systemInstruction);
        expect(fake.calls.single.body, 'Date');
        expect(fake.calls.single.responseSchema, same(prompt.responseSchema));

        await expectLater(
          fake.generateJson(prompt: prompt, payload: payload),
          throwsA(
            isA<AiException>().having((e) => e.code, 'code', AiErrorCode.quota),
          ),
        );
        await expectLater(
          fake.generateJson(prompt: prompt, payload: payload),
          throwsStateError,
        );

        expect(await fake.listModels(), ['gemini-2.5-flash']);
        await expectLater(
          fake.listModels(),
          throwsA(
            isA<AiException>().having(
              (e) => e.code,
              'code',
              AiErrorCode.unauthorized,
            ),
          ),
        );
        await expectLater(fake.listModels(), throwsStateError);
      },
    );
  });

  group('AiPayload.idLines', () {
    MaskedText name(String text) => MaskingService.merchantName(text)!;

    Matcher argumentError(String message) => throwsA(
      isA<ArgumentError>().having((e) => e.message, 'message', message),
    );

    test('renders one "<id> | <text>" line per entry', () {
      final payload = AiPayload.idLines([
        ('c1', MaskingService.categoryName('Food & dining')!),
        ('m12', name('swiggy foods')),
      ]);
      expect(payload.body, 'c1 | Food & dining\nm12 | swiggy foods');
    });

    test('accepts the largest four-digit ids', () {
      final payload = AiPayload.idLines([('c9999', name('kfc'))]);
      expect(payload.body, 'c9999 | kfc');
    });

    test('rejects an empty list', () {
      expect(() => AiPayload.idLines(const []), argumentError('No lines.'));
    });

    test('rejects bad ids with a fixed message', () {
      for (final id in ['c0', 'x1', 'm12345', 'm01', 'M1', ' c1', 'c', '']) {
        expect(
          () => AiPayload.idLines([(id, name('kfc'))]),
          argumentError('Bad line id.'),
          reason: id,
        );
      }
    });

    test('rejects a duplicate id', () {
      expect(
        () => AiPayload.idLines([
          ('m1', name('kfc')),
          ('m1', name('swiggy foods')),
        ]),
        argumentError('Duplicate line id.'),
      );
    });

    test('rejects text containing a line break, without echoing it', () {
      final withNewline = MaskingService.structure('Date\nAmount');
      final withReturn = MaskingService.structure('Date\rAmount');
      expect(
        () => AiPayload.idLines([('c1', withNewline)]),
        argumentError('Line text contains a line break.'),
      );
      expect(
        () => AiPayload.idLines([('c1', withReturn)]),
        argumentError('Line text contains a line break.'),
      );
    });
  });
}
