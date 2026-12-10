import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/data/gemini_rest_client.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _testKey = 'test-key-not-real';
const _defaultModel = 'gemini-2.5-flash';
const _prompt = AiPrompt.statementLayoutV1;

/// SHA-256 of the request body the pre-TASK-058 client sent for the layout
/// prompt with payload `9 99` (computed from the old constants).
const _layoutBodySha256 =
    'b715f8e5ced0a2a726a83707e50aaeca7b85ac118f3abcb3cc3b163c82a35d6d';

AiPayload _samplePayload() =>
    AiPayload.text(MaskingService.structure('Date 01-Jan-2025 Amount 99.00'));

String _successBody(String innerJsonText) => jsonEncode({
  'candidates': [
    {
      'content': {
        'parts': [
          {'text': innerJsonText},
        ],
      },
      'finishReason': 'STOP',
    },
  ],
});

void main() {
  late InMemorySecretStore secrets;
  late List<Duration> recordedSleeps;
  late List<http.BaseRequest> recordedRequests;

  setUp(() async {
    secrets = InMemorySecretStore();
    await secrets.write(SecretNames.geminiApiKey, _testKey);
    recordedSleeps = [];
    recordedRequests = [];
  });

  GeminiRestClient makeClient(
    http.Client httpClient, {
    String? model = _defaultModel,
    Duration timeout = const Duration(seconds: 60),
  }) => GeminiRestClient(
    secrets: secrets,
    modelName: () async => model,
    httpClient: httpClient,
    timeout: timeout,
    sleep: (d) async => recordedSleeps.add(d),
  );

  Future<void> expectAiFailure(
    Future<Object?> action,
    AiErrorCode expectedCode, {
    String? leakedResponseText,
    String? payloadBody,
  }) async {
    late AiException caught;
    try {
      await action;
      fail('Expected AiException($expectedCode)');
    } on AiException catch (error) {
      caught = error;
    }
    expect(caught.code, expectedCode);
    final text = caught.toString();
    expect(text, 'AiException(${expectedCode.name})');
    expect(text, isNot(contains(_testKey)));
    if (payloadBody != null && payloadBody.isNotEmpty) {
      expect(text, isNot(contains(payloadBody)));
    }
    if (leakedResponseText != null && leakedResponseText.isNotEmpty) {
      expect(text, isNot(contains(leakedResponseText)));
    }
  }

  group('Request shape and validation', () {
    test(
      'generateJson sends exact HTTPS request with key only in header',
      () async {
        final payload = _samplePayload();
        late Map<String, Object?> decodedRequestBody;

        final mock = MockClient((request) async {
          recordedRequests.add(request);
          decodedRequestBody = jsonDecode(request.body) as Map<String, Object?>;
          return http.Response(_successBody('{"ok":true}'), 200);
        });

        final result = await makeClient(mock)
            .generateJson(prompt: AiPrompt.statementLayoutV1, payload: payload);

        expect(result, {'ok': true});
        expect(recordedRequests, hasLength(1));
        final req = recordedRequests.single;
        expect(req.method, 'POST');
        expect(req.url.scheme, 'https');
        expect(req.url.host, aiAllowedHost);
        expect(req.url.path, '/v1beta/models/$_defaultModel:generateContent');
        expect(req.url.hasQuery, isFalse);
        expect(req.url.toString(), isNot(contains(_testKey)));
        expect(req.headers['x-goog-api-key'], _testKey);
        expect(req.headers['content-type'], startsWith('application/json'));
        expect(decodedRequestBody, {
          'systemInstruction': {
            'parts': [
              {'text': _prompt.systemInstruction},
            ],
          },
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': payload.body},
              ],
            },
          ],
          'generationConfig': {
            'temperature': 0,
            'responseMimeType': 'application/json',
            'responseSchema': _prompt.responseSchema,
          },
        });
        expect((req as http.Request).followRedirects, isFalse);
      },
    );

    test(
      'layout prompt request body is byte-identical to the pre-AiPrompt body',
      () async {
        final payload = AiPayload.text(MaskingService.structure('1 23'));
        expect(payload.body, '9 99');
        final mock = MockClient((request) async {
          recordedRequests.add(request);
          return http.Response(_successBody('{"ok":true}'), 200);
        });

        await makeClient(mock)
            .generateJson(prompt: AiPrompt.statementLayoutV1, payload: payload);

        final bytes = (recordedRequests.single as http.Request).bodyBytes;
        expect(bytes, hasLength(2888));
        expect(sha256.convert(bytes).toString(), _layoutBodySha256);
      },
    );

    test('every prompt instruction is non-empty and at most 8,000 chars', () {
      for (final prompt in AiPrompt.values) {
        expect(prompt.systemInstruction.trim(), isNotEmpty);
        expect(
          prompt.systemInstruction.length,
          lessThanOrEqualTo(maxAiSystemInstructionLength),
        );
      }
    });
    test('missing or blank key fails with noKey and zero requests', () async {
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        return http.Response('{}', 200);
      });
      final payload = _samplePayload();

      await secrets.delete(SecretNames.geminiApiKey);
      await expectAiFailure(
        makeClient(mock)
            .generateJson(prompt: AiPrompt.statementLayoutV1, payload: payload),
        AiErrorCode.noKey,
      );
      await expectAiFailure(makeClient(mock).listModels(), AiErrorCode.noKey);

      await secrets.write(SecretNames.geminiApiKey, '   ');
      await expectAiFailure(
        makeClient(mock)
            .generateJson(prompt: AiPrompt.statementLayoutV1, payload: payload),
        AiErrorCode.noKey,
      );
      await expectAiFailure(makeClient(mock).listModels(), AiErrorCode.noKey);
      expect(recordedRequests, isEmpty);
    });

    for (final invalidModel in [
      null,
      '',
      '   ',
      'Models/x',
      'models/gemini-2.5-flash',
      'a b',
      'a' * 65,
    ]) {
      test(
        'invalid model ${jsonEncode(invalidModel)} fails with noModel and zero requests',
        () async {
          final mock = MockClient((request) async {
            recordedRequests.add(request);
            return http.Response('{}', 200);
          });
          await expectAiFailure(
            makeClient(mock, model: invalidModel).generateJson(
              prompt: AiPrompt.statementLayoutV1,
              payload: _samplePayload(),
            ),
            AiErrorCode.noModel,
          );
          expect(recordedRequests, isEmpty);
        },
      );
    }

    test('accepts valid 64-char model id', () async {
      final model64 = 'a' * 64;
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        return http.Response(_successBody('{"ok":true}'), 200);
      });
      final res = await makeClient(mock, model: model64).generateJson(
        prompt: AiPrompt.statementLayoutV1,
        payload: _samplePayload(),
      );
      expect(res, {'ok': true});
      expect(
        recordedRequests.single.url.path,
        '/v1beta/models/$model64:generateContent',
      );
    });
  });

  group('Status code mapping and leak checks', () {
    final cases = <({int status, String body, AiErrorCode code, int requests})>[
      (
        status: 400,
        body: jsonEncode({
          'error': {
            'message': 'Bad field',
            'details': [
              {'reason': 'INVALID_ARGUMENT'},
            ],
          },
        }),
        code: AiErrorCode.malformed,
        requests: 1,
      ),
      (
        status: 400,
        body: jsonEncode({
          'error': {
            'message': 'API key not valid.',
            'details': [
              {'reason': 'API_KEY_INVALID'},
            ],
          },
        }),
        code: AiErrorCode.unauthorized,
        requests: 1,
      ),
      (
        status: 400,
        body: jsonEncode({
          'error': {'message': 'API_KEY_INVALID in message'},
        }),
        code: AiErrorCode.unauthorized,
        requests: 1,
      ),
      (
        status: 401,
        body: 'secret-err-401',
        code: AiErrorCode.unauthorized,
        requests: 1,
      ),
      (
        status: 403,
        body: 'secret-err-403',
        code: AiErrorCode.unauthorized,
        requests: 1,
      ),
      (
        status: 404,
        body: 'secret-err-404',
        code: AiErrorCode.noModel,
        requests: 1,
      ),
      (
        status: 429,
        body: 'secret-err-429',
        code: AiErrorCode.quota,
        requests: 3,
      ),
      (
        status: 500,
        body: 'secret-err-500',
        code: AiErrorCode.server,
        requests: 3,
      ),
      (
        status: 502,
        body: 'secret-err-502',
        code: AiErrorCode.server,
        requests: 3,
      ),
      (
        status: 503,
        body: 'secret-err-503',
        code: AiErrorCode.server,
        requests: 3,
      ),
      (
        status: 504,
        body: 'secret-err-504',
        code: AiErrorCode.server,
        requests: 3,
      ),
      (
        status: 418,
        body: 'secret-err-418',
        code: AiErrorCode.malformed,
        requests: 1,
      ),
    ];

    for (final c in cases) {
      test(
        'status ${c.status} maps to ${c.code.name} without leaking',
        () async {
          final payload = _samplePayload();
          final mock = MockClient((request) async {
            recordedRequests.add(request);
            return http.Response(c.body, c.status);
          });
          await expectAiFailure(
            makeClient(mock).generateJson(
              prompt: AiPrompt.statementLayoutV1,
              payload: payload,
            ),
            c.code,
            leakedResponseText: c.body,
            payloadBody: payload.body,
          );
          expect(recordedRequests, hasLength(c.requests));
        },
      );
    }
  });

  group('200 response parsing', () {
    test('non-JSON and JSON-array bodies fail with malformed', () async {
      final payload = _samplePayload();
      for (final raw in ['not json', '[1, 2, 3]', '"just string"']) {
        final mock = MockClient((_) async => http.Response(raw, 200));
        await expectAiFailure(
          makeClient(
            mock,
          ).generateJson(prompt: AiPrompt.statementLayoutV1, payload: payload),
          AiErrorCode.malformed,
          leakedResponseText: raw,
          payloadBody: payload.body,
        );
      }
    });

    test('promptFeedback.blockReason, missing or empty candidates fail with refused', () async {
      final payload = _samplePayload();
      for (final raw in [
        jsonEncode({
          'promptFeedback': {'blockReason': 'SAFETY'},
          'candidates': [],
        }),
        jsonEncode({'promptFeedback': {}}),
        jsonEncode({'candidates': []}),
      ]) {
        final mock = MockClient((_) async => http.Response(raw, 200));
        await expectAiFailure(
          makeClient(
            mock,
          ).generateJson(prompt: AiPrompt.statementLayoutV1, payload: payload),
          AiErrorCode.refused,
          leakedResponseText: raw,
          payloadBody: payload.body,
        );
      }
    });

    for (final reason in [
      'SAFETY',
      'RECITATION',
      'BLOCKLIST',
      'PROHIBITED_CONTENT',
      'SPII',
    ]) {
      test('finishReason $reason fails with refused', () async {
        final raw = jsonEncode({
          'candidates': [
            {
              'finishReason': reason,
              'content': {
                'parts': [
                  {'text': '{"ok":true}'},
                ],
              },
            },
          ],
        });
        final mock = MockClient((_) async => http.Response(raw, 200));
        await expectAiFailure(
          makeClient(mock).generateJson(
            prompt: AiPrompt.statementLayoutV1,
            payload: _samplePayload(),
          ),
          AiErrorCode.refused,
          leakedResponseText: raw,
        );
      });
    }

    test('finishReason MAX_TOKENS fails with malformed', () async {
      final raw = jsonEncode({
        'candidates': [
          {
            'finishReason': 'MAX_TOKENS',
            'content': {
              'parts': [
                {'text': '{"ok":true}'},
              ],
            },
          },
        ],
      });
      final mock = MockClient((_) async => http.Response(raw, 200));
      await expectAiFailure(
        makeClient(mock).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        ),
        AiErrorCode.malformed,
        leakedResponseText: raw,
      );
    });

    test(
      'missing text, non-JSON text, and JSON-array text fail with malformed',
      () async {
        for (final parts in [
          <Object?>[],
          [
            {'text': 123},
          ],
          [
            {'text': ''},
          ],
          [
            {'text': 'not-json-at-all'},
          ],
          [
            {'text': '[1, 2]'},
          ],
        ]) {
          final raw = jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {'parts': parts},
              },
            ],
          });
          final mock = MockClient((_) async => http.Response(raw, 200));
          await expectAiFailure(
            makeClient(mock).generateJson(
              prompt: AiPrompt.statementLayoutV1,
              payload: _samplePayload(),
            ),
            AiErrorCode.malformed,
            leakedResponseText: raw,
          );
        }
      },
    );

    test(
      'concatenates multiple text parts and ignores non-string parts',
      () async {
        final raw = jsonEncode({
          'candidates': [
            {
              'finishReason': 'STOP',
              'content': {
                'parts': [
                  {'thought': true},
                  {'text': '{"a":'},
                  {'text': 999},
                  {'text': '42,"b":"ok"}'},
                ],
              },
            },
          ],
        });
        final mock = MockClient((_) async => http.Response(raw, 200));
        final decoded = await makeClient(mock).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        );
        expect(decoded, {'a': 42, 'b': 'ok'});
      },
    );

    test('response larger than 1 MiB fails with malformed while reading stream', () async {
      var chunksSent = 0;
      final mock = MockClient.streaming((request, bodyStream) async {
        recordedRequests.add(request);
        final controller = StreamController<List<int>>();
        // Send two 512 KiB chunks + 1 byte = 1,048,577 bytes, then abort check.
        unawaited(
          Future<void>(() async {
            chunksSent++;
            controller.add(Uint8List(524288));
            await Future<void>.delayed(Duration.zero);
            chunksSent++;
            controller.add(Uint8List(524288));
            await Future<void>.delayed(Duration.zero);
            chunksSent++;
            controller.add([0x20]); // 1,048,577th byte triggers cap
            await Future<void>.delayed(Duration.zero);
            if (!controller.isClosed) {
              chunksSent++;
              controller.add(Uint8List(524288));
            }
            await controller.close();
          }),
        );
        return http.StreamedResponse(controller.stream, 200);
      });

      await expectAiFailure(
        makeClient(mock).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        ),
        AiErrorCode.malformed,
      );
      expect(recordedRequests, hasLength(1));
      expect(chunksSent, lessThanOrEqualTo(4));
    });
  });

  group('Retries and network/timeout errors', () {
    test('503, 503, 200 succeeds after sleeps of 2 s and 6 s', () async {
      var calls = 0;
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        calls++;
        if (calls <= 2) {
          return http.Response('unavailable-$calls', 503);
        }
        return http.Response(_successBody('{"ok":true}'), 200);
      });

      final res = await makeClient(mock).generateJson(
        prompt: AiPrompt.statementLayoutV1,
        payload: _samplePayload(),
      );
      expect(res, {'ok': true});
      expect(recordedRequests, hasLength(3));
      expect(recordedSleeps, const [
        Duration(seconds: 2),
        Duration(seconds: 6),
      ]);
    });

    test(
      '429 three times fails with quota after 3 requests and 2s, 6s sleeps',
      () async {
        final mock = MockClient((request) async {
          recordedRequests.add(request);
          return http.Response('rate-limited', 429);
        });

        await expectAiFailure(
          makeClient(mock).generateJson(
            prompt: AiPrompt.statementLayoutV1,
            payload: _samplePayload(),
          ),
          AiErrorCode.quota,
          leakedResponseText: 'rate-limited',
        );
        expect(recordedRequests, hasLength(3));
        expect(recordedSleeps, const [
          Duration(seconds: 2),
          Duration(seconds: 6),
        ]);
      },
    );

    test('401 fails after 1 request with no sleep', () async {
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        return http.Response('bad key', 401);
      });

      await expectAiFailure(
        makeClient(mock).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        ),
        AiErrorCode.unauthorized,
        leakedResponseText: 'bad key',
      );
      expect(recordedRequests, hasLength(1));
      expect(recordedSleeps, isEmpty);
    });

    for (final status in [301, 302, 307, 308]) {
      test('$status redirect is not followed and fails with malformed, '
          'one request each, no sleep', () async {
        final mock = MockClient((request) async {
          recordedRequests.add(request);
          return http.Response(
            '',
            status,
            headers: {'location': 'https://attacker.invalid/steal'},
          );
        });

        await expectAiFailure(
          makeClient(mock).generateJson(
            prompt: AiPrompt.statementLayoutV1,
            payload: _samplePayload(),
          ),
          AiErrorCode.malformed,
        );
        expect(recordedRequests, hasLength(1));
        await expectAiFailure(
          makeClient(mock).listModels(),
          AiErrorCode.malformed,
        );
        expect(recordedRequests, hasLength(2));
        for (final request in recordedRequests) {
          expect((request as http.Request).followRedirects, isFalse);
          expect(request.url.host, aiAllowedHost);
        }
        expect(recordedSleeps, isEmpty);
      });
    }

    // 0xC3 0x28 is not valid UTF-8.
    const garbled = <int>[0xC3, 0x28];

    test(
      '503 with a garbled body fails with server after 3 requests',
      () async {
        final mock = MockClient((request) async {
          recordedRequests.add(request);
          return http.Response.bytes(garbled, 503);
        });

        await expectAiFailure(
          makeClient(mock).generateJson(
            prompt: AiPrompt.statementLayoutV1,
            payload: _samplePayload(),
          ),
          AiErrorCode.server,
        );
        expect(recordedRequests, hasLength(3));
        expect(recordedSleeps, const [
          Duration(seconds: 2),
          Duration(seconds: 6),
        ]);
      },
    );

    test('200 with invalid UTF-8 fails with malformed, not retried', () async {
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        return http.Response.bytes(garbled, 200);
      });

      await expectAiFailure(
        makeClient(mock).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        ),
        AiErrorCode.malformed,
      );
      expect(recordedRequests, hasLength(1));
      expect(recordedSleeps, isEmpty);
    });

    test('400 with invalid UTF-8 fails with malformed, not retried', () async {
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        return http.Response.bytes(garbled, 400);
      });

      await expectAiFailure(
        makeClient(mock).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        ),
        AiErrorCode.malformed,
      );
      expect(recordedRequests, hasLength(1));
      expect(recordedSleeps, isEmpty);
    });

    test(
      'network exceptions retry and recover on 200, or fail with offline',
      () async {
        for (final exception in <Object>[
          const SocketException('no route'),
          const HandshakeException('tls failed'),
          http.ClientException('connection reset'),
        ]) {
          recordedRequests.clear();
          recordedSleeps.clear();
          var calls = 0;
          final recovering = MockClient((request) async {
            recordedRequests.add(request);
            if (calls++ == 0) {
              throw exception;
            }
            return http.Response(_successBody('{"recovered":true}'), 200);
          });

          final res = await makeClient(recovering).generateJson(
            prompt: AiPrompt.statementLayoutV1,
            payload: _samplePayload(),
          );
          expect(res, {'recovered': true});
          expect(recordedRequests, hasLength(2));
          expect(recordedSleeps, const [Duration(seconds: 2)]);

          recordedRequests.clear();
          recordedSleeps.clear();
          final failing = MockClient((request) async {
            recordedRequests.add(request);
            throw exception;
          });
          await expectAiFailure(
            makeClient(failing).generateJson(
              prompt: AiPrompt.statementLayoutV1,
              payload: _samplePayload(),
            ),
            AiErrorCode.offline,
          );
          expect(recordedRequests, hasLength(3));
          expect(recordedSleeps, const [
            Duration(seconds: 2),
            Duration(seconds: 6),
          ]);
        }
      },
    );

    test('timeout fails with timeout after 1 request and no sleep', () async {
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return http.Response(_successBody('{"ok":true}'), 200);
      });

      await expectAiFailure(
        makeClient(mock, timeout: const Duration(milliseconds: 5)).generateJson(
          prompt: AiPrompt.statementLayoutV1,
          payload: _samplePayload(),
        ),
        AiErrorCode.timeout,
      );
      expect(recordedRequests, hasLength(1));
      expect(recordedSleeps, isEmpty);
    });
  });

  group('listModels', () {
    test('requests v1beta/models?pageSize=200, filters generateContent, strips prefix, sorts', () async {
      final mock = MockClient((request) async {
        recordedRequests.add(request);
        return http.Response(
          jsonEncode({
            'models': [
              {
                'name': 'models/gemini-2.5-pro',
                'supportedGenerationMethods': ['generateContent'],
              },
              {
                'name': 'models/embedding-001',
                'supportedGenerationMethods': ['embedContent'],
              },
              {'name': 'models/aqa'},
              {
                'name': 'models/gemini-2.5-flash',
                'supportedGenerationMethods': [
                  'generateContent',
                  'countTokens',
                ],
              },
            ],
          }),
          200,
        );
      });

      final models = await makeClient(mock).listModels();
      expect(models, ['gemini-2.5-flash', 'gemini-2.5-pro']);
      final req = recordedRequests.single;
      expect(req.method, 'GET');
      expect(req.url.scheme, 'https');
      expect(req.url.host, aiAllowedHost);
      expect(req.url.path, '/v1beta/models');
      expect(req.url.queryParameters, {'pageSize': '200'});
      expect(req.headers['x-goog-api-key'], _testKey);
      expect(req.url.toString(), isNot(contains(_testKey)));
      expect((req as http.Request).followRedirects, isFalse);
    });

    test(
      'malformed models list fails with malformed without leaking',
      () async {
        for (final raw in [
          'not json',
          '[]',
          '{}',
          '{"models": "bad"}',
          '{"models": [123]}',
          '{"models": [{"name": ""}]}',
          '{"models": [{"name": "models/"}]}',
          '{"models": [{"name": "models/x", "supportedGenerationMethods": "bad"}]}',
        ]) {
          final mock = MockClient((_) async => http.Response(raw, 200));
          await expectAiFailure(
            makeClient(mock).listModels(),
            AiErrorCode.malformed,
            leakedResponseText: raw,
          );
        }
      },
    );
  });
}
