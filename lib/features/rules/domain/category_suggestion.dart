/// G-01 request builder and strict answer validator for AI category
/// suggestions. Pure: no network, database or saving.
library;

import '../../ai/domain/ai_client.dart';
import '../../ai/domain/ai_prompts.dart';
import '../../ai/domain/masking_service.dart';
import 'business_name.dart';

/// Most merchant lines in one request.
const int maxSuggestionMerchants = 50;

/// Most category lines in one request.
const int maxSuggestionCategories = 150;

/// One unknown debit payee the caller may ask about.
final class SuggestionCandidate {
  /// Creates a candidate for [payeeKey]; [cardSpend] marks credit-card spend.
  const SuggestionCandidate({required this.payeeKey, required this.cardSpend});

  /// The normalised payee key (never sent).
  final String payeeKey;

  /// True when the entry is on a `creditCard` account.
  final bool cardSpend;
}

/// One expense category the model may choose.
final class SuggestionCategory {
  /// Creates a category option with its real [id] and user-visible [name].
  const SuggestionCategory({required this.id, required this.name});

  /// The real category id (never sent).
  final String id;

  /// The user's category name (sent only through the masking gate).
  final String name;
}

/// The exact objects the preview shows and the client receives, plus the
/// local maps the validator needs. Built only by [buildCategorySuggestionRequest].
final class CategorySuggestionRequest {
  CategorySuggestionRequest._({
    required this.payload,
    required Map<String, List<String>> payeeKeysByMerchantId,
    required Map<String, String> categoryIdByLocalId,
    required this.skippedPayees,
    required this.skippedCategories,
  }) : payeeKeysByMerchantId = Map.unmodifiable({
         for (final entry in payeeKeysByMerchantId.entries)
           entry.key: List<String>.unmodifiable(entry.value),
       }),
       categoryIdByLocalId = Map.unmodifiable(categoryIdByLocalId);

  /// Always [AiPrompt.categorySuggestionV1].
  final AiPrompt prompt = AiPrompt.categorySuggestionV1;

  /// Exactly what is sent and what the preview shows.
  final AiPayload payload;

  /// Local merchant id (`m1`, …) to the payee keys it stands for.
  final Map<String, List<String>> payeeKeysByMerchantId;

  /// Local category id (`c1`, …) to the real category id.
  final Map<String, String> categoryIdByLocalId;

  /// Candidates not sent (no business evidence, gate failed, or over the cap).
  final int skippedPayees;

  /// Categories not sent (gate failed or over the cap).
  final int skippedCategories;
}

/// Builds one batched request, or `null` when no merchant or no category can be sent.
CategorySuggestionRequest? buildCategorySuggestionRequest(
  List<SuggestionCandidate> candidates,
  List<SuggestionCategory> categories,
) {
  final keys = <String>{};
  for (final candidate in candidates) {
    if (!keys.add(candidate.payeeKey)) {
      throw ArgumentError('Duplicate payee key.');
    }
  }
  final categoryIds = <String>{};
  for (final category in categories) {
    if (!categoryIds.add(category.id)) {
      throw ArgumentError('Duplicate category id.');
    }
  }

  var skippedPayees = 0;
  final merchantLines = <(String, MaskedText)>[];
  final merchantIdByName = <String, String>{};
  final payeeKeysByMerchantId = <String, List<String>>{};
  for (final candidate in candidates) {
    final masked = businessNameFor(
      candidate.payeeKey,
      cardSpend: candidate.cardSpend,
    );
    if (masked == null) {
      skippedPayees++;
      continue;
    }
    final existing = merchantIdByName[masked.value];
    if (existing != null) {
      payeeKeysByMerchantId[existing]!.add(candidate.payeeKey);
      continue;
    }
    if (merchantLines.length >= maxSuggestionMerchants) {
      skippedPayees++;
      continue;
    }
    final id = 'm${merchantLines.length + 1}';
    merchantLines.add((id, masked));
    merchantIdByName[masked.value] = id;
    payeeKeysByMerchantId[id] = [candidate.payeeKey];
  }

  var skippedCategories = 0;
  final categoryLines = <(String, MaskedText)>[];
  final categoryIdByLocalId = <String, String>{};
  for (final category in categories) {
    final masked = MaskingService.categoryName(category.name);
    if (masked == null || categoryLines.length >= maxSuggestionCategories) {
      skippedCategories++;
      continue;
    }
    final id = 'c${categoryLines.length + 1}';
    categoryLines.add((id, masked));
    categoryIdByLocalId[id] = category.id;
  }

  if (merchantLines.isEmpty || categoryLines.isEmpty) return null;

  return CategorySuggestionRequest._(
    payload: AiPayload.idLines([...categoryLines, ...merchantLines]),
    payeeKeysByMerchantId: payeeKeysByMerchantId,
    categoryIdByLocalId: categoryIdByLocalId,
    skippedPayees: skippedPayees,
    skippedCategories: skippedCategories,
  );
}

/// One suggestion for the user to confirm. Nothing is saved.
final class CategorySuggestion {
  /// Suggests [categoryId] for [payeeKey].
  const CategorySuggestion({required this.payeeKey, required this.categoryId});

  /// The payee key this suggestion is for.
  final String payeeKey;

  /// A real category id from the request's categories.
  final String categoryId;

  @override
  bool operator ==(Object other) =>
      other is CategorySuggestion &&
      other.payeeKey == payeeKey &&
      other.categoryId == categoryId;

  @override
  int get hashCode => Object.hash(payeeKey, categoryId);
}

/// Why a whole AI answer was rejected.
enum CategorySuggestionRejection {
  schema,
  unknownMerchant,
  unknownCategory,
  duplicateMerchant,
}

/// Outcome of [validateCategorySuggestions].
sealed class CategorySuggestionResult {
  const CategorySuggestionResult();
}

/// The answer passed every check; [suggestions] are ready to show.
final class CategorySuggestionsAccepted extends CategorySuggestionResult {
  /// Stores [suggestions] as an unmodifiable list.
  CategorySuggestionsAccepted(List<CategorySuggestion> suggestions)
    : suggestions = List<CategorySuggestion>.unmodifiable(suggestions);

  /// Suggestions in ascending merchant number, then payee-key list order.
  final List<CategorySuggestion> suggestions;
}

/// The whole answer was rejected for [reason]; nothing from it is used.
final class CategorySuggestionsRejected extends CategorySuggestionResult {
  /// Rejects the answer for [reason].
  const CategorySuggestionsRejected(this.reason);

  /// The first check that failed.
  final CategorySuggestionRejection reason;
}

/// Validates [answer] strictly against [request]; never throws.
CategorySuggestionResult validateCategorySuggestions(
  Map<String, Object?> answer,
  CategorySuggestionRequest request,
) {
  const schema = CategorySuggestionsRejected(
    CategorySuggestionRejection.schema,
  );
  final merchants = request.payeeKeysByMerchantId;
  if (answer.length != 1 || !answer.containsKey('suggestions')) return schema;
  final items = answer['suggestions'];
  if (items is! List<Object?> || items.length > merchants.length) {
    return schema;
  }

  final chosen = <String, String>{};
  for (final item in items) {
    if (item is! Map<Object?, Object?> ||
        item.length != 2 ||
        !item.containsKey('merchantId') ||
        !item.containsKey('categoryId')) {
      return schema;
    }
    final merchantId = item['merchantId'];
    final categoryId = item['categoryId'];
    if (merchantId is! String || categoryId is! String) return schema;
    if (!merchants.containsKey(merchantId)) {
      return const CategorySuggestionsRejected(
        CategorySuggestionRejection.unknownMerchant,
      );
    }
    final realCategoryId = request.categoryIdByLocalId[categoryId];
    if (realCategoryId == null) {
      return const CategorySuggestionsRejected(
        CategorySuggestionRejection.unknownCategory,
      );
    }
    if (chosen.containsKey(merchantId)) {
      return const CategorySuggestionsRejected(
        CategorySuggestionRejection.duplicateMerchant,
      );
    }
    chosen[merchantId] = realCategoryId;
  }

  // Merchant ids are exactly m1…mN, so walking the numbers gives ascending
  // merchant order whatever order the answer used.
  final suggestions = <CategorySuggestion>[];
  for (var n = 1; n <= merchants.length; n++) {
    final merchantId = 'm$n';
    final categoryId = chosen[merchantId];
    if (categoryId == null) continue;
    for (final payeeKey in merchants[merchantId]!) {
      suggestions.add(
        CategorySuggestion(payeeKey: payeeKey, categoryId: categoryId),
      );
    }
  }
  return CategorySuggestionsAccepted(suggestions);
}
