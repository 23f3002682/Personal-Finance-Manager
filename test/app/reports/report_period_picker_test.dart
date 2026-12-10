import 'package:expense_manager/app/reports/report_period_picker.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ReportPeriod current(ReportPeriodMode m, LocalDate today, [int fy = 4]) =>
    currentPeriod(m, today: today, fyStartMonth: fy);

void main() {
  final today = LocalDate(2026, 11, 17);

  group('currentPeriod and labels', () {
    test('month, financial year, calendar year', () {
      expect(periodLabel(current(ReportPeriodMode.month, today)), '2026-11');
      expect(
        periodLabel(current(ReportPeriodMode.financialYear, today)),
        'FY 2026-27',
      );
      expect(
        periodLabel(current(ReportPeriodMode.calendarYear, today)),
        'Year 2026',
      );
    });

    test('FY boundary Mar to Apr', () {
      final march = current(
        ReportPeriodMode.financialYear,
        LocalDate(2026, 3, 31),
      );
      expect(periodLabel(march), 'FY 2025-26');
      final april = current(
        ReportPeriodMode.financialYear,
        LocalDate(2026, 4, 1),
      );
      expect(periodLabel(april), 'FY 2026-27');
      expect(periodLabel(previousPeriod(april)!), 'FY 2025-26');
    });

    test('January start month label', () {
      final fy = current(ReportPeriodMode.financialYear, today, 1);
      expect(periodLabel(fy), 'FY 2026');
    });

    test('century FY label is zero padded', () {
      final fy = ReportPeriod.financialYear(
        FinancialYear(startYear: 2099, startMonth: 4),
      );
      expect(periodLabel(fy), 'FY 2099-00');
    });
  });

  group('previous and next', () {
    test('previous before year 1 is null', () {
      expect(previousPeriod(ReportPeriod.month(YearMonth(1, 1))), isNull);
    });

    test('next is null for the current month, FY and year', () {
      for (final mode in ReportPeriodMode.values) {
        expect(nextPeriod(current(mode, today), today: today), isNull);
      }
    });

    test('next month crosses December to January', () {
      final next = nextPeriod(
        ReportPeriod.month(YearMonth(2025, 12)),
        today: today,
      );
      expect(periodLabel(next!), '2026-01');
    });

    test('next financial and calendar year', () {
      final fy = nextPeriod(
        current(ReportPeriodMode.financialYear, LocalDate(2025, 5, 1)),
        today: today,
      );
      expect(periodLabel(fy!), 'FY 2026-27');
      final year = nextPeriod(ReportPeriod.calendarYear(2025), today: today);
      expect(periodLabel(year!), 'Year 2026');
    });

    test('next never passes year 9999', () {
      final end = LocalDate(9999, 12, 31);
      expect(
        nextPeriod(ReportPeriod.month(YearMonth(9999, 12)), today: end),
        isNull,
      );
      expect(nextPeriod(ReportPeriod.calendarYear(9999), today: end), isNull);
      expect(
        nextPeriod(
          ReportPeriod.financialYear(
            FinancialYear(startYear: 9998, startMonth: 4),
          ),
          today: end,
        ),
        isNull,
      );
    });

    test('quarter and custom are refused', () {
      expect(
        () => nextPeriod(
          ReportPeriod.custom(LocalDate(2026, 1, 1), LocalDate(2026, 1, 2)),
          today: today,
        ),
        throwsArgumentError,
      );
    });
  });

  group('statementDate and elapsedPeriod', () {
    test('a past month is dated its last day', () {
      final feb = ReportPeriod.month(YearMonth(2024, 2));
      expect(statementDate(feb, today: today), LocalDate(2024, 2, 29));
      expect(elapsedPeriod(feb, today: today), feb);
    });

    test('the running month is dated today', () {
      final month = ReportPeriod.month(YearMonth(2026, 11));
      expect(statementDate(month, today: today), today);
      expect(
        elapsedPeriod(month, today: today),
        ReportPeriod.custom(LocalDate(2026, 11, 1), today),
      );
    });

    test('a period starting after today is refused', () {
      expect(
        () => elapsedPeriod(
          ReportPeriod.month(YearMonth(2026, 12)),
          today: today,
        ),
        throwsArgumentError,
      );
    });
  });

  group('ReportPeriodBar', () {
    Future<void> pump(
      WidgetTester tester,
      ReportPeriod period,
      List<Object> log,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReportPeriodBar(
              mode: ReportPeriodMode.month,
              period: period,
              today: today,
              onModeChanged: log.add,
              onPeriodChanged: log.add,
            ),
          ),
        ),
      );
    }

    IconButton button(WidgetTester tester, String tooltip) =>
        tester.widget<IconButton>(
          find.widgetWithIcon(
            IconButton,
            tooltip.contains('Next') ? Icons.chevron_right : Icons.chevron_left,
          ),
        );

    testWidgets('previous and next call back; fits 360 px', (tester) async {
      final log = <Object>[];
      await pump(tester, ReportPeriod.month(YearMonth(2026, 10)), log);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Next period'));
      await tester.tap(find.byTooltip('Previous period'));
      await tester.tap(find.text('FY'));
      expect(log, hasLength(3));
      expect((log[0] as ReportPeriod).from, LocalDate(2026, 11, 1));
      expect((log[1] as ReportPeriod).from, LocalDate(2026, 9, 1));
      expect(log[2], ReportPeriodMode.financialYear);
    });

    testWidgets('next is disabled on the current month', (tester) async {
      await pump(tester, ReportPeriod.month(YearMonth(2026, 11)), []);
      expect(button(tester, 'Next period').onPressed, isNull);
      expect(button(tester, 'Previous period').onPressed, isNotNull);
    });

    testWidgets('previous is disabled in January of year 1', (tester) async {
      await pump(tester, ReportPeriod.month(YearMonth(1, 1)), []);
      expect(button(tester, 'Previous period').onPressed, isNull);
    });
  });
}
