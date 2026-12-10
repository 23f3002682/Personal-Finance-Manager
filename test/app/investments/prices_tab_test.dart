import 'dart:async';

import 'package:expense_manager/app/investments/investments_providers.dart';
import 'package:expense_manager/app/investments/prices_tab.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  final lastFile = LocalDate(2026, 11, 16);

  Future<void> refresh(WidgetTester tester) =>
      tapIt(tester, find.text('Refresh prices'));

  Future<void> forceRefresh(WidgetTester tester) =>
      tapIt(tester, find.text('Force refresh'));

  int latestCalls() =>
      h.amfiFeed.calls.where((c) => c.method == 'latest').length;

  testWidgets('a fresh database has never been refreshed', (tester) async {
    await h.pumpScreen(tester, tab: 'Prices');

    expect(find.text('Mutual funds (AMFI)'), findsOneWidget);
    expect(find.text('Stocks and ETFs (NSE/BSE)'), findsOneWidget);
    expect(find.text('Never refreshed'), findsNWidgets(2));
    expect(find.text('No successful refresh yet'), findsNWidgets(2));
    expect(find.text('Last run'), findsNothing);
    expect(find.textContaining('Prices not refreshed'), findsNothing);
  });

  testWidgets('a refresh stores the price and updates the screen', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);

    await h.pumpScreen(tester, tab: 'Prices');
    await refresh(tester);

    expect(find.textContaining('amfi: refreshed · 1 rows'), findsOneWidget);
    expect(find.textContaining('exchange: nothingNeeded'), findsOneWidget);
    expect(
      find.text('Last success 2026-11-17 09:00 UTC · prices dated 2026-11-16'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Last attempt 2026-11-17 09:00 UTC · ok · prices dated 2026-11-16 '
        '· 1 rows',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Prices not refreshed'), findsNothing);
    expect(find.text('Flagged moves'), findsNothing);

    await openTab(tester, 'Holdings');
    expect(find.text('₹1,250.00 · as of 2026-11-16 · NAV'), findsOneWidget);
  });

  testWidgets('a refresh also rebuilds the cached report services (SHL-2)', (
    tester,
  ) async {
    await h.pumpScreen(tester, tab: 'Prices');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PricesTab)),
    );
    final before = await container.read(reportServicesProvider.future);

    final fund = await h.fund();
    await h.holdTenUnits(fund);
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);
    await refresh(tester);

    final after = await container.read(reportServicesProvider.future);
    expect(identical(after, before), isFalse);
  });

  testWidgets('a refresh also reloads the cached instrument lookups', (
    tester,
  ) async {
    await h.pumpScreen(tester, tab: 'Prices');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PricesTab)),
    );
    // Cache the lookups before the instrument exists.
    final before = await container.read(investmentLookupsProvider.future);
    expect(before.instruments, isEmpty);

    final fund = await h.fund();
    await h.holdTenUnits(fund);
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);
    await refresh(tester);

    final after = await container.read(investmentLookupsProvider.future);
    expect(after.instruments.map((i) => i.id), [fund.id]);
  });

  testWidgets('an offline feed leaves a quiet note and keeps the value', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 10), '120');
    h.amfi.latest = const PriceFeedException(PriceFeedError.offline);

    await h.pumpScreen(tester, tab: 'Prices');
    await refresh(tester);

    expect(
      find.text('Prices not refreshed (offline). Values use stored prices.'),
      findsOneWidget,
    );
    expect(find.text('amfi: failed · offline'), findsOneWidget);
    expect(find.text('No successful refresh yet'), findsNWidgets(2));
    expect(find.byType(SnackBar), findsNothing);

    await openTab(tester, 'Holdings');
    expect(find.text('₹1,200.00 · as of 2026-11-10 · NAV'), findsOneWidget);
  });

  testWidgets('an invalid file shows its code and problem', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    h.amfi.latest = const PriceFeedException(
      PriceFeedError.invalid,
      problem: PriceFileProblem.badHeader,
    );

    await h.pumpScreen(tester, tab: 'Prices');
    await refresh(tester);

    expect(
      find.text(
        'Last attempt 2026-11-17 09:00 UTC · invalid (badHeader) · 0 rows',
      ),
      findsOneWidget,
    );
    expect(find.text('amfi: failed · invalid (badHeader)'), findsOneWidget);
    expect(
      find.text('Prices not refreshed (invalid). Values use stored prices.'),
      findsOneWidget,
    );
  });

  testWidgets('a second refresh is skipped; force fetches again', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);

    await h.pumpScreen(tester, tab: 'Prices');
    await refresh(tester);
    expect(latestCalls(), 1);

    await refresh(tester);
    expect(find.textContaining('amfi: skipped'), findsOneWidget);
    expect(latestCalls(), 1);

    await forceRefresh(tester);
    expect(find.textContaining('amfi: refreshed'), findsOneWidget);
    expect(latestCalls(), 2);
  });

  testWidgets('a move above 20% is listed with its explanation', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 13), '100');
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);

    await h.pumpScreen(tester, size: const Size(360, 1400), tab: 'Prices');
    await refresh(tester);

    expect(find.text('Flagged moves'), findsOneWidget);
    expect(
      find.text(
        'Synthetic fund: ₹100.00 on 2026-11-13 → ₹125.00 on 2026-11-16',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Moves above 20% are stored; check for a dividend, split or bad data.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a move of exactly 20% is not flagged', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 13), '100');
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '120')]);

    await h.pumpScreen(tester, tab: 'Prices');
    await refresh(tester);

    expect(find.textContaining('amfi: refreshed · 1 rows'), findsOneWidget);
    expect(find.text('Flagged moves'), findsNothing);
  });

  testWidgets('both buttons are off and progress shows during a run', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);
    final gate = h.amfi.gate = Completer<void>();

    await h.pumpScreen(tester, tab: 'Prices');
    await tester.tap(find.text('Refresh prices'));
    await tester.pump();
    await tester.pump();

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Refresh prices'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Force refresh'),
          )
          .onPressed,
      isNull,
    );

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(latestCalls(), 1);
    expect(find.textContaining('amfi: refreshed'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Refresh prices'),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('an escaping error shows a message and re-enables buttons', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    // Nothing scripted: the fake throws a StateError.

    await h.pumpScreen(tester, tab: 'Prices');
    await refresh(tester);

    expect(find.text('Unscripted feed call.'), findsOneWidget);
    expect(find.text('Last run'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Refresh prices'),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('a run that ends on another tab still refreshes the screen', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 10), '120');
    h.amfi.latest = amfiFiles([(isinFund, lastFile, '125')]);
    final gate = h.amfi.gate = Completer<void>();

    await h.pumpScreen(tester, tab: 'Prices');
    await tester.tap(find.text('Refresh prices'));
    await tester.pump();
    await tester.pump();
    await openTab(tester, 'Holdings');
    expect(find.text('₹1,200.00 · as of 2026-11-10 · NAV'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('₹1,250.00 · as of 2026-11-16 · NAV'), findsOneWidget);
    await openTab(tester, 'Prices');
    expect(
      find.text('Last success 2026-11-17 09:00 UTC · prices dated 2026-11-16'),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
