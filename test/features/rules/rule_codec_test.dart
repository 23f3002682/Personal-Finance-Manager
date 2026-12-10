import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/domain/rule_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('rule_codec round-trip', () {
    test('round-trips every condition and income actions', () {
      final conditions = <RuleCondition>[
        PayeeEquals('swiggy'),
        NarrationContains('food order'),
        NarrationStartsWith('upi/dr'),
        NarrationHasWords(['amazon', 'fresh']),
        AccountIn(['acc_1', 'acc_2']),
        const DirectionIs(EntryDirection.credit),
        AmountBetween(min: const Money(100), max: const Money(50000)),
        DayOfMonthBetween(28, 3),
      ];
      final actions = RuleActions(
        kind: TransactionKind.income,
        categoryId: 'salary',
        merchant: 'Acme Corp',
        incomeSourceId: 'src_acme',
      );

      final encodedCond = encodeConditions(conditions);
      expect(encodedCond['version'], 1);
      expect(decodeConditions(encodedCond), conditions);

      final encodedAct = encodeActions(actions);
      expect(encodedAct['version'], 1);
      expect(encodedAct.containsKey('movementHint'), isFalse);
      expect(decodeActions(encodedAct), actions);
    });

    test('round-trips movementHint actions and partial amount bounds', () {
      final conditions = <RuleCondition>[
        PayeeEquals('hdfc card'),
        AmountBetween(min: const Money(1000)),
      ];
      final encodedMin = encodeConditions(conditions);
      final minItem = (encodedMin['all']! as List<Object?>)[1]! as Map;
      expect(minItem.containsKey('maxPaise'), isFalse);
      expect(decodeConditions(encodedMin), conditions);

      final maxOnly = <RuleCondition>[
        NarrationContains('fee'),
        AmountBetween(max: const Money(999)),
      ];
      final encodedMax = encodeConditions(maxOnly);
      final maxItem = (encodedMax['all']! as List<Object?>)[1]! as Map;
      expect(maxItem.containsKey('minPaise'), isFalse);
      expect(decodeConditions(encodedMax), maxOnly);

      final hintActions = RuleActions(
        merchant: 'HDFC Millennia',
        movementHint: MovementHint(
          kind: TransactionKind.cardPayment,
          counterAccountId: 'card_1',
        ),
      );
      final encodedHint = encodeActions(hintActions);
      expect(encodedHint.containsKey('kind'), isFalse);
      expect(encodedHint.containsKey('categoryId'), isFalse);
      expect(encodedHint.containsKey('incomeSourceId'), isFalse);
      expect(decodeActions(encodedHint), hintActions);

      final hintNoCounter = RuleActions(
        movementHint: MovementHint(kind: TransactionKind.transfer),
      );
      final encodedNoCounter = encodeActions(hintNoCounter);
      final hintMap = encodedNoCounter['movementHint']! as Map;
      expect(hintMap.containsKey('counterAccountId'), isFalse);
      expect(decodeActions(encodedNoCounter), hintNoCounter);
    });
  });

  group('rule_codec strict rejections', () {
    void expectCode(void Function() fn, String code) {
      expect(
        fn,
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message', code),
        ),
      );
    }

    test('rejects unknown or invalid version with rule_version', () {
      expectCode(
        () => decodeConditions({'version': 2, 'all': []}),
        'rule_version',
      );
      expectCode(() => decodeConditions({'all': []}), 'rule_version');
      expectCode(
        () => decodeActions({'version': 2, 'merchant': 'Swiggy'}),
        'rule_version',
      );
      expectCode(
        () => decodeActions({'version': '1', 'merchant': 'Swiggy'}),
        'rule_version',
      );
    });

    test('rejects extra keys with rule_unknown_key', () {
      expectCode(
        () => decodeConditions({
          'version': 1,
          'all': [
            {'type': 'payeeEquals', 'text': 'swiggy'},
          ],
          'extra': true,
        }),
        'rule_unknown_key',
      );
      expectCode(
        () => decodeConditions({
          'version': 1,
          'all': [
            {'type': 'payeeEquals', 'text': 'swiggy', 'caseSensitive': true},
          ],
        }),
        'rule_unknown_key',
      );
      expectCode(
        () => decodeActions({'version': 1, 'merchant': 'Swiggy', 'extra': 123}),
        'rule_unknown_key',
      );
      expectCode(
        () => decodeActions({
          'version': 1,
          'movementHint': {'kind': 'transfer', 'unknown': 'nope'},
        }),
        'rule_unknown_key',
      );
    });

    test('rejects unknown condition type with rule_unknown_condition', () {
      expectCode(
        () => decodeConditions({
          'version': 1,
          'all': [
            {'type': 'regex', 'pattern': '.*'},
          ],
        }),
        'rule_unknown_condition',
      );
    });

    test(
      'rejects wrong types and invalid constructor values with rule_bad_value',
      () {
        expectCode(
          () => decodeConditions({'version': 1, 'all': 'not-a-list'}),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [123],
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [
              {'type': 'payeeEquals', 'text': 42},
            ],
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [
              {'type': 'payeeEquals', 'text': 'ab'},
            ],
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [
              {'type': 'direction', 'direction': 'sideways'},
            ],
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [
              {'type': 'payeeEquals', 'text': 'swiggy'},
              {'type': 'amountBetween', 'minPaise': 500, 'maxPaise': 100},
            ],
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [
              {'type': 'payeeEquals', 'text': 'swiggy'},
              {'type': 'dayOfMonthBetween', 'from': 1, 'to': 32},
            ],
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeConditions({
            'version': 1,
            'all': [
              {'type': 'amountBetween', 'minPaise': 100},
            ],
          }),
          'rule_bad_value',
        );
        expectCode(() => decodeActions({'version': 1}), 'rule_bad_value');
        expectCode(
          () => decodeActions({'version': 1, 'kind': 'transfer'}),
          'rule_bad_value',
        );
        expectCode(
          () => decodeActions({
            'version': 1,
            'kind': 'expense',
            'incomeSourceId': 'src_1',
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeActions({
            'version': 1,
            'kind': 'expense',
            'movementHint': {'kind': 'transfer'},
          }),
          'rule_bad_value',
        );
        expectCode(
          () => decodeActions({
            'version': 1,
            'movementHint': {'kind': 'expense'},
          }),
          'rule_bad_value',
        );
      },
    );
  });
}
