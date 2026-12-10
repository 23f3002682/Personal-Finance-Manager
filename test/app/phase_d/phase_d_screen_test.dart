import 'package:expense_manager/app/phase_d/phase_d_screen.dart';
import 'package:expense_manager/app/settings_screen.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phase_d_harness.dart';

void main() {
  late PhaseDHarness h;

  setUp(() async => h = await PhaseDHarness.create());
  tearDown(() async => h.dispose());

  /// Something to show on every tab, with long names.
  Future<void> seedEverything() async {
    await h.rules.create(
      name: 'A rather long manual rule name for a food delivery payee',
      source: RuleSource.manual,
      conditions: [PayeeEquals('SWIGGY BANGALORE')],
      actions: RuleActions(
        kind: TransactionKind.expense,
        categoryId: 'food_delivery',
      ),
    );
    final source = await h.sources.create(
      name: 'Acme Technologies Private Limited',
      type: IncomeSourceType.freelance,
    );
    await h.sources.setArchived(source.id, true);
    await h.schedules.create(
      name: 'Home loan EMI to the housing finance company',
      type: ScheduleType.subscription,
      dayOfMonth: 25,
      accountId: h.bank.id,
      startMonth: YearMonth(2026, 1),
      endMonth: YearMonth(2030, 12),
      amount: const Money(123456789),
    );
    await h.importRows([
      for (final month in [8, 9, 10])
        (
          LocalDate(2026, month, 28),
          const Money(8500000),
          EntryDirection.credit,
          'NEFT ACME TECHNOLOGIES PRIVATE LIMITED SALARY',
        ),
      (
        LocalDate(2026, 11, 2),
        const Money(25000),
        EntryDirection.debit,
        'UPI/ZOMATO ONLINE ORDER BANGALORE KARNATAKA INDIA',
      ),
    ]);
    for (final month in [8, 9, 10]) {
      await h.personal.addManual(
        accountId: h.bank.id,
        date: LocalDate(2026, month, 5),
        amount: const Money(64900),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        narration: 'NETFLIX.COM SUBSCRIPTION',
      );
    }
  }

  testWidgets('the five tabs render at phone width (360x800)', (tester) async {
    await seedEverything();
    await h.pumpScreen(tester);

    expect(find.text('Rules & recurring'), findsOneWidget);
    expect(find.text('manual · No hits'), findsOneWidget);
    for (final (tab, shows) in [
      ('Income', 'Freelance · archived'),
      ('Schedules', '₹12,34,567.89 · active · ends 2030-12'),
      ('Expected', '2026-11-25 · ₹12,34,567.89 · pending'),
      ('Suggestions', 'Salary'),
      ('Rules', 'Apply rules to unreviewed entries'),
    ]) {
      await openTab(tester, tab);
      expect(find.text(shows), findsWidgets, reason: tab);
      expect(tester.takeException(), isNull, reason: tab);
    }
  });

  testWidgets('Settings opens the debug screen', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(h.app(SettingsScreen(services: h.services)));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Rules & recurring'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tapIt(tester, find.text('Rules & recurring'));

    expect(find.byType(PhaseDScreen), findsOneWidget);
    expect(find.text('Schedules'), findsOneWidget);
  });
}
