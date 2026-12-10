import 'package:expense_manager/app/phase_d/schedule_form_dialog.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phase_d_harness.dart';

void main() {
  late PhaseDHarness h;

  setUp(() async => h = await PhaseDHarness.create());
  tearDown(() async => h.dispose());

  Future<void> fill(WidgetTester tester, String label, String text) async {
    final field = find.widgetWithText(TextFormField, label);
    await tester.ensureVisible(field);
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
  }

  testWidgets('the day field carries the D-049d help text', (tester) async {
    await h.pumpScreen(tester, tab: 'Schedules');
    await tapIt(tester, find.text('Add schedule'));

    expect(
      find.text(
        'For a salary due on the 1st that usually arrives on the 28th–31st, '
        'choose the 30th or 31st.',
      ),
      findsOneWidget,
    );
    expect(scheduleDayHelp, contains('choose the 30th or 31st'));
  });

  testWidgets('a salary schedule stores its match key as a payee key', (
    tester,
  ) async {
    await h.pumpScreen(tester, tab: 'Schedules');
    await tapIt(tester, find.text('Add schedule'));

    await fill(tester, 'Name', 'Acme salary');
    await pick<ScheduleType>(tester, 'Type', 'salary');
    await fill(tester, 'Day of month (1-31)', '30');
    await pick<String>(tester, 'Account', 'Primary Bank');
    await pick<String>(tester, 'Category', 'Salary');
    await fill(tester, 'Match key (optional)', 'UPI/ACME Tech');
    expect(
      tester
          .widget<TextFormField>(
            find.widgetWithText(TextFormField, 'Start month (YYYY-MM)'),
          )
          .controller!
          .text,
      '2026-11',
    );
    await fill(tester, 'Amount', '85,000');
    await tapIt(tester, find.text('Save'));

    final stored = (await h.schedules.schedules()).single;
    expect(stored.matchKey, normalizePayee('UPI/ACME Tech'));
    expect(stored.matchKey, 'acme tech');
    expect(stored.type, ScheduleType.salary);
    expect(stored.dayOfMonth, 30);
    expect(stored.accountId, h.bank.id);
    expect(stored.categoryId, 'salary');
    expect(stored.startMonth, YearMonth(2026, 11));
    expect(stored.amountFor(YearMonth(2026, 11)), const Money(8500000));
    expect(find.text('Acme salary'), findsOneWidget);
    expect(find.text('Salary · day 30 · Primary Bank'), findsOneWidget);
    expect(find.text('₹85,000.00 · active · no end month'), findsOneWidget);
  });

  testWidgets('a refused schedule keeps the form open with the message', (
    tester,
  ) async {
    await h.pumpScreen(tester, tab: 'Schedules');
    await tapIt(tester, find.text('Add schedule'));

    await fill(tester, 'Name', 'Acme salary');
    await pick<ScheduleType>(tester, 'Type', 'salary');
    await fill(tester, 'Day of month (1-31)', '30');
    await pick<String>(tester, 'Account', 'Primary Bank');
    await fill(tester, 'Amount', '100');
    await tapIt(tester, find.text('Save'));

    expect(
      find.text('Salary and income schedules require a matchKey.'),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(await h.schedules.schedules(), isEmpty);
  });

  testWidgets('pause, resume and set the end month', (tester) async {
    final schedule = await h.schedules.create(
      name: 'Netflix',
      type: ScheduleType.subscription,
      dayOfMonth: 5,
      accountId: h.bank.id,
      startMonth: YearMonth(2026, 1),
      amount: const Money(64900),
    );
    await h.pumpScreen(tester, tab: 'Schedules');
    expect(find.text('₹649.00 · active · no end month'), findsOneWidget);

    await tapIt(tester, find.text('Pause'));
    expect((await h.schedules.byId(schedule.id))!.active, isFalse);
    expect(find.text('₹649.00 · paused · no end month'), findsOneWidget);

    await tapIt(tester, find.text('Resume'));
    expect((await h.schedules.byId(schedule.id))!.active, isTrue);

    await tapIt(tester, find.text('Set end month'));
    await tester.enterText(find.byType(TextField), '2026-12');
    await tapIt(tester, find.text('Save'));
    final ended = (await h.schedules.byId(schedule.id))!;
    expect(ended.endMonth, YearMonth(2026, 12));
    expect(ended.name, 'Netflix');
    expect(ended.active, isTrue);
    expect(find.text('₹649.00 · active · ends 2026-12'), findsOneWidget);
  });
}
