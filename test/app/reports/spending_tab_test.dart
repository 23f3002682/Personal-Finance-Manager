import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/app/reports/spending_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports_harness.dart';

CategorySpend _line(String? id, int paise) => CategorySpend(
  categoryId: id,
  own: Money(paise),
  children: const [],
  childrenTotal: Money.zero,
  total: Money(paise),
);

SpendingByCategory _spending(List<CategorySpend> lines) => SpendingByCategory(
  period: ReportPeriod.month(YearMonth(2026, 11)),
  tagId: null,
  lines: lines,
  total: Money.zero,
  flags: ReportFlags.none,
);

void main() {
  group('topSpendingLines', () {
    test('empty input gives nothing', () {
      expect(topSpendingLines(_spending([])), isEmpty);
    });

    test('zero and negative lines never enter', () {
      final s = _spending([_line('a', 0), _line('b', -500)]);
      expect(topSpendingLines(s), isEmpty);
    });

    test('10 positive lines give 8, largest first', () {
      final s = _spending([
        for (var i = 1; i <= 10; i++) _line('c$i', i * 100),
      ]);
      final top = topSpendingLines(s);
      expect(top, hasLength(8));
      expect(top.first.categoryId, 'c10');
      expect(top.last.categoryId, 'c3');
      expect(topSpendingLines(s, max: 2), hasLength(2));
    });

    test('equal totals: smaller id first, null last', () {
      final s = _spending([_line(null, 100), _line('b', 100), _line('a', 100)]);
      expect(topSpendingLines(s).map((l) => l.categoryId), ['a', 'b', null]);
    });

    test('max below 1 throws', () {
      expect(
        () => topSpendingLines(_spending([]), max: 0),
        throwsArgumentError,
      );
    });
  });

  group('comparisonLabel (REP-3)', () {
    SpendingByCategory over(ReportPeriod period) => SpendingByCategory(
      period: period,
      tagId: null,
      lines: const [],
      total: Money.zero,
      flags: ReportFlags.none,
    );
    final current = over(ReportPeriod.month(YearMonth(2026, 12)));

    test('a whole previous period keeps the plain label', () {
      final c = compareSpending(
        current,
        over(ReportPeriod.month(YearMonth(2026, 11))),
      );
      expect(comparisonLabel(c), 'vs previous period');
    });

    test('a cut comparison period names its dates', () {
      final c = compareSpending(
        current,
        over(
          ReportPeriod.custom(LocalDate(2026, 11, 1), LocalDate(2026, 11, 10)),
        ),
      );
      expect(comparisonLabel(c), 'vs same span, 2026-11-01 to 2026-11-10');
    });

    test('no comparison period keeps the plain label', () {
      expect(
        comparisonLabel(compareSpending(current, null)),
        'vs previous period',
      );
    });
  });

  group('otherSpendingTotal', () {
    test('sums only the positive lines left out of the top lines', () {
      final s = _spending([
        for (var i = 1; i <= 10; i++) _line('c$i', i * 100),
        _line('zero', 0),
        _line('refund', -700),
      ]);
      // Top 8 are c10…c3; c2 + c1 are left out.
      expect(otherSpendingTotal(s, topSpendingLines(s)).paise, 300);
    });

    test('is zero when every positive line is shown', () {
      final s = _spending([_line('a', 100), _line('b', 200), _line('c', -50)]);
      expect(otherSpendingTotal(s, topSpendingLines(s)).paise, 0);
    });

    test('is zero for no spending', () {
      final s = _spending([]);
      expect(otherSpendingTotal(s, topSpendingLines(s)).paise, 0);
    });
  });

  test('categoryGrowthText', () {
    expect(categoryGrowthText(1250), '+12.50%');
    expect(categoryGrowthText(-500), '-5.00%');
    expect(categoryGrowthText(0), '0.00%');
    expect(categoryGrowthText(null), '—');
  });

  group('screen', () {
    late ReportsHarness h;
    final november = ReportPeriod.month(YearMonth(2026, 11));

    setUp(() async => h = await ReportsHarness.create());
    tearDown(() => h.dispose());

    Future<String> seed() async {
      final bank = await h.base.services.personal.createAccount(
        name: 'Synthetic bank',
        type: AccountType.bank,
        openingDate: LocalDate(2025, 1, 1),
      );
      Future<void> add(
        TransactionKind kind,
        int paise,
        LocalDate date,
        String category,
      ) => h.entry(
        bank.id,
        kind: kind,
        paise: paise,
        date: date,
        categoryId: category,
      );
      await add(
        TransactionKind.income,
        500000,
        LocalDate(2026, 11, 1),
        'salary',
      );
      await add(TransactionKind.expense, 30000, LocalDate(2026, 11, 3), 'food');
      await add(
        TransactionKind.expense,
        20000,
        LocalDate(2026, 11, 4),
        'groceries',
      );
      await add(
        TransactionKind.expense,
        10000,
        LocalDate(2026, 11, 5),
        'travel',
      );
      await h.base.services.personal.addManual(
        accountId: bank.id,
        date: LocalDate(2026, 11, 6),
        amount: const Money(15000),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        categoryId: 'travel',
      );
      // Previous month, for growth.
      await add(TransactionKind.expense, 20000, LocalDate(2026, 10, 3), 'food');
      await add(TransactionKind.expense, 5000, LocalDate(2025, 12, 3), 'food');
      return bank.id;
    }

    PieChartData pie(WidgetTester t) =>
        t.widget<PieChart>(find.byType(PieChart)).data;
    List<BarChartGroupData> bars(WidgetTester t) =>
        t.widget<BarChart>(find.byType(BarChart)).data.barGroups;

    for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
      group(name, () {
        testWidgets('donut, list and growth', (tester) async {
          await seed();
          await h.pump(
            tester,
            Scaffold(body: SpendingTab(period: november)),
            size: size,
          );
          expect(tester.takeException(), isNull);
          final values = pie(tester).sections.map((s) => s.value).toList();
          expect(values, [300.0, 200.0]);
          expect(find.text('Total spending'), findsOneWidget);
          expect(find.text('₹450.00'), findsWidgets);
          expect(find.text('Food & dining'), findsOneWidget);
          expect(find.text('+50.00%'), findsOneWidget);
          expect(find.text('—'), findsWidgets);
          // The negative category is listed, with a grey dot, not charted.
          expect(find.text('-₹50.00'), findsOneWidget);
          expect(find.text('-100.00%'), findsNothing);
          final negative = find.ancestor(
            of: find.text('-₹50.00'),
            matching: find.byType(Row),
          );
          final dots = tester.widgetList<Container>(
            find.descendant(
              of: negative.first,
              matching: find.byType(Container),
            ),
          );
          expect(
            dots.map((c) => (c.decoration as BoxDecoration).color),
            contains(Colors.grey),
          );
        });

        testWidgets('trend has 12 groups ending in November', (tester) async {
          await seed();
          await h.pump(
            tester,
            Scaffold(body: SpendingTab(period: november)),
            size: size,
          );
          expect(bars(tester), hasLength(12));
          expect(bars(tester).first.barRods.first.toY, 0);
          expect(find.text('12/25'), findsOneWidget);
          // Income 5000.00 in the last month.
          expect(bars(tester).last.barRods.first.toY, 5000.0);
        });

        testWidgets('empty period', (tester) async {
          await h.pump(
            tester,
            Scaffold(body: SpendingTab(period: november)),
            size: size,
          );
          expect(tester.takeException(), isNull);
          expect(find.text('No spending in this period.'), findsOneWidget);
          expect(find.byType(PieChart), findsNothing);
          expect(find.text('₹0.00'), findsOneWidget);
          expect(find.text('Not available'), findsOneWidget);
          expect(bars(tester), hasLength(12));
          expect(
            bars(tester).expand((g) => g.barRods).every((r) => r.toY == 0),
            isTrue,
          );
        });

        testWidgets('a failing trend does not blank the donut', (tester) async {
          await seed();
          await h.pump(
            tester,
            Scaffold(body: SpendingTab(period: november)),
            size: size,
            overrides: [
              monthlyTrendProvider.overrideWith(
                (ref, last) =>
                    throw const ReportException(ReportErrorCode.overflow),
              ),
            ],
          );
          expect(find.text('Totals are too large to show.'), findsOneWidget);
          expect(find.byType(PieChart), findsOneWidget);
          expect(find.byType(BarChart), findsNothing);
        });

        testWidgets('category name and amount have a gap; the axis has room '
            '(UI-4, UI-7)', (tester) async {
          await seed();
          await h.pump(
            tester,
            Scaffold(body: SpendingTab(period: november)),
            size: size,
          );
          expect(tester.takeException(), isNull);
          final row = find
              .ancestor(
                of: find.text('Food & dining'),
                matching: find.byType(Row),
              )
              .first;
          final amount = find.descendant(
            of: row,
            matching: find.text('₹300.00'),
          );
          final gap =
              tester.getTopLeft(amount).dx -
              tester.getTopRight(find.text('Food & dining')).dx;
          expect(gap, 8.0);
          final bottom = tester
              .widget<BarChart>(find.byType(BarChart))
              .data
              .titlesData
              .bottomTitles
              .sideTitles;
          expect(bottom.reservedSize, 28);
        });

        testWidgets('a lookups failure names its real cause (UI-6)', (
          tester,
        ) async {
          await h.pump(
            tester,
            Scaffold(body: SpendingTab(period: november)),
            size: size,
            overrides: [
              reportLookupsProvider.overrideWith(
                (ref) async =>
                    throw const ReportException(ReportErrorCode.overflow),
              ),
            ],
          );
          expect(find.text('Totals are too large to show.'), findsOneWidget);
        });
      });
    }

    testWidgets('phone shows every third month tick', (tester) async {
      await h.pump(tester, Scaffold(body: SpendingTab(period: november)));
      expect(find.text('12/25'), findsOneWidget);
      expect(find.text('01/26'), findsNothing);
      expect(find.text('03/26'), findsOneWidget);
    });

    testWidgets('tablet shows every month tick and both charts', (
      tester,
    ) async {
      await seed();
      await h.pump(
        tester,
        Scaffold(body: SpendingTab(period: november)),
        size: tabletSize,
      );
      expect(find.text('01/26'), findsOneWidget);
      expect(find.byType(PieChart).hitTestable(), findsOneWidget);
      expect(find.byType(BarChart).hitTestable(), findsOneWidget);
    });

    testWidgets('refund-only month keeps the list, no chart', (tester) async {
      final bank = await h.base.services.personal.createAccount(
        name: 'Synthetic bank',
        type: AccountType.bank,
        openingDate: LocalDate(2025, 1, 1),
      );
      await h.entry(
        bank.id,
        kind: TransactionKind.expense,
        paise: 10000,
        date: LocalDate(2026, 11, 3),
        categoryId: 'travel',
      );
      await h.base.services.personal.addManual(
        accountId: bank.id,
        date: LocalDate(2026, 11, 6),
        amount: const Money(15000),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        categoryId: 'travel',
      );
      // Food spent last month and nothing this month.
      await h.entry(
        bank.id,
        kind: TransactionKind.expense,
        paise: 20000,
        date: LocalDate(2026, 10, 3),
        categoryId: 'food',
      );
      await h.pump(tester, Scaffold(body: SpendingTab(period: november)));
      expect(tester.takeException(), isNull);
      expect(find.byType(PieChart), findsNothing);
      expect(find.text('No spending in this period.'), findsOneWidget);
      // The total row and the category row both show -₹50.00; only the
      // category row has a colour dot.
      expect(find.text('-₹50.00'), findsNWidgets(2));
      final dots = tester.widgetList<Container>(
        find.descendant(
          of: find.ancestor(
            of: find.text('Travel'),
            matching: find.byType(Row),
          ),
          matching: find.byType(Container),
        ),
      );
      expect(dots.map((c) => (c.decoration as BoxDecoration).color), [
        Colors.grey,
      ]);
      expect(find.text('Food & dining'), findsOneWidget);
      expect(find.text('₹0.00'), findsOneWidget);
      expect(find.text('-100.00%'), findsOneWidget);
    });

    testWidgets('running FY ends at the current month', (tester) async {
      final fy = ReportPeriod.financialYear(
        FinancialYear(startYear: 2026, startMonth: 4),
      );
      await h.pump(
        tester,
        Scaffold(body: SpendingTab(period: fy)),
        size: tabletSize,
      );
      expect(bars(tester), hasLength(12));
      expect(find.text('12/25'), findsOneWidget);
      expect(find.text('11/26'), findsOneWidget);
      expect(find.text('12/26'), findsNothing);
    });

    testWidgets('a past month ends at itself', (tester) async {
      final march = ReportPeriod.month(YearMonth(2026, 3));
      await h.pump(
        tester,
        Scaffold(body: SpendingTab(period: march)),
        size: tabletSize,
      );
      expect(bars(tester), hasLength(12));
      expect(find.text('04/25'), findsOneWidget);
      expect(find.text('03/26'), findsOneWidget);
      expect(find.text('04/26'), findsNothing);
    });
  });
}
