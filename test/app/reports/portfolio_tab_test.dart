import 'package:expense_manager/app/reports/portfolio_tab.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports_harness.dart';

void main() {
  group('helpers', () {
    test('assetClassLabel names all seven classes', () {
      expect(AssetClass.values.map(assetClassLabel).toList(), [
        'Equity',
        'Debt',
        'Hybrid',
        'Gold',
        'Real estate',
        'Cash',
        'Other',
      ]);
    });

    test('moneyOrNotAvailable never turns unknown into zero', () {
      expect(moneyOrNotAvailable(null), 'Not available');
      expect(moneyOrNotAvailable(Money.zero), '₹0.00');
      expect(moneyOrNotAvailable(const Money(12345)), '₹123.45');
    });
  });

  group('screen', () {
    late ReportsHarness h;
    final november = ReportPeriod.month(YearMonth(2026, 11));
    final october = ReportPeriod.month(YearMonth(2026, 10));

    setUp(() async => h = await ReportsHarness.create());
    tearDown(() => h.dispose());

    List<FlSpot> spots(WidgetTester t) => t
        .widget<LineChart>(find.byType(LineChart))
        .data
        .lineBarsData
        .single
        .spots;
    PieChartData pie(WidgetTester t) =>
        t.widget<PieChart>(find.byType(PieChart)).data;

    /// Scrolls the phone list until [f] is built (a no-op when it already is).
    Future<void> reveal(WidgetTester t, Finder f) async {
      if (f.evaluate().isNotEmpty) return;
      await t.dragUntilVisible(
        f,
        find.byType(ListView).first,
        const Offset(0, -300),
      );
    }

    Future<void> show(WidgetTester tester, ReportPeriod period, Size size) =>
        h.pump(
          tester,
          Scaffold(body: PortfolioTab(period: period)),
          size: size,
        );

    for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
      group(name, () {
        testWidgets('no holdings: change split renders, no investments', (
          tester,
        ) async {
          final bank = await h.bank();
          await h.entry(
            bank.id,
            kind: TransactionKind.income,
            paise: 500000,
            categoryId: 'salary',
          );
          await h.entry(
            bank.id,
            kind: TransactionKind.expense,
            paise: 100000,
            categoryId: 'food',
          );
          await show(tester, november, size);
          expect(tester.takeException(), isNull);
          expect(find.text('Net-worth change'), findsOneWidget);
          final labels = [
            'Opening net worth',
            'Closing net worth',
            'Change',
            'Saved',
            'Market',
            'Adjustments',
            'Unclassified',
            'In transit',
            'Opening balances added',
            'Holdings added without cost',
            'Investment money not matched',
            'Other (total)',
            'Savings rate',
          ];
          for (final l in labels) {
            expect(find.text(l), findsOneWidget, reason: l);
          }
          expect(find.text('Savings rate'), findsOneWidget);
          expect(find.text('80.00%'), findsOneWidget);
          expect(find.text('Unexplained'), findsNothing);
          await reveal(tester, find.text('Investments on 2026-11-17'));
          expect(find.text('Investments on 2026-11-17'), findsOneWidget);
          expect(
            find.text('No investments held on this date.'),
            findsOneWidget,
          );
          expect(find.byType(PieChart), findsNothing);
          expect(find.text('Allocation by asset class'), findsNothing);
        });

        testWidgets('change rows keep the decided order', (tester) async {
          await show(tester, november, size);
          double top(String label) => tester.getTopLeft(find.text(label)).dy;
          final order = [
            'Opening net worth',
            'Closing net worth',
            'Change',
            'Saved',
            'Market',
            'Adjustments',
            'Unclassified',
            'In transit',
            'Opening balances added',
            'Holdings added without cost',
            'Investment money not matched',
            'Other (total)',
            'Savings rate',
          ];
          for (var i = 0; i < order.length - 1; i++) {
            expect(
              top(order[i]),
              lessThan(top(order[i + 1])),
              reason: order[i],
            );
          }
        });

        testWidgets('running month shows the so-far caption', (tester) async {
          await show(tester, november, size);
          expect(
            find.text('So far: 2026-11-01 to 2026-11-17.'),
            findsOneWidget,
          );
        });

        testWidgets('a past month has no caption', (tester) async {
          await show(tester, october, size);
          expect(tester.takeException(), isNull);
          expect(find.textContaining('So far:'), findsNothing);
          await reveal(tester, find.text('Investments on 2026-10-31'));
          expect(find.text('Investments on 2026-10-31'), findsOneWidget);
        });

        testWidgets('timeline has 12 spots ending in the current month', (
          tester,
        ) async {
          final bank = await h.bank();
          await h.entry(
            bank.id,
            kind: TransactionKind.income,
            paise: 500000,
            categoryId: 'salary',
          );
          await show(tester, november, size);
          expect(spots(tester), hasLength(12));
          expect(spots(tester).first.y, 0);
          expect(spots(tester).last.y, 5000.0);
          expect(find.text('12/25'), findsOneWidget);
          expect(find.text('Net worth now'), findsOneWidget);
          expect(find.text('As of 2026-11-17.'), findsOneWidget);
        });

        testWidgets('calendar year 2026 ends at the current month', (
          tester,
        ) async {
          await show(tester, ReportPeriod.calendarYear(2026), size);
          expect(tester.takeException(), isNull);
          expect(spots(tester), hasLength(12));
          expect(find.text('As of 2026-11-17.'), findsOneWidget);
          expect(
            find.text('So far: 2026-01-01 to 2026-11-17.'),
            findsOneWidget,
          );
          if (size == tabletSize) expect(find.text('11/26'), findsOneWidget);
        });

        testWidgets('PPF-style holding: one allocation section at 100%', (
          tester,
        ) async {
          await h.base.ppfHolding();
          await show(tester, november, size);
          await reveal(tester, find.byType(PieChart));
          expect(tester.takeException(), isNull);
          expect(pie(tester).sections, hasLength(1));
          expect(pie(tester).sections.single.value, 50000.0);
          expect(find.text('Allocation by asset class'), findsOneWidget);
          expect(find.text('100.00%'), findsOneWidget);
          await reveal(tester, find.text('By category'));
          expect(find.text('By category'), findsOneWidget);
          expect(find.textContaining('Value ₹50,000.00'), findsOneWidget);
        });

        testWidgets('priced fund shows value, gain and XIRR', (tester) async {
          final fund = await h.base.fund();
          await h.base.holdTenUnits(fund);
          await h.base.storePrice(fund, LocalDate(2026, 11, 16), '110');
          await show(tester, november, size);
          await reveal(tester, find.byType(PieChart));
          expect(tester.takeException(), isNull);
          expect(pie(tester).sections, hasLength(1));
          expect(find.text('Value'), findsOneWidget);
          expect(find.text('Gain'), findsOneWidget);
          expect(find.textContaining('XIRR'), findsWidgets);
        });

        testWidgets('unknown holding value stays unknown', (tester) async {
          final fund = await h.base.fund();
          await h.base.holdTenUnits(fund);
          await show(tester, november, size);
          expect(tester.takeException(), isNull);
          // Market is "Not available" in the change split, never zero.
          final market = find.ancestor(
            of: find.text('Market'),
            matching: find.byType(Row),
          );
          expect(
            find.descendant(
              of: market.first,
              matching: find.text('Not available'),
            ),
            findsOneWidget,
          );
          await reveal(tester, find.text('Value (known part)'));
          expect(find.text('Value (known part)'), findsOneWidget);
          expect(
            find.text(
              'Some holding values are unknown; totals show the known part.',
            ),
            findsWidgets,
          );
          expect(find.textContaining('(some values unknown)'), findsOneWidget);
          // An all-unknown class has a known value of 0: listed, not charted.
          await reveal(tester, find.text('n/a'));
          expect(find.text('Allocation by asset class'), findsOneWidget);
          expect(find.byType(PieChart), findsNothing);
          expect(find.text(assetClassLabel(AssetClass.equity)), findsOneWidget);
          expect(find.text('n/a'), findsOneWidget);
        });

        testWidgets(
          'a stale price shows the investments as-of caption (UI-5)',
          (tester) async {
            final fund = await h.base.fund();
            await h.base.holdTenUnits(fund);
            await h.base.storePrice(fund, LocalDate(2026, 11, 16), '110');
            await show(tester, november, size);
            final caption = find.text('Investment values as of 2026-11-16.');
            await reveal(tester, caption);
            expect(caption, findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );

        testWidgets('no as-of caption when nothing is held (UI-5)', (
          tester,
        ) async {
          await show(tester, november, size);
          await reveal(tester, find.text('Net worth now'));
          expect(find.textContaining('Investment values as of'), findsNothing);
        });

        testWidgets('chart axis has room and allocation rows have a gap '
            '(UI-4, UI-7)', (tester) async {
          await h.base.ppfHolding();
          await show(tester, november, size);
          await reveal(tester, find.byType(LineChart));
          final bottom = tester
              .widget<LineChart>(find.byType(LineChart))
              .data
              .titlesData
              .bottomTitles
              .sideTitles;
          expect(bottom.reservedSize, 28);
          final label = find.text(assetClassLabel(AssetClass.debt));
          await reveal(tester, label);
          final row = find
              .ancestor(of: label, matching: find.byType(Row))
              .first;
          final amount = find.descendant(
            of: row,
            matching: find.text('₹50,000.00'),
          );
          expect(
            tester.getTopLeft(amount).dx - tester.getTopRight(label).dx,
            8.0,
          );
          expect(tester.takeException(), isNull);
        });

        testWidgets('a lookups failure names its real cause (UI-6)', (
          tester,
        ) async {
          await h.pump(
            tester,
            Scaffold(body: PortfolioTab(period: november)),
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

        testWidgets('mixed: only the positive class is charted', (
          tester,
        ) async {
          await h.base.ppfHolding();
          final fund = await h.base.fund();
          await h.base.holdTenUnits(fund);
          await show(tester, november, size);
          await reveal(tester, find.byType(PieChart));
          expect(tester.takeException(), isNull);
          expect(pie(tester).sections, hasLength(1));
          expect(pie(tester).sections.single.value, 50000.0);
          await reveal(tester, find.text(assetClassLabel(AssetClass.equity)));
          for (final c in [AssetClass.debt, AssetClass.equity]) {
            expect(find.text(assetClassLabel(c)), findsOneWidget);
          }
          Color? dot(AssetClass c) => tester
              .widget<CircleAvatar>(
                find.descendant(
                  of: find
                      .ancestor(
                        of: find.text(assetClassLabel(c)),
                        matching: find.byType(Row),
                      )
                      .first,
                  matching: find.byType(CircleAvatar),
                ),
              )
              .backgroundColor;
          expect(dot(AssetClass.equity), Colors.grey);
          expect(dot(AssetClass.debt), isNot(Colors.grey));
          expect(find.text('100.00%'), findsOneWidget);
          // The portfolio's known value is positive, so the share is 0, not n/a.
          expect(find.text('0.00%'), findsOneWidget);
          expect(find.text('n/a'), findsNothing);
        });
      });
    }
  });
}
