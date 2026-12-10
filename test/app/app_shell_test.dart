import 'dart:io';

import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/expense_app.dart';
import 'package:expense_manager/app/import_screen.dart';
import 'package:expense_manager/app/incoming_files.dart';
import 'package:expense_manager/app/investments/investments_screen.dart';
import 'package:expense_manager/app/reports/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports/reports_harness.dart';

void main() {
  late ReportsHarness h;

  setUp(() async => h = await ReportsHarness.create());
  tearDown(() => h.dispose());

  Future<void> pumpShell(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...(h.base.app(const SizedBox()) as ProviderScope).overrides,
          incomingFilesProvider.overrideWithValue(const NoIncomingFiles()),
        ],
        child: const ExpenseApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String label) async {
    final target = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is NavigationBar || w is NavigationRail,
      ),
      matching: find.text(label),
    );
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  group('responsive navigation', () {
    testWidgets('phone 390x844 shows a bar with five destinations', (
      tester,
    ) async {
      await pumpShell(tester, phoneSize);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationDestination), findsNWidgets(5));
      expect(find.byType(NavigationRail), findsNothing);
    });

    testWidgets('tablet 1280x800 shows a rail with five destinations', (
      tester,
    ) async {
      await pumpShell(tester, tabletSize);
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavigationRailDestination), findsNothing);
      for (final label in [
        'Overview',
        'Transactions',
        'Import',
        'Investments',
        'Reports',
      ]) {
        expect(
          find.descendant(
            of: find.byType(NavigationRail),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: label,
        );
      }
      expect(find.byType(NavigationBar), findsNothing);
    });

    testWidgets('839 wide is a bar, 840 wide is a rail', (tester) async {
      await pumpShell(tester, const Size(839, 800));
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      tester.view.physicalSize = const Size(840, 800);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
    });

    testWidgets('selecting Investments shows its own single app bar', (
      tester,
    ) async {
      await pumpShell(tester, phoneSize);
      await select(tester, 'Investments');
      expect(find.byType(InvestmentsScreen), findsOneWidget);
      expect(find.byType(AppBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Investments'),
        ),
        findsOneWidget,
      );
      expect(find.text('Add transaction'), findsNothing);
    });

    testWidgets('selecting Reports shows its own single app bar', (
      tester,
    ) async {
      await pumpShell(tester, tabletSize);
      await select(tester, 'Reports');
      expect(find.byType(ReportsScreen), findsOneWidget);
      expect(find.byType(AppBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Reports'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the selected destination survives a phone to tablet resize', (
      tester,
    ) async {
      await pumpShell(tester, phoneSize);
      await select(tester, 'Reports');
      tester.view.physicalSize = tabletSize;
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(ReportsScreen), findsOneWidget);
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.selectedIndex, 4);
    });

    testWidgets('Import and Transactions keep the shell app bar', (
      tester,
    ) async {
      await pumpShell(tester, tabletSize);
      await select(tester, 'Transactions');
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byTooltip('Settings and backup'), findsOneWidget);
      await select(tester, 'Import');
      expect(find.byType(ImportScreen), findsOneWidget);
    });
  });

  test('no screen title in lib/ says (debug)', () {
    final hits = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            f.readAsStringSync().contains('(debug)'))
          f.path,
    ];
    expect(hits, isEmpty);
  });
}
