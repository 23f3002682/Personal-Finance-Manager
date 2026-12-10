import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';

/// Recorded `generateJson` invocation captured by [FakeAiClient].
typedef RecordedAiCall = ({
  AiPrompt prompt,
  String systemInstruction,
  String body,
  Map<String, Object?> responseSchema,
});

/// Deterministic queue-backed [AiClient] for unit and widget tests.
final class FakeAiClient implements AiClient {
  /// Creates a fake client preloaded with optional [jsonResults] (`Map` or
  /// [AiException]) and [modelResults] (`List<String>` or [AiException]).
  FakeAiClient({List<Object>? jsonResults, List<Object>? modelResults}) {
    if (jsonResults != null) _jsonQueue.addAll(jsonResults);
    if (modelResults != null) _modelsQueue.addAll(modelResults);
  }

  final List<Object> _jsonQueue = [];
  final List<Object> _modelsQueue = [];

  /// Every `generateJson` call received in invocation order.
  final List<RecordedAiCall> calls = [];

  /// Number of `listModels` calls received.
  int listModelsCallCount = 0;

  /// Enqueues a JSON map response for the next `generateJson` call.
  void enqueueJson(Map<String, Object?> response) => _jsonQueue.add(response);

  /// Enqueues an [AiException] for the next `generateJson` call.
  void enqueueJsonError(AiException error) => _jsonQueue.add(error);

  /// Enqueues a model list for the next `listModels` call.
  void enqueueModels(List<String> models) => _modelsQueue.add(models);

  /// Enqueues an [AiException] for the next `listModels` call.
  void enqueueModelsError(AiException error) => _modelsQueue.add(error);

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    calls.add((
      prompt: prompt,
      systemInstruction: prompt.systemInstruction,
      body: payload.body,
      responseSchema: prompt.responseSchema,
    ));
    if (_jsonQueue.isEmpty) {
      throw StateError('FakeAiClient JSON queue is empty.');
    }
    final next = _jsonQueue.removeAt(0);
    if (next is AiException) {
      throw next;
    }
    if (next is Map<String, Object?>) {
      return next;
    }
    throw StateError('Unexpected item in FakeAiClient JSON queue.');
  }

  @override
  Future<List<String>> listModels() async {
    listModelsCallCount++;
    if (_modelsQueue.isEmpty) {
      throw StateError('FakeAiClient models queue is empty.');
    }
    final next = _modelsQueue.removeAt(0);
    if (next is AiException) {
      throw next;
    }
    if (next is List<String>) {
      return next;
    }
    throw StateError('Unexpected item in FakeAiClient models queue.');
  }
}
