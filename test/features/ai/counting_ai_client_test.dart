import 'package:expense_manager/features/ai/data/counting_ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';

/// Records "inner" in [log] when called, then delegates to [fake].
final class _LoggingClient implements AiClient {
  _LoggingClient(this.fake, this.log);

  final FakeAiClient fake;
  final List<String> log;

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) {
    log.add('inner');
    return fake.generateJson(prompt: prompt, payload: payload);
  }

  @override
  Future<List<String>> listModels() => fake.listModels();
}

void main() {
  final payload = AiPayload.idLines([
    ('c1', MaskingService.categoryName('Food')!),
  ]);
  const prompt = AiPrompt.categorySuggestionV1;

  test('counts before delegating, and passes the answer through', () async {
    final log = <String>[];
    final fake = FakeAiClient(
      jsonResults: [
        {'suggestions': <Object?>[]},
      ],
    );
    final client = CountingAiClient(
      _LoggingClient(fake, log),
      onGenerate: () async => log.add('count'),
    );

    final answer = await client.generateJson(prompt: prompt, payload: payload);

    expect(log, ['count', 'inner']);
    expect(answer, {'suggestions': <Object?>[]});
    expect(fake.calls.single.body, payload.body);
    expect(fake.calls.single.prompt, prompt);
  });

  test('an attempt that ends in AiException is still counted', () async {
    var counted = 0;
    final fake = FakeAiClient(
      jsonResults: [const AiException(AiErrorCode.quota)],
    );
    final client = CountingAiClient(fake, onGenerate: () async => counted++);

    await expectLater(
      client.generateJson(prompt: prompt, payload: payload),
      throwsA(
        isA<AiException>().having((e) => e.code, 'code', AiErrorCode.quota),
      ),
    );
    expect(counted, 1);
    expect(fake.calls, hasLength(1));
  });

  test('a failing count stops the call (fail closed)', () async {
    final fake = FakeAiClient(
      jsonResults: [
        {'suggestions': <Object?>[]},
      ],
    );
    final client = CountingAiClient(
      fake,
      onGenerate: () async => throw StateError('Invalid AI setting.'),
    );

    await expectLater(
      client.generateJson(prompt: prompt, payload: payload),
      throwsStateError,
    );
    expect(fake.calls, isEmpty);
  });

  test('listModels is passed through and not counted', () async {
    var counted = 0;
    final fake = FakeAiClient(
      modelResults: [
        ['gemini-a', 'gemini-b'],
      ],
    );
    final client = CountingAiClient(fake, onGenerate: () async => counted++);

    expect(await client.listModels(), ['gemini-a', 'gemini-b']);
    expect(fake.listModelsCallCount, 1);
    expect(counted, 0);
    expect(client.inner, same(fake));
  });
}
