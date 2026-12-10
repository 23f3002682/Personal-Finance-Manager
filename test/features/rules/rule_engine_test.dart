import 'dart:math';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/domain/rule_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final defaultContext = RuleContext(
    categories: {
      'food': (type: 'expense', archived: false),
      'groceries': (type: 'expense', archived: false),
      'transport': (type: 'expense', archived: false),
      'health': (type: 'expense', archived: false),
      'travel': (type: 'expense', archived: false),
      'salary': (type: 'income', archived: false),
      'interest': (type: 'income', archived: false),
      'archived_exp': (type: 'expense', archived: true),
      'archived_inc': (type: 'income', archived: true),
    },
    incomeSourceArchived: {'src_salary': false, 'src_archived': true},
    accounts: {
      'bank_1': (type: AccountType.bank, archived: false),
      'cash_1': (type: AccountType.cash, archived: false),
      'wallet_1': (type: AccountType.wallet, archived: false),
      'card_1': (type: AccountType.creditCard, archived: false),
      'loan_1': (type: AccountType.loan, archived: false),
      'archived_acc': (type: AccountType.bank, archived: true),
    },
  );

  RuleRow makeRow({
    LocalDate? date,
    Money amount = const Money(50000),
    EntryDirection direction = EntryDirection.debit,
    String accountId = 'bank_1',
    AccountType accountType = AccountType.bank,
    String narration = 'UPI/DR/123456789012/Swiggy',
  }) => RuleRow(
    date: date ?? LocalDate(2026, 4, 15),
    amount: amount,
    direction: direction,
    accountId: accountId,
    accountType: accountType,
    narration: narration,
  );

  Rule makeRule(
    String id, {
    RuleSource source = RuleSource.manual,
    int priority = 0,
    bool enabled = true,
    List<RuleCondition>? conditions,
    RuleActions? actions,
  }) => Rule(
    id: id,
    name: 'Rule $id',
    source: source,
    priority: priority,
    enabled: enabled,
    conditions: conditions ?? [NarrationContains('shop')],
    actions:
        actions ??
        RuleActions(kind: TransactionKind.expense, categoryId: 'food'),
  );

  group('orderRules total order and determinism', () {
    test('excludes disabled rules', () {
      final ordered = orderRules([
        makeRule('disabled', enabled: false),
        makeRule('enabled'),
      ]);
      expect(ordered.map((r) => r.id), ['enabled']);
    });

    test('orders by source > priority > condition count > id', () {
      final builtinHigh = makeRule(
        'builtin_high',
        source: RuleSource.builtin,
        priority: 999,
        conditions: [
          NarrationContains('shop'),
          const DirectionIs(EntryDirection.debit),
          AmountBetween(min: const Money(100)),
        ],
      );
      final learnedHigh = makeRule(
        'learned_high',
        source: RuleSource.learned,
        priority: 500,
      );
      final manualLowPriority = makeRule(
        'manual_low',
        source: RuleSource.manual,
        priority: -10,
        conditions: [
          NarrationContains('shop'),
          const DirectionIs(EntryDirection.debit),
        ],
      );
      final manualHighOneCond = makeRule(
        'manual_high_1',
        source: RuleSource.manual,
        priority: 10,
        conditions: [NarrationContains('shop')],
      );
      final manualHighTwoCondB = makeRule(
        'manual_b',
        source: RuleSource.manual,
        priority: 10,
        conditions: [
          NarrationContains('shop'),
          const DirectionIs(EntryDirection.debit),
        ],
      );
      final manualHighTwoCondA = makeRule(
        'manual_a',
        source: RuleSource.manual,
        priority: 10,
        conditions: [
          NarrationContains('shop'),
          const DirectionIs(EntryDirection.debit),
        ],
      );

      final ordered = orderRules([
        builtinHigh,
        learnedHigh,
        manualLowPriority,
        manualHighOneCond,
        manualHighTwoCondB,
        manualHighTwoCondA,
      ]);

      expect(ordered.map((r) => r.id), [
        'manual_a',
        'manual_b',
        'manual_high_1',
        'manual_low',
        'learned_high',
        'builtin_high',
      ]);
    });

    test('shuffling input rules with seeded Random never changes outcome', () {
      final rules = [
        makeRule('r_z', priority: 10),
        makeRule(
          'r_a',
          priority: 10,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'groceries',
          ),
        ),
        makeRule(
          'r_b',
          priority: 10,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'transport',
          ),
        ),
        makeRule('r_learned', source: RuleSource.learned, priority: 100),
      ];
      final row = makeRow(narration: 'shop central');
      final baseline = applyRules(orderRules(rules), row, defaultContext);
      expect(baseline.ruleId, 'r_a');
      expect(baseline.categoryId, 'groceries');

      for (final seed in [1, 42, 999]) {
        final shuffled = List<Rule>.of(rules)..shuffle(Random(seed));
        final outcome = applyRules(orderRules(shuffled), row, defaultContext);
        expect(outcome.ruleId, baseline.ruleId);
        expect(outcome.categoryId, baseline.categoryId);
        expect(outcome.inapplicableRuleIds, baseline.inapplicableRuleIds);
      }
    });
  });

  group('condition matching and boundaries', () {
    test('amountBetween boundaries: both bounds, min-only, max-only', () {
      final bounded = orderRules([
        makeRule(
          'bounded',
          conditions: [
            NarrationContains('shop'),
            AmountBetween(min: const Money(1000), max: const Money(2000)),
          ],
        ),
      ]);
      expect(
        applyRules(
          bounded,
          makeRow(narration: 'shop', amount: const Money(999)),
          defaultContext,
        ).ruleId,
        isNull,
      );
      expect(
        applyRules(
          bounded,
          makeRow(narration: 'shop', amount: const Money(1000)),
          defaultContext,
        ).ruleId,
        'bounded',
      );
      expect(
        applyRules(
          bounded,
          makeRow(narration: 'shop', amount: const Money(2000)),
          defaultContext,
        ).ruleId,
        'bounded',
      );
      expect(
        applyRules(
          bounded,
          makeRow(narration: 'shop', amount: const Money(2001)),
          defaultContext,
        ).ruleId,
        isNull,
      );

      final minOnly = orderRules([
        makeRule(
          'min_only',
          conditions: [
            NarrationContains('shop'),
            AmountBetween(min: const Money(1000)),
          ],
        ),
      ]);
      expect(
        applyRules(
          minOnly,
          makeRow(narration: 'shop', amount: const Money(999)),
          defaultContext,
        ).ruleId,
        isNull,
      );
      expect(
        applyRules(
          minOnly,
          makeRow(narration: 'shop', amount: const Money(1000)),
          defaultContext,
        ).ruleId,
        'min_only',
      );
      expect(
        applyRules(
          minOnly,
          makeRow(narration: 'shop', amount: const Money(99999999)),
          defaultContext,
        ).ruleId,
        'min_only',
      );

      final maxOnly = orderRules([
        makeRule(
          'max_only',
          conditions: [
            NarrationContains('shop'),
            AmountBetween(max: const Money(2000)),
          ],
        ),
      ]);
      expect(
        applyRules(
          maxOnly,
          makeRow(narration: 'shop', amount: const Money(1)),
          defaultContext,
        ).ruleId,
        'max_only',
      );
      expect(
        applyRules(
          maxOnly,
          makeRow(narration: 'shop', amount: const Money(2000)),
          defaultContext,
        ).ruleId,
        'max_only',
      );
      expect(
        applyRules(
          maxOnly,
          makeRow(narration: 'shop', amount: const Money(2001)),
          defaultContext,
        ).ruleId,
        isNull,
      );
    });

    test('dayOfMonthBetween handles normal, wrapping 28->3, and 31 on 30-day month', () {
      final wrapRules = orderRules([
        makeRule(
          'wrap',
          conditions: [NarrationContains('rent'), DayOfMonthBetween(28, 3)],
        ),
      ]);
      for (final day in [28, 31, 1, 3]) {
        final month = day >= 28 ? 3 : 4;
        expect(
          applyRules(
            wrapRules,
            makeRow(date: LocalDate(2026, month, day), narration: 'rent'),
            defaultContext,
          ).ruleId,
          'wrap',
          reason: 'day $day should match 28->3',
        );
      }
      for (final day in [27, 4]) {
        final month = day == 27 ? 3 : 4;
        expect(
          applyRules(
            wrapRules,
            makeRow(date: LocalDate(2026, month, day), narration: 'rent'),
            defaultContext,
          ).ruleId,
          isNull,
          reason: 'day $day should not match 28->3',
        );
      }

      final day31Rules = orderRules([
        makeRule(
          'day31',
          conditions: [NarrationContains('rent'), DayOfMonthBetween(31, 31)],
        ),
      ]);
      expect(
        applyRules(
          day31Rules,
          makeRow(date: LocalDate(2026, 4, 30), narration: 'rent'),
          defaultContext,
        ).ruleId,
        isNull,
      );
      expect(
        applyRules(
          day31Rules,
          makeRow(date: LocalDate(2026, 3, 31), narration: 'rent'),
          defaultContext,
        ).ruleId,
        'day31',
      );
    });

    test('whole-word, folding, and empty narration rules', () {
      final wordRules = orderRules([
        makeRule(
          'amazon',
          conditions: [
            NarrationHasWords(['amazon']),
          ],
        ),
      ]);
      expect(
        applyRules(
          wordRules,
          makeRow(narration: 'AMAZON\t  PAY'),
          defaultContext,
        ).ruleId,
        'amazon',
      );
      expect(
        applyRules(
          wordRules,
          makeRow(narration: 'pay-amazon/123'),
          defaultContext,
        ).ruleId,
        'amazon',
      );
      expect(
        applyRules(
          wordRules,
          makeRow(narration: 'myamazon amazon'),
          defaultContext,
        ).ruleId,
        'amazon',
      );
      expect(
        applyRules(
          wordRules,
          makeRow(narration: 'amazonas'),
          defaultContext,
        ).ruleId,
        isNull,
      );

      final startsRules = orderRules([
        makeRule('starts', conditions: [NarrationStartsWith('upi  pay')]),
      ]);
      expect(
        applyRules(
          startsRules,
          makeRow(narration: '  UPI\tPAY   swiggy '),
          defaultContext,
        ).ruleId,
        'starts',
      );
      expect(
        applyRules(
          startsRules,
          makeRow(narration: 'not upi pay'),
          defaultContext,
        ).ruleId,
        isNull,
      );

      final allTextRules = orderRules([
        makeRule('p', conditions: [PayeeEquals('swiggy')]),
        makeRule('c', conditions: [NarrationContains('swiggy')]),
        makeRule('s', conditions: [NarrationStartsWith('swiggy')]),
        makeRule(
          'w',
          conditions: [
            NarrationHasWords(['swiggy']),
          ],
        ),
      ]);
      expect(
        applyRules(allTextRules, makeRow(narration: ''), defaultContext).ruleId,
        isNull,
      );
      expect(
        applyRules(
          allTextRules,
          makeRow(narration: '  \t '),
          defaultContext,
        ).ruleId,
        isNull,
      );
    });

    test('PayeeEquals with empty normalized narration never matches', () {
      final rules = orderRules([
        makeRule('empty_rail', conditions: [PayeeEquals('UPI/DR/')]),
      ]);
      expect(
        applyRules(rules, makeRow(narration: 'UPI/DR/'), defaultContext).ruleId,
        isNull,
      );
      expect(
        applyRules(
          rules,
          makeRow(narration: 'REF: ABC / '),
          defaultContext,
        ).ruleId,
        isNull,
      );
    });

    test('accountIn and directionIs filter accurately', () {
      final rules = orderRules([
        makeRule(
          'acct_dir',
          conditions: [
            NarrationContains('shop'),
            AccountIn(['bank_1', 'wallet_1']),
            const DirectionIs(EntryDirection.debit),
          ],
        ),
      ]);
      expect(
        applyRules(
          rules,
          makeRow(accountId: 'bank_1', narration: 'shop'),
          defaultContext,
        ).ruleId,
        'acct_dir',
      );
      expect(
        applyRules(
          rules,
          makeRow(accountId: 'card_1', narration: 'shop'),
          defaultContext,
        ).ruleId,
        isNull,
      );
      expect(
        applyRules(
          rules,
          makeRow(
            accountId: 'bank_1',
            direction: EntryDirection.credit,
            narration: 'shop',
          ),
          defaultContext,
        ).ruleId,
        isNull,
      );
    });
  });

  group('validity checks, inapplicableRuleIds, and no partial application', () {
    test('skips inapplicable rules and selects first valid rule', () {
      final fallback = makeRule(
        'valid_fallback',
        priority: 0,
        conditions: [NarrationContains('acme')],
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: 'salary',
          incomeSourceId: 'src_salary',
          merchant: 'Acme',
        ),
      );
      final badExpenseOnCredit = makeRule(
        'bad_expense',
        priority: 100,
        conditions: [NarrationContains('acme')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'food',
          merchant: 'ShouldNotLeak',
        ),
      );
      final badArchivedCat = makeRule(
        'bad_archived_cat',
        priority: 90,
        conditions: [NarrationContains('acme')],
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: 'archived_inc',
        ),
      );
      final badCatType = makeRule(
        'bad_cat_type',
        priority: 80,
        conditions: [NarrationContains('acme')],
        actions: RuleActions(kind: TransactionKind.income, categoryId: 'food'),
      );
      final badArchivedSource = makeRule(
        'bad_archived_src',
        priority: 70,
        conditions: [NarrationContains('acme')],
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: 'salary',
          incomeSourceId: 'src_archived',
        ),
      );

      final outcome = applyRules(
        orderRules([
          badExpenseOnCredit,
          badArchivedCat,
          badCatType,
          badArchivedSource,
          fallback,
        ]),
        makeRow(direction: EntryDirection.credit, narration: 'ACME PAYROLL'),
        defaultContext,
      );

      expect(outcome.ruleId, 'valid_fallback');
      expect(outcome.kind, TransactionKind.income);
      expect(outcome.categoryId, 'salary');
      expect(outcome.incomeSourceId, 'src_salary');
      expect(outcome.merchant, 'Acme');
      expect(outcome.inapplicableRuleIds, [
        'bad_expense',
        'bad_archived_cat',
        'bad_cat_type',
        'bad_archived_src',
      ]);
    });

    test('no partial application when all matching rules are inapplicable', () {
      final rule = makeRule(
        'expense_with_merchant',
        conditions: [NarrationContains('refund')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'food',
          merchant: 'Swiggy',
        ),
      );
      final outcome = applyRules(
        orderRules([rule]),
        makeRow(direction: EntryDirection.credit, narration: 'Swiggy refund'),
        defaultContext,
      );
      expect(outcome.ruleId, isNull);
      expect(outcome.kind, isNull);
      expect(outcome.categoryId, isNull);
      expect(outcome.merchant, isNull);
      expect(outcome.incomeSourceId, isNull);
      expect(outcome.movementHint, isNull);
      expect(outcome.inapplicableRuleIds, ['expense_with_merchant']);
    });

    test(
      'winning rule supplies all its actions and nothing from lower rules',
      () {
        final winner = makeRule(
          'winner',
          priority: 10,
          conditions: [NarrationContains('swiggy')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        );
        final lower = makeRule(
          'lower',
          priority: 0,
          conditions: [NarrationContains('swiggy')],
          actions: RuleActions(merchant: 'Swiggy Inc'),
        );
        final outcome = applyRules(
          orderRules([winner, lower]),
          makeRow(narration: 'swiggy order'),
          defaultContext,
        );
        expect(outcome.ruleId, 'winner');
        expect(outcome.categoryId, 'food');
        expect(outcome.merchant, isNull);
      },
    );

    test('investment rules require debit on bank, cash, or wallet', () {
      final invest = makeRule(
        'sip',
        conditions: [NarrationContains('mutual fund')],
        actions: RuleActions(kind: TransactionKind.investment),
      );
      final investWithCat = makeRule(
        'sip_with_cat',
        priority: 10,
        conditions: [NarrationContains('mutual fund')],
        actions: RuleActions(
          kind: TransactionKind.investment,
          categoryId: 'food',
        ),
      );
      final noKindWithCat = makeRule(
        'no_kind_cat',
        priority: 5,
        conditions: [NarrationContains('mutual fund')],
        actions: RuleActions(categoryId: 'food'),
      );

      final ordered = orderRules([investWithCat, noKindWithCat, invest]);
      final bankOutcome = applyRules(
        ordered,
        makeRow(
          accountId: 'bank_1',
          accountType: AccountType.bank,
          narration: 'mutual fund sip',
        ),
        defaultContext,
      );
      expect(bankOutcome.ruleId, 'sip');
      expect(bankOutcome.inapplicableRuleIds, ['sip_with_cat', 'no_kind_cat']);

      for (final type in [AccountType.cash, AccountType.wallet]) {
        expect(
          applyRules(
            orderRules([invest]),
            makeRow(accountType: type, narration: 'mutual fund'),
            defaultContext,
          ).ruleId,
          'sip',
        );
      }

      for (final type in [AccountType.creditCard, AccountType.loan]) {
        expect(
          applyRules(
            orderRules([invest]),
            makeRow(accountType: type, narration: 'mutual fund'),
            defaultContext,
          ).inapplicableRuleIds,
          ['sip'],
        );
      }
      expect(
        applyRules(
          orderRules([invest]),
          makeRow(
            direction: EntryDirection.credit,
            accountType: AccountType.bank,
            narration: 'mutual fund',
          ),
          defaultContext,
        ).inapplicableRuleIds,
        ['sip'],
      );
    });

    test(
      'movementHint validity for cardPayment, transfer, and counterAccountId',
      () {
        final cardPayToCard = makeRule(
          'cc_pay',
          conditions: [NarrationContains('card payment')],
          actions: RuleActions(
            movementHint: MovementHint(
              kind: TransactionKind.cardPayment,
              counterAccountId: 'card_1',
            ),
          ),
        );
        expect(
          applyRules(
            orderRules([cardPayToCard]),
            makeRow(
              accountId: 'bank_1',
              accountType: AccountType.bank,
              direction: EntryDirection.debit,
              narration: 'card payment',
            ),
            defaultContext,
          ).ruleId,
          'cc_pay',
        );
        expect(
          applyRules(
            orderRules([cardPayToCard]),
            makeRow(
              accountId: 'bank_1',
              accountType: AccountType.bank,
              direction: EntryDirection.credit,
              narration: 'card payment',
            ),
            defaultContext,
          ).inapplicableRuleIds,
          ['cc_pay'],
        );
        expect(
          applyRules(
            orderRules([cardPayToCard]),
            makeRow(
              accountId: 'loan_1',
              accountType: AccountType.loan,
              direction: EntryDirection.debit,
              narration: 'card payment',
            ),
            defaultContext,
          ).inapplicableRuleIds,
          ['cc_pay'],
        );

        final cardCreditRule = makeRule(
          'cc_credit',
          conditions: [NarrationContains('bill received')],
          actions: RuleActions(
            movementHint: MovementHint(
              kind: TransactionKind.cardPayment,
              counterAccountId: 'bank_1',
            ),
          ),
        );
        expect(
          applyRules(
            orderRules([cardCreditRule]),
            makeRow(
              accountId: 'card_1',
              accountType: AccountType.creditCard,
              direction: EntryDirection.credit,
              narration: 'bill received',
            ),
            defaultContext,
          ).ruleId,
          'cc_credit',
        );
        expect(
          applyRules(
            orderRules([cardCreditRule]),
            makeRow(
              accountId: 'card_1',
              accountType: AccountType.creditCard,
              direction: EntryDirection.debit,
              narration: 'bill received',
            ),
            defaultContext,
          ).inapplicableRuleIds,
          ['cc_credit'],
        );

        final transfer = makeRule(
          'xfer',
          conditions: [NarrationContains('transfer')],
          actions: RuleActions(
            movementHint: MovementHint(
              kind: TransactionKind.transfer,
              counterAccountId: 'wallet_1',
            ),
          ),
        );
        expect(
          applyRules(
            orderRules([transfer]),
            makeRow(
              accountId: 'card_1',
              accountType: AccountType.creditCard,
              narration: 'transfer',
            ),
            defaultContext,
          ).inapplicableRuleIds,
          ['xfer'],
        );
        expect(
          applyRules(
            orderRules([transfer]),
            makeRow(
              accountId: 'wallet_1',
              accountType: AccountType.wallet,
              narration: 'transfer',
            ),
            defaultContext,
          ).inapplicableRuleIds,
          ['xfer'],
        );

        final archivedCounter = makeRule(
          'xfer_arch',
          conditions: [NarrationContains('transfer')],
          actions: RuleActions(
            movementHint: MovementHint(
              kind: TransactionKind.transfer,
              counterAccountId: 'archived_acc',
            ),
          ),
        );
        final missingCounter = makeRule(
          'xfer_missing',
          conditions: [NarrationContains('transfer')],
          actions: RuleActions(
            movementHint: MovementHint(
              kind: TransactionKind.transfer,
              counterAccountId: 'does_not_exist',
            ),
          ),
        );
        expect(
          applyRules(
            orderRules([archivedCounter, missingCounter]),
            makeRow(narration: 'transfer'),
            defaultContext,
          ).inapplicableRuleIds,
          ['xfer_arch', 'xfer_missing'],
        );
      },
    );

    test('disabled rules passed directly to applyRules are ignored', () {
      final disabled = makeRule(
        'disabled',
        enabled: false,
        conditions: [NarrationContains('swiggy')],
      );
      final outcome = applyRules(
        [disabled],
        makeRow(narration: 'swiggy'),
        defaultContext,
      );
      expect(outcome.ruleId, isNull);
      expect(outcome.inapplicableRuleIds, isEmpty);
    });

    test('income category on an expense rule is inapplicable', () {
      final bad = makeRule(
        'bad_income_cat_on_exp',
        conditions: [NarrationContains('swiggy')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'salary',
        ),
      );
      final outcome = applyRules(
        orderRules([bad]),
        makeRow(narration: 'swiggy'),
        defaultContext,
      );
      expect(outcome.ruleId, isNull);
      expect(outcome.inapplicableRuleIds, ['bad_income_cat_on_exp']);
    });
  });

  group('ported cases from categorization_test.dart', () {
    test('ported: source precedence beats higher priority on lower source', () {
      final rules = orderRules([
        makeRule(
          'builtin',
          source: RuleSource.builtin,
          priority: 200,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'groceries',
          ),
        ),
        makeRule(
          'learned',
          source: RuleSource.learned,
          priority: 100,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'transport',
          ),
        ),
        makeRule(
          'manual',
          source: RuleSource.manual,
          priority: 0,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
      ]);
      final outcome = applyRules(
        rules,
        makeRow(narration: 'UPI/DR/123456789012/SHOP'),
        defaultContext,
      );
      expect(outcome.categoryId, 'food');
      expect(outcome.ruleId, 'manual');
    });

    test('ported: higher priority wins within one source', () {
      final outcome = applyRules(
        orderRules([
          makeRule(
            'a',
            priority: -10,
            actions: RuleActions(
              kind: TransactionKind.expense,
              categoryId: 'groceries',
            ),
          ),
          makeRule(
            'z',
            priority: 10,
            actions: RuleActions(
              kind: TransactionKind.expense,
              categoryId: 'food',
            ),
          ),
        ]),
        makeRow(narration: 'shop'),
        defaultContext,
      );
      expect(outcome.ruleId, 'z');
      expect(outcome.categoryId, 'food');
    });

    test(
      'ported: stable lexical ID breaks ties independent of input order',
      () {
        final rules = [makeRule('z'), makeRule('b'), makeRule('a')];
        final row = makeRow(narration: 'shop');
        final result = applyRules(orderRules(rules), row, defaultContext);
        final reversed = applyRules(
          orderRules(rules.reversed),
          row,
          defaultContext,
        );
        expect(result.ruleId, 'a');
        expect(reversed.ruleId, result.ruleId);
      },
    );

    test('ported: only enabled matching rules participate in precedence', () {
      final outcome = applyRules(
        orderRules([
          makeRule('user-miss', conditions: [NarrationContains('unknown')]),
          makeRule('disabled', enabled: false),
          makeRule(
            'learned',
            source: RuleSource.learned,
            actions: RuleActions(
              kind: TransactionKind.expense,
              categoryId: 'food',
            ),
          ),
          makeRule(
            'builtin',
            source: RuleSource.builtin,
            actions: RuleActions(
              kind: TransactionKind.expense,
              categoryId: 'transport',
            ),
          ),
        ]),
        makeRow(narration: 'shop'),
        defaultContext,
      );
      expect(outcome.ruleId, 'learned');
      expect(outcome.categoryId, 'food');
    });

    test('ported: PayeeEquals requires normalized exact payee equality', () {
      final rules = orderRules([
        makeRule(
          'exact',
          conditions: [PayeeEquals('UPI/DR/Shop 42')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
      ]);
      expect(
        applyRules(rules, makeRow(narration: 'SHOP 42'), defaultContext).ruleId,
        'exact',
      );
      expect(
        applyRules(
          rules,
          makeRow(narration: 'SHOP 420'),
          defaultContext,
        ).categoryId,
        isNull,
      );
    });

    test('ported: contains is case-folded literal matching, never regex', () {
      final rules = orderRules([
        makeRule(
          'literal',
          conditions: [NarrationContains('shop.*')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
      ]);
      expect(
        applyRules(
          rules,
          makeRow(narration: 'Shop.* 42'),
          defaultContext,
        ).ruleId,
        'literal',
      );
      expect(
        applyRules(rules, makeRow(narration: 'Shop 42'), defaultContext).ruleId,
        isNull,
      );
    });

    test('ported: default merchant samples classify exact payees only', () {
      final sampleRules = orderRules([
        makeRule(
          'default.food.swiggy',
          source: RuleSource.builtin,
          conditions: [PayeeEquals('swiggy')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
        makeRule(
          'default.groceries.blinkit',
          source: RuleSource.builtin,
          conditions: [PayeeEquals('blinkit')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'groceries',
          ),
        ),
        makeRule(
          'default.transport.uber',
          source: RuleSource.builtin,
          conditions: [PayeeEquals('uber')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'transport',
          ),
        ),
      ]);

      expect(
        applyRules(
          sampleRules,
          makeRow(narration: 'UPI/DR/123456789012/Swiggy'),
          defaultContext,
        ).categoryId,
        'food',
      );
      expect(
        applyRules(
          sampleRules,
          makeRow(narration: 'Blinkit'),
          defaultContext,
        ).categoryId,
        'groceries',
      );
      expect(
        applyRules(
          sampleRules,
          makeRow(narration: 'Uber'),
          defaultContext,
        ).categoryId,
        'transport',
      );
      expect(
        applyRules(
          sampleRules,
          makeRow(narration: 'Uber refund from friend'),
          defaultContext,
        ).categoryId,
        isNull,
      );
      expect(
        applyRules(
          sampleRules,
          makeRow(narration: 'Unknown merchant'),
          defaultContext,
        ).categoryId,
        isNull,
      );
      expect(
        applyRules([], makeRow(narration: 'Swiggy'), defaultContext).categoryId,
        isNull,
      );
    });

    test('ported: learned contains rule classifies matching narration', () {
      final rules = orderRules([
        makeRule(
          'learned',
          source: RuleSource.learned,
          conditions: [NarrationContains('Cafe 42')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
      ]);
      final outcome = applyRules(
        rules,
        makeRow(narration: 'Cafe 42 central'),
        defaultContext,
      );
      expect(outcome.categoryId, 'food');
      expect(outcome.ruleId, 'learned');
    });
  });

  group('scale check', () {
    test('handles 5,000 rules and 500-character narration cleanly', () {
      final rules = orderRules([
        for (var i = 0; i < 4999; i++)
          makeRule(
            'r_$i',
            conditions: [
              NarrationHasWords(['nomatch$i', 'other$i']),
            ],
          ),
        makeRule(
          'winner_4999',
          source: RuleSource.builtin,
          conditions: [
            NarrationHasWords(['targetword']),
          ],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'food',
          ),
        ),
      ]);
      final longNarration = '${'padding ' * 60}targetword';
      expect(longNarration.length, greaterThanOrEqualTo(490));
      final outcome = applyRules(
        rules,
        makeRow(narration: longNarration),
        defaultContext,
      );
      expect(outcome.ruleId, 'winner_4999');
    });
  });
}
