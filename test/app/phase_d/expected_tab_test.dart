import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter/widgets.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';

import 'phase_d_harness.dart';

void main() {
  late PhaseDHarness h;

  setUp(() async => h = await PhaseDHarness.create());
  tearDown(() async => h.dispose());

  Future<RecurringSchedule> netflix({required int day}) => h.schedules.create(
    name: 'Netflix',
    type: ScheduleType.subscription,
    dayOfMonth: day,
    accountId: h.bank.id,
    startMonth: YearMonth(2026, 1),
    amount: const Money(64900),
  );

  testWidgets('pending, skip, skipped, un-skip', (tester) async {
    final schedule = await netflix(day: 25);
    await h.pumpScreen(tester, tab: 'Expected');

    expect(find.text('2026-11'), findsOneWidget);
    expect(find.text('2026-11-25 · ₹649.00 · pending'), findsOneWidget);

    await tapIt(tester, find.text('Skip'));
    expect(find.text('2026-11-25 · ₹649.00 · skipped'), findsOneWidget);
    final skipped = await h.schedules.outcomes(
      from: YearMonth(2026, 11),
      to: YearMonth(2026, 11),
    );
    expect(skipped.single.scheduleId, schedule.id);
    expect(skipped.single.ledgerEntryId, isNull);

    await tapIt(tester, find.text('Un-skip'));
    expect(find.text('2026-11-25 · ₹649.00 · pending'), findsOneWidget);
    expect(
      await h.schedules.outcomes(
        from: YearMonth(2026, 11),
        to: YearMonth(2026, 11),
      ),
      isEmpty,
    );
  });

  testWidgets('the month picker moves between months', (tester) async {
    await netflix(day: 25);
    await h.pumpScreen(tester, tab: 'Expected');

    await tapIt(tester, find.byTooltip('Previous month'));
    expect(find.text('2026-10'), findsOneWidget);
    expect(find.text('2026-10-25 · ₹649.00 · overdue'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);

    await tapIt(tester, find.byTooltip('Next month'));
    expect(find.text('2026-11-25 · ₹649.00 · pending'), findsOneWidget);
  });

  testWidgets('a preselected suggestion confirms; the item shows matched, '
      'then unmatch', (tester) async {
    final schedule = await netflix(day: 5);
    final entry = await h.personal.addManual(
      accountId: h.bank.id,
      date: LocalDate(2026, 11, 6),
      amount: const Money(64900),
      direction: EntryDirection.debit,
      kind: TransactionKind.expense,
      categoryId: 'subscriptions',
      narration: 'NETFLIX.COM',
    );
    await h.pumpScreen(tester, tab: 'Expected');

    expect(find.text('2026-11-05 · ₹649.00 · overdue'), findsOneWidget);
    expect(find.text('Netflix · 2026-11'), findsOneWidget);
    expect(find.text('2026-11-06 · ₹649.00'), findsOneWidget);
    expect(find.text('NETFLIX.COM · suggested'), findsOneWidget);

    await tapIt(tester, find.text('Confirm'));
    expect(find.text('2026-11-05 · ₹649.00 · matched'), findsOneWidget);
    expect(find.text('No suggestions.'), findsOneWidget);
    final outcomes = await h.schedules.outcomes(
      from: YearMonth(2026, 11),
      to: YearMonth(2026, 11),
    );
    expect(outcomes.single.scheduleId, schedule.id);
    expect(outcomes.single.ledgerEntryId, entry.id);

    await tapIt(tester, find.text('Unmatch'));
    expect(find.text('2026-11-05 · ₹649.00 · overdue'), findsOneWidget);
  });

  testWidgets('a matched amount that differs says so', (tester) async {
    final schedule = await netflix(day: 5);
    final entry = await h.personal.addManual(
      accountId: h.bank.id,
      date: LocalDate(2026, 11, 5),
      amount: const Money(69900),
      direction: EntryDirection.debit,
      kind: TransactionKind.expense,
      narration: 'NETFLIX.COM',
    );
    await h.schedules.recordMatch(schedule.id, YearMonth(2026, 11), entry.id);
    await h.pumpScreen(tester, tab: 'Expected');

    expect(
      find.text('2026-11-05 · ₹649.00 · matched · amount differs'),
      findsOneWidget,
    );
  });

  testWidgets('a candidate that disappears from a card is dropped from its '
      'selection (CD-3)', (tester) async {
    final first = await netflix(day: 5);
    final second = await h.schedules.create(
      name: 'Hotstar',
      type: ScheduleType.subscription,
      dayOfMonth: 6,
      accountId: h.bank.id,
      startMonth: YearMonth(2026, 1),
      amount: const Money(64900),
    );
    final e1 = await h.personal.addManual(
      accountId: h.bank.id,
      date: LocalDate(2026, 11, 6),
      amount: const Money(64900),
      direction: EntryDirection.debit,
      kind: TransactionKind.expense,
      categoryId: 'subscriptions',
      narration: 'ENTRY ONE',
    );
    final e2 = await h.personal.addManual(
      accountId: h.bank.id,
      date: LocalDate(2026, 11, 7),
      amount: const Money(64900),
      direction: EntryDirection.debit,
      kind: TransactionKind.expense,
      categoryId: 'subscriptions',
      narration: 'ENTRY TWO',
    );
    await h.pumpScreen(tester, tab: 'Expected');

    final firstCard = find.byKey(ValueKey('${first.id}/2026-11'));
    final secondCard = find.byKey(ValueKey('${second.id}/2026-11'));
    Finder inCard(Finder card, Finder what) =>
        find.descendant(of: card, matching: what);

    await tapIt(tester, inCard(secondCard, find.text('ENTRY ONE')));
    await tapIt(tester, inCard(firstCard, find.text('ENTRY ONE')));
    await tapIt(tester, inCard(firstCard, find.text('Confirm')));

    // The first card is matched and gone; E1 left the second card's offer.
    expect(inCard(secondCard, find.text('ENTRY ONE')), findsNothing);
    await tapIt(tester, inCard(secondCard, find.text('Confirm')));

    final outcomes = await h.schedules.outcomes(
      from: YearMonth(2026, 11),
      to: YearMonth(2026, 11),
    );
    expect(
      {for (final o in outcomes) o.scheduleId: o.ledgerEntryId},
      {first.id: e1.id, second.id: e2.id},
    );
  });
}
