/// Gemini REST adapter over `package:http`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../../core/security/secret_store.dart';
import '../domain/ai_client.dart';
import '../domain/ai_prompts.dart';

/// Only host this app ever contacts for AI requests.
const String aiAllowedHost = 'generativelanguage.googleapis.com';

const int _maxResponseBytes = 1048576;
const List<Duration> _retryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 6),
];
const Set<AiErrorCode> _retryableCodes = {
  AiErrorCode.offline,
  AiErrorCode.quota,
  AiErrorCode.server,
};
const Set<String> _refusingFinishReasons = {
  'SAFETY',
  'RECITATION',
  'BLOCKLIST',
  'PROHIBITED_CONTENT',
  'SPII',
};
final RegExp _modelIdPattern = RegExp(r'^[a-z0-9][a-z0-9.\-]{0,63}$');

/// [AiClient] backed by the Gemini `v1beta` REST API.
final class GeminiRestClient implements AiClient {
  /// Creates a client reading its API key from [secrets] and active model
  /// from [modelName].
  GeminiRestClient({
    required SecretStore secrets,
    required Future<String?> Function() modelName,
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 60),
    Future<void> Function(Duration)? sleep,
  }) : _secrets = secrets,
       _modelName = modelName,
       _httpClient = httpClient,
       _timeout = timeout,
       _sleep = sleep ?? Future<void>.delayed;

  final SecretStore _secrets;
  final Future<String?> Function() _modelName;
  final http.Client? _httpClient;
  final Duration _timeout;
  final Future<void> Function(Duration) _sleep;

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    final systemInstruction = prompt.systemInstruction;
    if (systemInstruction.trim().isEmpty ||
        systemInstruction.length > maxAiSystemInstructionLength) {
      throw ArgumentError('Invalid system instruction.');
    }
    final key = await _readKey();
    final model = await _readModel();
    final url = Uri.https(
      aiAllowedHost,
      '/v1beta/models/$model:generateContent',
    );
    final encodedBody = jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': systemInstruction},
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
        'responseSchema': prompt.responseSchema,
      },
    });

    final responseBody = await _executeWithRetry(() {
      final request = http.Request('POST', url)
        ..followRedirects = false
        ..headers['x-goog-api-key'] = key
        ..headers['content-type'] = 'application/json'
        ..body = encodedBody;
      return request;
    });
    return _parseGenerateJsonResponse(responseBody);
  }

  @override
  Future<List<String>> listModels() async {
    final key = await _readKey();
    final url = Uri.https(aiAllowedHost, '/v1beta/models', const {
      'pageSize': '200',
    });
    final responseBody = await _executeWithRetry(() {
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers['x-goog-api-key'] = key;
      return request;
    });
    return _parseListModelsResponse(responseBody);
  }

  Future<String> _readKey() async {
    final String? raw;
    try {
      raw = await _secrets.read(SecretNames.geminiApiKey);
    } catch (_) {
      throw const AiException(AiErrorCode.noKey);
    }
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      throw const AiException(AiErrorCode.noKey);
    }
    return trimmed;
  }

  Future<String> _readModel() async {
    final String? raw;
    try {
      raw = await _modelName();
    } catch (_) {
      throw const AiException(AiErrorCode.noModel);
    }
    if (raw == null) {
      throw const AiException(AiErrorCode.noModel);
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !_modelIdPattern.hasMatch(trimmed)) {
      throw const AiException(AiErrorCode.noModel);
    }
    return trimmed;
  }

  Future<String> _executeWithRetry(http.Request Function() buildRequest) async {
    final ownsClient = _httpClient == null;
    final client = _httpClient ?? http.Client();
    try {
      for (var attempt = 0; ; attempt++) {
        try {
          return await _sendAndRead(client, buildRequest());
        } on AiException catch (error) {
          if (!_retryableCodes.contains(error.code) ||
              attempt >= _retryDelays.length) {
            rethrow;
          }
          await _sleep(_retryDelays[attempt]);
        }
      }
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  Future<String> _sendAndRead(http.Client client, http.Request request) async {
    final ({int statusCode, String body}) result;
    try {
      result = await (() async {
        final streamed = await client.send(request);
        final bytes = BytesBuilder(copy: false);
        var total = 0;
        await for (final chunk in streamed.stream) {
          total += chunk.length;
          if (total > _maxResponseBytes) {
            throw const AiException(AiErrorCode.malformed);
          }
          bytes.add(chunk);
        }
        // Only an answer we will use must be valid UTF-8; for any other status
        // the status code decides the error, so a garbled body cannot hide it.
        final decoded = utf8.decode(
          bytes.takeBytes(),
          allowMalformed: streamed.statusCode != 200,
        );
        return (statusCode: streamed.statusCode, body: decoded);
      })().timeout(_timeout);
    } on AiException {
      rethrow;
    } on TimeoutException {
      throw const AiException(AiErrorCode.timeout);
    } on SocketException {
      throw const AiException(AiErrorCode.offline);
    } on HandshakeException {
      throw const AiException(AiErrorCode.offline);
    } on http.ClientException {
      throw const AiException(AiErrorCode.offline);
    } on FormatException {
      throw const AiException(AiErrorCode.malformed);
    } catch (_) {
      throw const AiException(AiErrorCode.malformed);
    }

    final status = result.statusCode;
    if (status == 200) {
      return result.body;
    }
    throw AiException(_mapStatus(status, result.body));
  }

  AiErrorCode _mapStatus(int status, String body) {
    // A redirect is never followed (the key would go with it) and never
    // retried.
    if (status >= 300 && status <= 399) {
      return AiErrorCode.malformed;
    }
    switch (status) {
      case 400:
        return _isInvalidKey400(body)
            ? AiErrorCode.unauthorized
            : AiErrorCode.malformed;
      case 401:
      case 403:
        return AiErrorCode.unauthorized;
      case 404:
        return AiErrorCode.noModel;
      case 429:
        return AiErrorCode.quota;
      case 500:
      case 502:
      case 503:
      case 504:
        return AiErrorCode.server;
      default:
        return AiErrorCode.malformed;
    }
  }

  bool _isInvalidKey400(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return false;
      final error = decoded['error'];
      if (error is! Map) return false;
      final message = error['message'];
      if (message is String && message.contains('API_KEY_INVALID')) {
        return true;
      }
      final details = error['details'];
      if (details is List) {
        for (final item in details) {
          if (item is Map) {
            final reason = item['reason'];
            if (reason is String && reason.contains('API_KEY_INVALID')) {
              return true;
            }
          }
        }
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  Map<String, Object?> _parseGenerateJsonResponse(String body) {
    final Object? root;
    try {
      root = jsonDecode(body);
    } catch (_) {
      throw const AiException(AiErrorCode.malformed);
    }
    if (root is! Map) {
      throw const AiException(AiErrorCode.malformed);
    }

    final promptFeedback = root['promptFeedback'];
    if (promptFeedback is Map && promptFeedback['blockReason'] != null) {
      throw const AiException(AiErrorCode.refused);
    }

    final candidates = root['candidates'];
    if (candidates == null) {
      throw const AiException(AiErrorCode.refused);
    }
    if (candidates is! List) {
      throw const AiException(AiErrorCode.malformed);
    }
    if (candidates.isEmpty) {
      throw const AiException(AiErrorCode.refused);
    }

    final first = candidates[0];
    if (first is! Map) {
      throw const AiException(AiErrorCode.malformed);
    }

    final finishReason = first['finishReason'];
    if (finishReason is String) {
      if (_refusingFinishReasons.contains(finishReason)) {
        throw const AiException(AiErrorCode.refused);
      }
      if (finishReason == 'MAX_TOKENS') {
        throw const AiException(AiErrorCode.malformed);
      }
    }

    final content = first['content'];
    if (content is! Map) {
      throw const AiException(AiErrorCode.malformed);
    }
    final parts = content['parts'];
    if (parts is! List) {
      throw const AiException(AiErrorCode.malformed);
    }

    final textBuffer = StringBuffer();
    for (final part in parts) {
      if (part is Map) {
        final text = part['text'];
        if (text is String) {
          textBuffer.write(text);
        }
      }
    }

    final text = textBuffer.toString();
    if (text.trim().isEmpty) {
      throw const AiException(AiErrorCode.malformed);
    }

    final Object? parsed;
    try {
      parsed = jsonDecode(text);
    } catch (_) {
      throw const AiException(AiErrorCode.malformed);
    }
    if (parsed is! Map) {
      throw const AiException(AiErrorCode.malformed);
    }
    return Map<String, Object?>.from(parsed);
  }

  List<String> _parseListModelsResponse(String body) {
    final Object? root;
    try {
      root = jsonDecode(body);
    } catch (_) {
      throw const AiException(AiErrorCode.malformed);
    }
    if (root is! Map) {
      throw const AiException(AiErrorCode.malformed);
    }

    final models = root['models'];
    if (models is! List) {
      throw const AiException(AiErrorCode.malformed);
    }

    const prefix = 'models/';
    final result = <String>[];
    for (final item in models) {
      if (item is! Map) {
        throw const AiException(AiErrorCode.malformed);
      }
      final name = item['name'];
      if (name is! String || name.isEmpty) {
        throw const AiException(AiErrorCode.malformed);
      }
      final id = name.startsWith(prefix) ? name.substring(prefix.length) : name;
      if (id.isEmpty) {
        throw const AiException(AiErrorCode.malformed);
      }
      final methods = item['supportedGenerationMethods'];
      if (methods == null) {
        continue;
      }
      if (methods is! List) {
        throw const AiException(AiErrorCode.malformed);
      }
      if (!methods.contains('generateContent')) {
        continue;
      }
      result.add(id);
    }
    result.sort();
    return result;
  }
}
