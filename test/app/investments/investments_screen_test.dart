import 'package:expense_manager/app/investments/investments_screen.dart';
import 'package:expense_manager/app/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  testWidgets('shows the title and both tabs', (tester) async {
    await h.pumpScreen(tester);

    expect(find.text('Investments'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Holdings'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Prices'), findsOneWidget);
    expect(find.text('Add instrument'), findsOneWidget);

    await openTab(tester, 'Prices');
    expect(find.text('Refresh prices'), findsOneWidget);
    expect(find.text('Force refresh'), findsOneWidget);
  });

  testWidgets('Settings opens the investments screen', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(h.app(SettingsScreen(services: h.services)));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Investments'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tapIt(tester, find.text('Investments'));

    expect(find.byType(InvestmentsScreen), findsOneWidget);
    expect(find.text('Prices'), findsOneWidget);
  });
}
