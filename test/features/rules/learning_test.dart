import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/learning.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/domain/rule_engine.dart';
import 'package:flutter_test/flutter_test.dart';

NoProposalReason? _reason(
  String narration, {
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.expense,
}) {
  final result = proposeRule(
    narration: narration,
    direction: direction,
    kind: kind,
  );
  return result is NoProposal ? result.reason : null;
}

RuleProposal _proposal(
  String narration, {
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.expense,
  String? categoryId,
  String? merchant,
  String? incomeSourceId,
}) {
  final result = proposeRule(
    narration: narration,
    direction: direction,
    kind: kind,
    categoryId: categoryId,
    merchant: merchant,
    incomeSourceId: incomeSourceId,
  );
  expect(result, isA<RuleProposal>());
  return result as RuleProposal;
}

void main() {
  group('noPayee', () {
    test('empty narration', () {
      expect(_reason(''), NoProposalReason.noPayee);
    });
    test('whitespace-only narration', () {
      expect(_reason('   \t '), NoProposalReason.noPayee);
    });
  });

  group('tooLong', () {
    test('81 characters is refused', () {
      expect(_reason('a' * 81), NoProposalReason.tooLong);
    });
    test('80 characters passes', () {
      expect(_reason('a' * 80), isNull);
    });
  });

  group('tooShort', () {
    for (final n in ['12', '123456', 'a1']) {
      test('"$n" is refused', () {
        expect(_reason(n), NoProposalReason.tooShort);
      });
    }
    test('abc passes', () {
      expect(_reason('abc'), isNull);
    });
  });

  group('tooBroad', () {
    for (final n in ['neft 123456', 'hdfc bank', 'pos 4521']) {
      test('"$n" is refused', () {
        expect(_reason(n), NoProposalReason.tooBroad);
      });
    }
    test('hdfc mutual fund passes', () {
      expect(_reason('hdfc mutual fund'), isNull);
    });
    test('swiggy passes', () {
      expect(_reason('swiggy'), isNull);
    });
  });

  group('kindNotLearnable', () {
    for (final k in [
      TransactionKind.transfer,
      TransactionKind.cardPayment,
      TransactionKind.refund,
      TransactionKind.unclassified,
    ]) {
      test(k.name, () {
        expect(_reason('swiggy', kind: k), NoProposalReason.kindNotLearnable);
      });
    }
  });

  group('directionMismatch', () {
    test('expense on a credit', () {
      expect(
        _reason('swiggy', direction: EntryDirection.credit),
        NoProposalReason.directionMismatch,
      );
    });
    test('income on a debit', () {
      expect(
        _reason('acme corp', kind: TransactionKind.income),
        NoProposalReason.directionMismatch,
      );
    });
    test('investment on a credit', () {
      expect(
        _reason(
          'zerodha',
          kind: TransactionKind.investment,
          direction: EntryDirection.credit,
        ),
        NoProposalReason.directionMismatch,
      );
    });
  });

  group('check order', () {
    test('breadth is checked before kind', () {
      expect(
        _reason('hdfc bank', kind: TransactionKind.transfer),
        NoProposalReason.tooBroad,
      );
    });
    test('kind is checked before direction', () {
      expect(
        _reason(
          'swiggy',
          kind: TransactionKind.transfer,
          direction: EntryDirection.credit,
        ),
        NoProposalReason.kindNotLearnable,
      );
    });
  });

  group('proposal', () {
    test('conditions, key and an applicable Rule', () {
      const narration = 'UPI/DR/123456789012/Swiggy';
      final p = _proposal(
        narration,
        categoryId: 'cat-food',
        merchant: 'Swiggy',
      );
      expect(p.payeeKey, 'swiggy');
      expect(p.payeeKey, normalizePayee(narration));
      expect(p.conditions, [
        PayeeEquals('swiggy'),
        const DirectionIs(EntryDirection.debit),
      ]);
      expect(
        () => p.conditions.add(PayeeEquals('other')),
        throwsUnsupportedError,
      );

      final rule = Rule(
        id: 'r1',
        name: p.suggestedName,
        source: RuleSource.learned,
        conditions: p.conditions,
        actions: p.actions,
      );
      final outcome = applyRules(
        [rule],
        RuleRow(
          date: LocalDate(2026, 4, 1),
          amount: const Money(10000),
          direction: EntryDirection.debit,
          accountId: 'acc',
          accountType: AccountType.bank,
          narration: narration,
        ),
        const RuleContext(
          categories: {'cat-food': (type: 'expense', archived: false)},
        ),
      );
      expect(outcome.ruleId, 'r1');
      expect(outcome.kind, TransactionKind.expense);
      expect(outcome.categoryId, 'cat-food');
      expect(outcome.merchant, 'Swiggy');
    });
  });

  group('actions', () {
    test('expense with a category', () {
      final p = _proposal('swiggy', categoryId: 'c1');
      expect(
        p.actions,
        RuleActions(kind: TransactionKind.expense, categoryId: 'c1'),
      );
    });
    test('income with category and income source', () {
      final p = _proposal(
        'acme corp',
        kind: TransactionKind.income,
        direction: EntryDirection.credit,
        categoryId: 'c2',
        incomeSourceId: 's1',
      );
      expect(
        p.actions,
        RuleActions(
          kind: TransactionKind.income,
          categoryId: 'c2',
          incomeSourceId: 's1',
        ),
      );
    });
    test('investment drops a category', () {
      final p = _proposal(
        'zerodha',
        kind: TransactionKind.investment,
        categoryId: 'c1',
      );
      expect(p.actions.categoryId, isNull);
      expect(p.actions.kind, TransactionKind.investment);
    });
    test('incomeSourceId with an expense is dropped', () {
      final p = _proposal('swiggy', incomeSourceId: 's1');
      expect(p.actions.incomeSourceId, isNull);
    });
    test('blank merchant is dropped', () {
      expect(_proposal('swiggy', merchant: '   ').actions.merchant, isNull);
    });
    test('81-character merchant is dropped', () {
      expect(_proposal('swiggy', merchant: 'm' * 81).actions.merchant, isNull);
    });
    test('80-character merchant is kept', () {
      expect(
        _proposal('swiggy', merchant: 'm' * 80).actions.merchant,
        'm' * 80,
      );
    });
    test('merchant is trimmed', () {
      expect(
        _proposal('swiggy', merchant: '  Swiggy  ').actions.merchant,
        'Swiggy',
      );
    });
  });

  group('suggestedName', () {
    test('merchant when given', () {
      expect(
        _proposal('swiggy', merchant: ' Swiggy Ltd ').suggestedName,
        'Swiggy Ltd',
      );
    });
    test('payee key otherwise', () {
      expect(_proposal('UPI/DR/123456789012/Swiggy').suggestedName, 'swiggy');
    });
    test('80-character key gives an 80-character name', () {
      expect(_proposal('a' * 80).suggestedName.length, 80);
    });
    test('dropped merchant falls back to the key', () {
      expect(_proposal('swiggy', merchant: 'm' * 81).suggestedName, 'swiggy');
    });
  });

  group('stop words', () {
    for (final word in learningStopWords) {
      test('"$word" alone is refused', () {
        expect(
          _reason(word),
          anyOf(
            NoProposalReason.tooBroad,
            NoProposalReason.tooShort,
            NoProposalReason.noPayee,
          ),
        );
      });
    }
  });

  group('hostile input', () {
    test('10,000-character narration', () {
      expect(_reason('x' * 10000), isA<NoProposalReason>());
    });
    test('control characters', () {
      expect(
        () => _reason('\u0000\u0001\u0007swiggy\u001f\u0000'),
        returnsNormally,
      );
      expect(_reason('\u0000\u0001\u0002'), isA<NoProposalReason>());
    });
    test('only punctuation', () {
      expect(_reason('!!! --- ///'), NoProposalReason.tooShort);
    });
  });
}
