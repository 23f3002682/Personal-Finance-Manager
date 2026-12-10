import 'package:expense_manager/app/phase_d/rules_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/services/rule_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phase_d_harness.dart';

void main() {
  late PhaseDHarness h;

  setUp(() async => h = await PhaseDHarness.create());
  tearDown(() async => h.dispose());

  Future<Rule> swiggyRule() => h.rules.create(
    name: 'Swiggy',
    source: RuleSource.manual,
    conditions: [PayeeEquals('SWIGGY BANGALORE')],
    actions: RuleActions(
      kind: TransactionKind.expense,
      categoryId: 'food_delivery',
    ),
  );

  Future<List<String>> importSwiggy() => h.importRows([
    (
      LocalDate(2026, 11, 3),
      const Money(25000),
      EntryDirection.debit,
      'SWIGGY BANGALORE',
    ),
    (
      LocalDate(2026, 11, 10),
      const Money(30000),
      EntryDirection.debit,
      'SWIGGY BANGALORE',
    ),
  ]);

  test('hits text', () {
    expect(ruleHitsText(null), 'No hits');
    expect(
      ruleHitsText((count: 2, lastDate: LocalDate(2026, 11, 10))),
      '2 hits, last 2026-11-10',
    );
  });

  testWidgets('lists rules with source and hits', (tester) async {
    await importSwiggy();
    final rule = await swiggyRule();
    final service = RuleService(h.db, clock: h.clock, ids: h.ids);
    await service.applyToUnreviewed(
      await service.previewApplyToUnreviewed(onlyRuleId: rule.id),
    );
    await h.rules.create(
      name: 'Zomato',
      source: RuleSource.learned,
      conditions: [PayeeEquals('ZOMATO')],
      actions: RuleActions(
        kind: TransactionKind.expense,
        categoryId: 'food_delivery',
      ),
    );

    await h.pumpScreen(tester);

    expect(find.text('Swiggy'), findsOneWidget);
    expect(find.text('manual · 2 hits, last 2026-11-10'), findsOneWidget);
    expect(find.text('Zomato'), findsOneWidget);
    expect(find.text('learned · No hits'), findsOneWidget);
  });

  testWidgets('the switch calls setEnabled', (tester) async {
    final rule = await swiggyRule();
    await h.pumpScreen(tester);

    await tapIt(tester, find.byType(Switch));
    expect((await h.rules.byId(rule.id))!.enabled, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    await tapIt(tester, find.byType(Switch));
    expect((await h.rules.byId(rule.id))!.enabled, isTrue);
  });

  testWidgets('delete asks first; "Disable instead" keeps the rule', (
    tester,
  ) async {
    final rule = await swiggyRule();
    await h.pumpScreen(tester);

    await tapIt(tester, find.byTooltip('Delete rule'));
    expect(
      find.text(
        'Entries this rule classified keep their category but can no longer '
        'be updated by rules. Disable the rule instead to keep them open to '
        'rules.',
      ),
      findsOneWidget,
    );
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    await tapIt(tester, find.text('Disable instead'));
    final kept = await h.rules.byId(rule.id);
    expect(kept, isNotNull);
    expect(kept!.enabled, isFalse);
    expect(find.text('Swiggy'), findsOneWidget);

    await tapIt(tester, find.byTooltip('Delete rule'));
    await tapIt(tester, find.text('Cancel'));
    expect(await h.rules.byId(rule.id), isNotNull);

    await tapIt(tester, find.byTooltip('Delete rule'));
    await tapIt(tester, find.text('Delete'));
    expect(await h.rules.byId(rule.id), isNull);
    expect(find.text('Swiggy'), findsNothing);
  });

  testWidgets('apply shows the dry-run count, then the changed count', (
    tester,
  ) async {
    final entryIds = await importSwiggy();
    await swiggyRule();
    await h.pumpScreen(tester);

    await tapIt(tester, find.text('Apply rules to unreviewed entries'));
    expect(find.text('2 entries would change'), findsOneWidget);
    // Nothing is written by the dry run.
    expect(
      (await h.personal.entry(entryIds.first)).kind,
      TransactionKind.unclassified,
    );

    await tapIt(tester, find.text('Apply'));
    expect(find.text('2 entries changed'), findsOneWidget);
    for (final id in entryIds) {
      expect((await h.personal.entry(id)).kind, TransactionKind.expense);
    }
    expect(find.text('manual · 2 hits, last 2026-11-10'), findsOneWidget);
  });
}
