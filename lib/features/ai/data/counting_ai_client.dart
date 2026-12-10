import '../domain/ai_client.dart';
import '../domain/ai_prompts.dart';

/// Counts every generate call before passing it to [inner] (G-01 call count).
final class CountingAiClient implements AiClient {
  /// Wraps [inner]; [onGenerate] runs before each `generateJson`.
  CountingAiClient(this.inner, {required Future<void> Function() onGenerate})
    : _onGenerate = onGenerate;

  /// The client that actually sends requests.
  final AiClient inner;

  final Future<void> Function() _onGenerate;

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    // Count first: a failed count stops the call (fail closed), and an
    // attempt that ends in an AiException has still been counted.
    await _onGenerate();
    return inner.generateJson(prompt: prompt, payload: payload);
  }

  @override
  Future<List<String>> listModels() => inner.listModels();
}
