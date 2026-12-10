import 'package:expense_manager/app/reports/report_widgets.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/app/reports/reports_screen.dart';
import 'package:expense_manager/app/reports/statements_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports_harness.dart';

void main() {
  late ReportsHarness h;
  final november = ReportPeriod.month(YearMonth(2026, 11));

  setUp(() async => h = await ReportsHarness.create());
  tearDown(() => h.dispose());

  test('lookups never show raw ids', () {
    final lookups = ReportLookups(
      accounts: {'a': 'Main'},
      categories: {'c': 'Food'},
      incomeSources: {},
      instrumentCategories: {},
    );
    expect(lookups.category(null), 'Uncategorized');
    expect(lookups.category('c'), 'Food');
    expect(lookups.category('zzz'), 'Unknown');
    expect(lookups.account('a'), 'Main');
    expect(lookups.account('zzz'), 'Unknown');
    expect(lookups.incomeSource('zzz'), 'Unknown');
    expect(lookups.instrumentCategory('zzz'), 'Unknown');
  });

  test('reportErrorMessage is fixed copy', () {
    expect(
      reportErrorMessage(const ReportException(ReportErrorCode.overflow)),
      'Totals are too large to show.',
    );
    expect(
      reportErrorMessage(StateError('secret 123')),
      'Could not load this report.',
    );
  });

  for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
    group(name, () {
      testWidgets('empty month shows zero totals', (tester) async {
        await h.pump(
          tester,
          Scaffold(body: StatementsTab(period: november)),
          size: size,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Income & Expenditure'), findsOneWidget);
        expect(find.text('Balance sheet on 2026-11-17'), findsOneWidget);
        expect(find.text('Cash flow'), findsOneWidget);
        expect(find.text('₹0.00'), findsWidgets);
        expect(find.text('Not available'), findsOneWidget);
        expect(find.text('Total income'), findsOneWidget);
      });

      testWidgets('one income and one expense', (tester) async {
        final bank = await h.bank();
        await h.entry(
          bank.id,
          kind: TransactionKind.income,
          paise: 100000,
          categoryId: 'salary',
        );
        await h.entry(
          bank.id,
          kind: TransactionKind.expense,
          paise: 25000,
          categoryId: 'food',
        );
        await h.pump(
          tester,
          Scaffold(body: StatementsTab(period: november)),
          size: size,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('75.00%'), findsOneWidget);
        expect(find.text('Saved'), findsOneWidget);
        expect(find.text('₹750.00'), findsWidgets);
        expect(find.text('Synthetic bank'), findsOneWidget);
        expect(find.text('Net worth'), findsOneWidget);
      });

      testWidgets('a liability row shows the positive amount owed (EXP-1)', (
        tester,
      ) async {
        final card = await h.base.services.personal.createAccount(
          name: 'Synthetic card',
          type: AccountType.creditCard,
          openingDate: LocalDate(2026, 11, 1),
        );
        await h.entry(
          card.id,
          kind: TransactionKind.expense,
          paise: 9000,
          categoryId: 'food',
        );
        await h.pump(
          tester,
          Scaffold(body: StatementsTab(period: november)),
          size: size,
        );
        expect(tester.takeException(), isNull);
        final rows = tester.widgetList<MoneyRow>(find.byType(MoneyRow));
        Money amountOf(String label) =>
            rows.singleWhere((r) => r.label == label).amount;
        expect(amountOf('Synthetic card'), const Money(9000));
        expect(amountOf('Total liabilities'), const Money(9000));
      });

      testWidgets('one failing section does not blank the others', (
        tester,
      ) async {
        await h.pump(
          tester,
          Scaffold(body: StatementsTab(period: november)),
          size: size,
          overrides: [
            cashFlowProvider.overrideWith(
              (ref, period) =>
                  throw const ReportException(ReportErrorCode.overflow),
            ),
          ],
        );
        expect(find.text('Totals are too large to show.'), findsOneWidget);
        expect(find.text('Total income'), findsOneWidget);
        expect(find.text('Net worth'), findsOneWidget);
      });
    });
  }

  testWidgets('a lookups failure shows its own message (UI-6)', (tester) async {
    await h.pump(
      tester,
      Scaffold(body: StatementsTab(period: november)),
      overrides: [
        reportLookupsProvider.overrideWith(
          (ref) => throw const ReportException(ReportErrorCode.overflow),
        ),
      ],
    );
    expect(find.text('Totals are too large to show.'), findsOneWidget);
    expect(find.text('Could not load this report.'), findsNothing);
  });

  testWidgets('tablet shows both column headers without scrolling', (
    tester,
  ) async {
    await h.pump(
      tester,
      Scaffold(body: StatementsTab(period: november)),
      size: tabletSize,
    );
    final left = tester.getTopLeft(find.text('Income & Expenditure'));
    final right = tester.getTopLeft(find.textContaining('Balance sheet on'));
    expect(left.dy, right.dy);
    expect(right.dx, greaterThan(left.dx));
    expect(find.text('Cash flow').hitTestable(), findsOneWidget);
  });

  testWidgets('phone stacks the sections', (tester) async {
    await h.pump(tester, Scaffold(body: StatementsTab(period: november)));
    final income = tester.getTopLeft(find.text('Income & Expenditure'));
    final balance = tester.getTopLeft(find.textContaining('Balance sheet on'));
    expect(balance.dx, income.dx);
    expect(balance.dy, greaterThan(income.dy));
  });

  group('ReportsScreen', () {
    for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
      testWidgets('four tabs and the period bar at $name size', (tester) async {
        await h.pump(tester, const ReportsScreen(), size: size);
        expect(tester.takeException(), isNull);
        for (final label in [
          'Statements',
          'Spending',
          'Portfolio',
          'Budgets',
        ]) {
          expect(find.widgetWithText(Tab, label), findsOneWidget);
        }
        expect(find.text('2026-11'), findsOneWidget);
        expect(find.text('Income & Expenditure'), findsOneWidget);
      });
    }

    testWidgets('mode switch changes the label; next is disabled', (
      tester,
    ) async {
      await h.pump(tester, const ReportsScreen());
      IconButton next() => tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.chevron_right),
      );
      expect(next().onPressed, isNull);
      await tester.tap(find.text('FY'));
      await tester.pumpAndSettle();
      expect(find.text('FY 2026-27'), findsOneWidget);
      expect(next().onPressed, isNull);
      await tester.tap(find.text('Year'));
      await tester.pumpAndSettle();
      expect(find.text('Year 2026'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous period'));
      await tester.pumpAndSettle();
      expect(find.text('Year 2025'), findsOneWidget);
      expect(next().onPressed, isNotNull);
      await tester.tap(find.text('Month'));
      await tester.pumpAndSettle();
      expect(find.text('2026-11'), findsOneWidget);
    });

    testWidgets('initialTab budgets opens the Budgets tab', (tester) async {
      await h.pump(tester, const ReportsScreen(initialTab: ReportsTab.budgets));
      expect(find.text('No budget for 2026-11 yet.'), findsOneWidget);
      expect(find.text('Income & Expenditure'), findsNothing);
    });

    testWidgets('refresh reloads the statements', (tester) async {
      await h.pump(tester, const ReportsScreen());
      await tester.tap(find.byTooltip('Refresh reports'));
      await tester.pumpAndSettle();
      expect(find.text('Total income'), findsOneWidget);
    });
  });
}
