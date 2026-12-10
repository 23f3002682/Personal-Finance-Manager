import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/investments/investments_screen.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  testWidgets('confirming a link reloads the overview snapshot and the report '
      'services at once (LNK-UI-1)', (tester) async {
    final fund = await h.fund();
    final holding = await h.holdTenUnits(
      fund,
      boughtOn: LocalDate(2026, 11, 2),
    );
    final bank = await h.bankAccount();
    final entry = await h.investmentEntry(
      bank,
      LocalDate(2026, 11, 3),
      const Money(100000),
    );
    final txn = (await h.investments.transactions(holding.id)).single;

    await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(InvestmentsScreen)),
    );
    final snapshotBefore = (await tester.runAsync(
      () => container.read(snapshotProvider.future),
    ))!;
    final reportsBefore = (await tester.runAsync(
      () => container.read(reportServicesProvider.future),
    ))!;

    await tapIt(tester, find.byKey(ValueKey('link-${txn.id}-${entry.id}')));
    await tapIt(tester, find.widgetWithText(FilledButton, 'Link'));
    expect(find.text('Linked.'), findsOneWidget);

    final snapshotAfter = (await tester.runAsync(
      () => container.read(snapshotProvider.future),
    ))!;
    final reportsAfter = (await tester.runAsync(
      () => container.read(reportServicesProvider.future),
    ))!;
    expect(identical(snapshotAfter, snapshotBefore), isFalse);
    expect(identical(reportsAfter, reportsBefore), isFalse);
  });
}
