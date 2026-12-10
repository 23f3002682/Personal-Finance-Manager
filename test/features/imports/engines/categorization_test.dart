import 'package:expense_manager/features/imports/domain/categorization.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('conservative payee normalization', () {
    test('normalization never mutates original narration', () {
      const original = 'UPI/DR/123456789012/Shop 42';
      final suggestion = suggestCategory(original, []);
      expect(original, 'UPI/DR/123456789012/Shop 42');
      expect(suggestion.normalizedPayee, 'shop 42');
    });
  });

  group('tier, priority, and ID precedence', () {
    final tierRules = [
      for (final tier in CategoryRuleTier.values)
        CategorizationRule(
          id: tier.name,
          categoryId: tier.name,
          value: 'shop',
          tier: tier,
          priority: tier.index * 100,
        ),
    ];
    for (var index = 0; index < CategoryRuleTier.values.length; index++) {
      final tier = CategoryRuleTier.values[index];
      test('$tier wins over every lower tier regardless of priority', () {
        final rules = tierRules.sublist(index).reversed.toList();
        final result = suggestCategory('UPI/DR/123456789012/SHOP', rules);
        expect(result.categoryId, tier.name);
        expect(result.ruleId, tier.name);
        expect(result.explanation, contains(tier.name));
      });
    }

    test('higher priority wins within one tier', () {
      final result = suggestCategory('shop', [
        _rule('a', priority: -10),
        _rule('z', priority: 10),
      ]);
      expect(result.ruleId, 'z');
    });

    test('stable lexical ID breaks ties, independent of rule input order', () {
      final rules = [_rule('z'), _rule('b'), _rule('a')];
      final result = suggestCategory('shop', rules);
      final reversed = suggestCategory('shop', rules.reversed.toList());
      expect(result.ruleId, 'a');
      expect(reversed.ruleId, result.ruleId);
      expect(reversed.explanation, result.explanation);
      expect(rules.map((rule) => rule.id), ['z', 'b', 'a']);
    });

    test('only matching rules participate in precedence', () {
      final result = suggestCategory('shop', [
        _rule('user-miss', value: 'unknown'),
        _rule('disabled', enabled: false),
        _rule('pattern', tier: CategoryRuleTier.pattern),
        _rule('keyword', tier: CategoryRuleTier.keyword),
      ]);
      expect(result.ruleId, 'pattern');
    });

    test(
      'exactPayee tier requires equality even with default contains mode',
      () {
        final rules = [_rule('exact', tier: CategoryRuleTier.exactPayee)];
        expect(suggestCategory('shop', rules).ruleId, 'exact');
        expect(suggestCategory('shop 42', rules).categoryId, isNull);
      },
    );

    for (final match in ['exact', 'payee']) {
      test('user $match mode is a normalized exact payee mapping', () {
        final rules = [_rule('exact', value: 'UPI/DR/Shop 42', match: match)];
        expect(suggestCategory('SHOP 42', rules).ruleId, 'exact');
        expect(suggestCategory('SHOP 420', rules).categoryId, isNull);
      });
    }

    test('contains is case-folded literal matching, never regex', () {
      final rules = [_rule('literal', value: 'shop.*')];
      expect(suggestCategory('Shop.* 42', rules).ruleId, 'literal');
      expect(suggestCategory('Shop 42', rules).ruleId, isNull);
      expect(
        suggestCategory('shop', [
          _rule('regex', value: '.*', match: 'regex'),
        ]).categoryId,
        isNull,
      );
    });

    test('blank, disabled, unknown-mode rules and empty payees fail safe', () {
      final rules = [
        _rule('blank', value: '  '),
        _rule('disabled', enabled: false),
        _rule('unknown', match: 'prefix'),
        const CategorizationRule(id: '', categoryId: 'food', value: 'shop'),
        const CategorizationRule(
          id: 'no-category',
          categoryId: '',
          value: 'shop',
        ),
      ];
      final result = suggestCategory('shop', rules);
      expect(result.categoryId, isNull);
      expect(result.ruleId, isNull);
      expect(result.explanation, 'No enabled literal category rule matched.');
      expect(suggestCategory('', [_rule('some')]).categoryId, isNull);
    });

    test(
      'default samples use existing category IDs and do not guess broadly',
      () {
        const categoryIds = {
          'food',
          'groceries',
          'transport',
          'housing',
          'utilities',
          'shopping',
          'health',
          'travel',
          'entertainment',
          'education',
          'other',
        };
        expect(
          defaultImportRules.map((rule) => rule.id).toSet().length,
          defaultImportRules.length,
        );
        for (final rule in defaultImportRules) {
          expect(categoryIds, contains(rule.categoryId));
        }
        expect(
          suggestCategory(
            'UPI/DR/123456789012/Swiggy',
            defaultImportRules,
          ).categoryId,
          'food',
        );
        expect(
          suggestCategory('Blinkit', defaultImportRules).categoryId,
          'groceries',
        );
        expect(
          suggestCategory('Uber', defaultImportRules).categoryId,
          'transport',
        );
        expect(
          suggestCategory(
            'Uber refund from friend',
            defaultImportRules,
          ).categoryId,
          isNull,
        );
        expect(
          suggestCategory('Unknown merchant', defaultImportRules).categoryId,
          isNull,
        );
        // Defaults are explicit input, never injected into the caller's rules.
        expect(suggestCategory('Swiggy', []).categoryId, isNull);
        expect(() => defaultImportRules.clear(), throwsUnsupportedError);
      },
    );

    test('rule defaults support learn-from-correction definitions', () {
      const rule = CategorizationRule(
        id: 'learned',
        categoryId: 'food',
        value: 'Cafe 42',
      );
      expect(rule.tier, CategoryRuleTier.user);
      expect(rule.match, 'contains');
      expect(rule.priority, 0);
      expect(rule.enabled, isTrue);
      final result = suggestCategory('Cafe 42 central', [rule]);
      expect(result.categoryId, 'food');
      expect(
        result.explanation,
        'Matched user rule "learned" by literal contains.',
      );
    });
  });
}

CategorizationRule _rule(
  String id, {
  String value = 'shop',
  CategoryRuleTier tier = CategoryRuleTier.user,
  int priority = 0,
  bool enabled = true,
  String match = 'contains',
}) => CategorizationRule(
  id: id,
  categoryId: id,
  value: value,
  tier: tier,
  priority: priority,
  enabled: enabled,
  match: match,
);
