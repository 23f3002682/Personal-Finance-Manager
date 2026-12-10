import '../../rules/domain/payee.dart';

export '../../rules/domain/payee.dart' show normalizePayee;

enum CategoryRuleTier { user, exactPayee, pattern, keyword }

final class CategorizationRule {
  const CategorizationRule({
    required this.id,
    required this.categoryId,
    required this.value,
    this.tier = CategoryRuleTier.user,
    this.match = 'contains',
    this.priority = 0,
    this.enabled = true,
  });

  final String id, categoryId, value;
  final CategoryRuleTier tier;

  /// Literal 'contains' or normalized payee 'exact' ('payee' is an alias).
  /// The exactPayee tier always requires equality, even with the default mode.
  /// Unknown modes, including regex, are ignored rather than executed.
  final String match;
  final int priority;
  final bool enabled;
}

final class CategorySuggestion {
  const CategorySuggestion({
    this.categoryId,
    required this.explanation,
    required this.normalizedPayee,
    this.ruleId,
  });

  final String? categoryId;
  final String explanation, normalizedPayee;
  final String? ruleId;
}

/// Pure, deterministic suggestions; this never infers a transaction kind.
CategorySuggestion suggestCategory(
  String narration,
  List<CategorizationRule> rules,
) {
  final payee = normalizePayee(narration);
  final ordered =
      rules
          .where(
            (rule) =>
                rule.enabled &&
                rule.id.trim().isNotEmpty &&
                rule.categoryId.trim().isNotEmpty &&
                rule.value.trim().isNotEmpty &&
                const ['contains', 'exact', 'payee'].contains(rule.match),
          )
          .toList()
        ..sort((a, b) {
          final tier = a.tier.index.compareTo(b.tier.index);
          if (tier != 0) return tier;
          final priority = b.priority.compareTo(a.priority);
          if (priority != 0) return priority;
          final id = a.id.compareTo(b.id);
          if (id != 0) return id;
          // Deterministic even if a malformed rule set reuses an ID.
          final category = a.categoryId.compareTo(b.categoryId);
          if (category != 0) return category;
          final value = a.value.compareTo(b.value);
          return value != 0 ? value : a.match.compareTo(b.match);
        });
  for (final rule in ordered) {
    final exact =
        rule.tier == CategoryRuleTier.exactPayee || rule.match != 'contains';
    final value = exact ? normalizePayee(rule.value) : foldText(rule.value);
    if (value.isEmpty || payee.isEmpty) continue;
    if (exact ? payee == value : payee.contains(value)) {
      return CategorySuggestion(
        categoryId: rule.categoryId,
        explanation:
            'Matched ${rule.tier.name} rule "${rule.id}" by '
            '${exact ? 'exact payee' : 'literal contains'}.',
        normalizedPayee: payee,
        ruleId: rule.id,
      );
    }
  }
  return CategorySuggestion(
    explanation: 'No enabled literal category rule matched.',
    normalizedPayee: payee,
  );
}

/// Small reviewable samples, not a bank/merchant catalogue. IDs refer to the
/// existing defaultCategories; these rules are never implicitly applied.
const defaultImportRules = <CategorizationRule>[
  CategorizationRule(
    id: 'default.food.swiggy',
    categoryId: 'food',
    value: 'swiggy',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.food.zomato',
    categoryId: 'food',
    value: 'zomato',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.groceries.bigbasket',
    categoryId: 'groceries',
    value: 'bigbasket',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.groceries.blinkit',
    categoryId: 'groceries',
    value: 'blinkit',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.transport.uber',
    categoryId: 'transport',
    value: 'uber',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.transport.ola',
    categoryId: 'transport',
    value: 'ola',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.health.apollo',
    categoryId: 'health',
    value: 'apollo pharmacy',
    tier: CategoryRuleTier.exactPayee,
  ),
  CategorizationRule(
    id: 'default.travel.irctc',
    categoryId: 'travel',
    value: 'irctc',
    tier: CategoryRuleTier.exactPayee,
  ),
];
