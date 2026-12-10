import 'package:expense_manager/app/phase_d/suggestions_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/rules/domain/learning.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/services/learning_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phase_d_harness.dart';

void main() {
  late PhaseDHarness h;

  setUp(() async => h = await PhaseDHarness.create());
  tearDown(() async => h.dispose());

  Future<void> importSalary() => h.importRows([
    for (final date in [
      LocalDate(2026, 8, 1),
      LocalDate(2026, 9, 30),
      LocalDate(2026, 10, 31),
    ])
      (date, const Money(8500000), EntryDirection.credit, 'NEFT ACME TECH'),
  ]);

  Future<void> manualNetflix() async {
    for (final month in [8, 9, 10]) {
      await h.personal.addManual(
        accountId: h.bank.id,
        date: LocalDate(2026, month, 5),
        amount: const Money(64900),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        narration: 'NETFLIX.COM',
      );
    }
  }

  testWidgets('salary Yes creates a source, a rule and a schedule', (
    tester,
  ) async {
    await importSalary();
    await h.pumpScreen(tester, tab: 'Suggestions');

    // The payer also shows under unknown payees (its credits are unclassified).
    expect(find.text('neft acme tech'), findsNWidgets(2));
    expect(find.text('Primary Bank · day 30'), findsOneWidget);

    await tapIt(tester, find.text('Yes'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Source name'),
      'Acme',
    );
    await pick<String>(tester, 'Income category', 'Salary');
    final box = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
    expect(box.value, isTrue);
    await tapIt(tester, find.text('Save'));

    final source = (await h.sources.list()).single;
    expect(source.name, 'Acme');
    expect(source.type, IncomeSourceType.salary);
    final rule = (await h.rules.all()).single;
    expect(rule.source, RuleSource.manual);
    expect(rule.actions.incomeSourceId, source.id);
    expect(rule.actions.categoryId, 'salary');
    final schedule = (await h.schedules.schedules()).single;
    expect(schedule.type, ScheduleType.salary);
    expect(schedule.matchKey, 'neft acme tech');
    expect(schedule.incomeSourceId, source.id);
    expect(find.text('No salary suggestions.'), findsOneWidget);
  });

  testWidgets('salary No hides the suggestion', (tester) async {
    await importSalary();
    await h.pumpScreen(tester, tab: 'Suggestions');

    await tapIt(tester, find.text('No'));
    expect(find.text('Primary Bank · day 30'), findsNothing);
    expect(find.text('No salary suggestions.'), findsOneWidget);
    expect(await h.sources.list(), isEmpty);
    expect(await h.rules.all(), isEmpty);
  });

  testWidgets('recurring Dismiss hides the suggestion', (tester) async {
    await manualNetflix();
    await h.pumpScreen(tester, tab: 'Suggestions');

    expect(find.text('netflix.com'), findsOneWidget);
    expect(find.text('Primary Bank · Subscription · day 5'), findsOneWidget);

    await tapIt(tester, find.text('Dismiss'));
    expect(find.text('netflix.com'), findsNothing);
    expect(find.text('No recurring payment suggestions.'), findsOneWidget);
    expect(await h.schedules.schedules(), isEmpty);
  });

  testWidgets('recurring Create schedule saves it with the suggested type', (
    tester,
  ) async {
    await manualNetflix();
    await h.pumpScreen(tester, tab: 'Suggestions');

    await tapIt(tester, find.text('Create schedule'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Netflix');
    await pick<String>(tester, 'Category', 'Food & dining');
    await tapIt(tester, find.text('Save'));

    final schedule = (await h.schedules.schedules()).single;
    expect(schedule.name, 'Netflix');
    expect(schedule.type, ScheduleType.subscription);
    expect(schedule.categoryId, 'food');
    expect(schedule.matchKey, 'netflix.com');
    expect(find.text('No recurring payment suggestions.'), findsOneWidget);
  });

  testWidgets('unknown payees: Classify then Yes creates a learned rule', (
    tester,
  ) async {
    await h.importRows([
      (
        LocalDate(2026, 11, 2),
        const Money(25000),
        EntryDirection.debit,
        'SWIGGY BANGALORE',
      ),
      (
        LocalDate(2026, 11, 9),
        const Money(35000),
        EntryDirection.debit,
        'SWIGGY BANGALORE',
      ),
      (LocalDate(2026, 11, 9), const Money(1000), EntryDirection.debit, 'UPI/'),
    ]);
    await h.pumpScreen(tester, tab: 'Suggestions');

    expect(find.text('swiggy bangalore'), findsOneWidget);
    expect(find.text('Debit · 2 entries · ₹600.00'), findsOneWidget);
    expect(find.text('1 entries without a payee'), findsOneWidget);

    await tapIt(tester, find.text('Classify…'));
    await pick<String>(tester, 'Category', 'Food & dining › Food delivery');
    await tapIt(tester, find.text('Save'));

    expect(
      find.text(
        'Always do this for "swiggy bangalore"? 0 other entries would change.',
      ),
      findsOneWidget,
    );
    await tapIt(tester, find.text('Yes'));
    expect(find.text('0 entries changed'), findsOneWidget);

    final rule = (await h.rules.all()).single;
    expect(rule.source, RuleSource.learned);
    expect(rule.conditions, contains(PayeeEquals('swiggy bangalore')));
    expect(rule.actions.categoryId, 'food_delivery');
    expect(find.text('swiggy bangalore'), findsNothing);
  });

  testWidgets('unknown payees: No to the question saves no rule', (
    tester,
  ) async {
    await h.importRows([
      (
        LocalDate(2026, 11, 2),
        const Money(25000),
        EntryDirection.debit,
        'SWIGGY BANGALORE',
      ),
    ]);
    await h.pumpScreen(tester, tab: 'Suggestions');

    await tapIt(tester, find.text('Classify…'));
    await pick<String>(tester, 'Category', 'Food & dining › Food delivery');
    await tapIt(tester, find.text('Save'));
    await tapIt(tester, find.text('No'));

    expect(await h.rules.all(), isEmpty);
    expect(find.text('No unknown payees.'), findsOneWidget);
  });

  test('the question for an existing learned rule asks to update it', () {
    final proposal = proposeRule(
      narration: 'SWIGGY BANGALORE',
      direction: EntryDirection.debit,
      kind: TransactionKind.expense,
      categoryId: 'food_delivery',
    );
    final question = LearningQuestion(
      proposal: proposal as RuleProposal,
      direction: EntryDirection.debit,
      existingRuleId: 'rule-1',
      wouldChange: 3,
    );
    expect(
      learningQuestionText(question),
      'Update the existing rule? 3 other entries would change.',
    );
  });
}
