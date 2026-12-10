/// Riverpod providers wiring optional Gemini AI services without editing `app_services.dart`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/common/id_generator.dart';
import '../core/security/secret_store.dart';
import '../features/ai/data/counting_ai_client.dart';
import '../features/ai/data/gemini_rest_client.dart';
import '../features/ai/domain/ai_client.dart';
import '../features/rules/services/ai_category_suggestion_service.dart';
import 'app_services.dart';

/// Whether a non-blank Gemini API key is stored in [SecretStore] (never exposes the key).
final hasGeminiApiKeyProvider = FutureProvider<bool>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  final key = await services.secrets.read(SecretNames.geminiApiKey);
  return key != null && key.trim().isNotEmpty;
});

/// Provides the active [AiClient] when AI is enabled and a key is stored, else `null`.
final aiClientProvider = FutureProvider<AiClient?>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  final enabled = await services.settings.aiEnabled();
  if (!enabled) return null;
  final key = await services.secrets.read(SecretNames.geminiApiKey);
  if (key == null || key.trim().isEmpty) return null;
  return CountingAiClient(
    GeminiRestClient(
      secrets: services.secrets,
      modelName: services.settings.aiModel,
    ),
    onGenerate: () => services.settings.recordAiCall(services.clock.today()),
  );
});

/// The G-01 AI category suggestion service (D-049).
final aiCategorySuggestionServiceProvider =
    FutureProvider<AiCategorySuggestionService>((ref) async {
      final services = await ref.watch(servicesProvider.future);
      return AiCategorySuggestionService(
        services.database,
        clock: services.clock,
        ids: const UuidGenerator(),
      );
    });

/// AI generate calls sent this calendar month (all AI features).
final aiCallsThisMonthProvider = FutureProvider.autoDispose<int>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  return services.settings.aiCallsThisMonth(services.clock.today());
});
