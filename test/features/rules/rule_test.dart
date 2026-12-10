import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RuleCondition validation', () {
    test('accepts text conditions at 3 non-space chars and 80 chars', () {
      expect(PayeeEquals('abc').text, 'abc');
      expect(PayeeEquals('  a \t b  c ').text, '  a \t b  c ');
      expect(NarrationContains('a' * 80).text, 'a' * 80);
      expect(NarrationStartsWith('  ${'x' * 80}  ').text, '  ${'x' * 80}  ');
      expect(NarrationHasWords(['abc', 'x' * 80]).words.length, 2);
    });

    test('refuses text under 3 non-space chars or over 80 chars', () {
      for (final bad in ['', '  ', 'ab', 'a b', 'a' * 81]) {
        expect(() => PayeeEquals(bad), throwsArgumentError);
        expect(() => NarrationContains(bad), throwsArgumentError);
        expect(() => NarrationStartsWith(bad), throwsArgumentError);
        expect(() => NarrationHasWords([bad]), throwsArgumentError);
      }
    });

    test('refuses narrationHasWords with 0 or 9 words', () {
      expect(() => NarrationHasWords([]), throwsArgumentError);
      expect(
        () => NarrationHasWords([for (var i = 0; i < 9; i++) 'word$i']),
        throwsArgumentError,
      );
      expect(
        NarrationHasWords([for (var i = 0; i < 8; i++) 'word$i']).words.length,
        8,
      );
    });

    test('refuses accountIn with 0, 21, or blank ids', () {
      expect(() => AccountIn([]), throwsArgumentError);
      expect(() => AccountIn(['  ']), throwsArgumentError);
      expect(
        () => AccountIn([for (var i = 0; i < 21; i++) 'acc_$i']),
        throwsArgumentError,
      );
      expect(
        AccountIn([for (var i = 0; i < 20; i++) 'acc_$i']).accountIds.length,
        20,
      );
    });

    test('validates amountBetween bounds', () {
      expect(() => AmountBetween(), throwsArgumentError);
      expect(() => AmountBetween(min: Money.zero), throwsArgumentError);
      expect(() => AmountBetween(min: const Money(-1)), throwsArgumentError);
      expect(() => AmountBetween(max: Money.zero), throwsArgumentError);
      expect(() => AmountBetween(max: const Money(-5)), throwsArgumentError);
      expect(
        () => AmountBetween(min: const Money(500), max: const Money(499)),
        throwsArgumentError,
      );
      final equal = AmountBetween(min: const Money(500), max: const Money(500));
      expect(equal.min, const Money(500));
      expect(equal.max, const Money(500));
    });

    test('validates dayOfMonthBetween bounds', () {
      expect(() => DayOfMonthBetween(0, 5), throwsArgumentError);
      expect(() => DayOfMonthBetween(32, 5), throwsArgumentError);
      expect(() => DayOfMonthBetween(5, 0), throwsArgumentError);
      expect(() => DayOfMonthBetween(5, 32), throwsArgumentError);
      final wrap = DayOfMonthBetween(28, 3);
      expect(wrap.from, 28);
      expect(wrap.to, 3);
    });
  });

  group('MovementHint and RuleActions validation', () {
    test('movementHint allows only transfer and cardPayment', () {
      expect(
        MovementHint(kind: TransactionKind.transfer).kind,
        TransactionKind.transfer,
      );
      expect(
        MovementHint(
          kind: TransactionKind.cardPayment,
          counterAccountId: 'card_1',
        ).counterAccountId,
        'card_1',
      );
      expect(
        () => MovementHint(kind: TransactionKind.expense),
        throwsArgumentError,
      );
      expect(
        () => MovementHint(
          kind: TransactionKind.transfer,
          counterAccountId: '  ',
        ),
        throwsArgumentError,
      );
    });

    test('RuleActions enforces required fields and mutual exclusions', () {
      expect(() => RuleActions(), throwsArgumentError);
      expect(
        () => RuleActions(kind: TransactionKind.transfer),
        throwsArgumentError,
      );
      expect(
        () => RuleActions(kind: TransactionKind.refund),
        throwsArgumentError,
      );
      expect(
        () => RuleActions(kind: TransactionKind.unclassified),
        throwsArgumentError,
      );
      expect(
        () =>
            RuleActions(kind: TransactionKind.expense, incomeSourceId: 'inc_1'),
        throwsArgumentError,
      );
      expect(() => RuleActions(incomeSourceId: 'inc_1'), throwsArgumentError);
      expect(
        () => RuleActions(
          kind: TransactionKind.expense,
          movementHint: MovementHint(kind: TransactionKind.transfer),
        ),
        throwsArgumentError,
      );
      expect(
        () => RuleActions(
          categoryId: 'food',
          movementHint: MovementHint(kind: TransactionKind.transfer),
        ),
        throwsArgumentError,
      );
      expect(() => RuleActions(merchant: '   '), throwsArgumentError);
      expect(() => RuleActions(merchant: 'm' * 81), throwsArgumentError);
      expect(() => RuleActions(categoryId: '  '), throwsArgumentError);

      final hintWithMerchant = RuleActions(
        merchant: 'HDFC Card',
        movementHint: MovementHint(
          kind: TransactionKind.cardPayment,
          counterAccountId: 'card_1',
        ),
      );
      expect(hintWithMerchant.merchant, 'HDFC Card');
      expect(hintWithMerchant.movementHint?.kind, TransactionKind.cardPayment);
    });
  });

  group('Rule validation and conditionKey', () {
    final validActions = RuleActions(
      kind: TransactionKind.expense,
      categoryId: 'food',
    );

    test('refuses invalid id, name, priority, and condition counts/types', () {
      expect(
        () => Rule(
          id: ' ',
          name: 'Swiggy',
          source: RuleSource.manual,
          conditions: [PayeeEquals('swiggy')],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: '  ',
          source: RuleSource.manual,
          conditions: [PayeeEquals('swiggy')],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: 'n' * 81,
          source: RuleSource.manual,
          conditions: [PayeeEquals('swiggy')],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: 'Swiggy',
          source: RuleSource.manual,
          priority: -1001,
          conditions: [PayeeEquals('swiggy')],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: 'Swiggy',
          source: RuleSource.manual,
          priority: 1001,
          conditions: [PayeeEquals('swiggy')],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: 'Empty',
          source: RuleSource.manual,
          conditions: [],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: 'Duplicate amount',
          source: RuleSource.manual,
          conditions: [
            PayeeEquals('swiggy'),
            AmountBetween(min: const Money(100)),
            AmountBetween(max: const Money(500)),
          ],
          actions: validActions,
        ),
        throwsArgumentError,
      );
      expect(
        () => Rule(
          id: 'r1',
          name: 'Amount only',
          source: RuleSource.manual,
          conditions: [
            AmountBetween(min: const Money(100)),
            const DirectionIs(EntryDirection.debit),
          ],
          actions: validActions,
        ),
        throwsArgumentError,
      );
    });

    test('exceptions never contain user rule text', () {
      const secretText = 'SECRET_MERCHANT_XYZ';
      expect(
        () => PayeeEquals(secretText * 5),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains(secretText)),
          ),
        ),
      );
      expect(
        () => RuleActions(merchant: secretText * 5),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains(secretText)),
          ),
        ),
      );
    });

    test('conditionKey matches across reordering, case, and spacing', () {
      final a = Rule(
        id: 'r1',
        name: 'Rule A',
        source: RuleSource.manual,
        conditions: [
          DayOfMonthBetween(28, 3),
          AmountBetween(min: const Money(100), max: const Money(500)),
          const DirectionIs(EntryDirection.debit),
          AccountIn(['acc_b', 'acc_a']),
          NarrationHasWords(['BETA', 'alpha']),
          NarrationStartsWith('  Pay   Now  '),
          NarrationContains('  Coffee\tShop  '),
          PayeeEquals('UPI/DR/123456789/Swiggy'),
        ],
        actions: validActions,
      );
      final b = Rule(
        id: 'r2',
        name: 'Rule B',
        source: RuleSource.learned,
        conditions: [
          PayeeEquals('SWIGGY'),
          NarrationContains('coffee shop'),
          NarrationStartsWith('pay now'),
          NarrationHasWords(['alpha', 'beta', 'ALPHA']),
          AccountIn(['acc_a', 'acc_b', 'acc_a']),
          const DirectionIs(EntryDirection.debit),
          AmountBetween(min: const Money(100), max: const Money(500)),
          DayOfMonthBetween(28, 3),
        ],
        actions: validActions,
      );
      expect(a.conditionKey, b.conditionKey);

      final different = Rule(
        id: 'r3',
        name: 'Rule C',
        source: RuleSource.manual,
        conditions: [
          PayeeEquals('swiggy'),
          AmountBetween(min: const Money(101), max: const Money(500)),
        ],
        actions: validActions,
      );
      expect(different.conditionKey, isNot(a.conditionKey));

      final delimiterOne = Rule(
        id: 'r4',
        name: 'Delimiter 1',
        source: RuleSource.manual,
        conditions: [NarrationContains('abc|accountIn:x')],
        actions: validActions,
      );
      final delimiterTwo = Rule(
        id: 'r5',
        name: 'Delimiter 2',
        source: RuleSource.manual,
        conditions: [
          NarrationContains('abc'),
          AccountIn(['x']),
        ],
        actions: validActions,
      );
      expect(delimiterOne.conditionKey, isNot(delimiterTwo.conditionKey));
    });
  });
}
