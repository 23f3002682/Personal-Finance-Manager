import 'package:expense_manager/app/reports/monthly_review_providers.dart';
import 'package:expense_manager/app/reports/reports_screen.dart';
import 'package:expense_manager/app/reports/review_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../phase_d/phase_d_harness.dart' show openTab;
import 'reports_harness.dart';

ReportPeriod _month(int y, int m) => ReportPeriod.month(YearMonth(y, m));

const _unavailableMonth =
    'The review covers one month. Choose Month in the period bar.';

void main() {
  group('reviewTarget', () {
    final today = LocalDate(2026, 11, 17);

    test('a finished month is reviewed as it is', () {
      final t = reviewTarget(_month(2026, 10), today) as ReviewOf;
      expect(t.month, YearMonth(2026, 10));
      expect(t.note, isNull);
    });

    test('a month ending today is finished', () {
      final t =
          reviewTarget(_month(2026, 11), LocalDate(2026, 11, 30)) as ReviewOf;
      expect(t.month, YearMonth(2026, 11));
      expect(t.note, isNull);
    });

    test('the current month falls back to the previous one with a note', () {
      final t = reviewTarget(_month(2026, 11), today) as ReviewOf;
      expect(t.month, YearMonth(2026, 10));
      expect(
        t.note,
        '2026-11 is not over yet, so this is the review of 2026-10.',
      );
    });

    test('January as the current month reviews the previous December', () {
      final t =
          reviewTarget(_month(2027, 1), LocalDate(2027, 1, 10)) as ReviewOf;
      expect(t.month, YearMonth(2026, 12));
      expect(
        t.note,
        '2027-01 is not over yet, so this is the review of 2026-12.',
      );
    });

    test('a future month is unavailable', () {
      final t = reviewTarget(_month(2026, 12), today) as ReviewUnavailable;
      expect(t.message, 'This month has not happened yet.');
    });

    test('the earliest months have no review and never throw (F17-4)', () {
      const text = 'No earlier finished month is available to review.';
      for (final (period, day) in [
        (_month(1, 1), LocalDate(1, 1, 15)),
        (_month(2, 1), LocalDate(2, 1, 15)),
        (_month(1, 1), LocalDate(1, 3, 15)),
      ]) {
        final t = reviewTarget(period, day) as ReviewUnavailable;
        expect(t.message, text);
      }
      // 0002-02 is the first month whose previous month is in year 2.
      final t = reviewTarget(_month(2, 2), LocalDate(2, 2, 15)) as ReviewOf;
      expect(t.month, YearMonth(2, 1));
    });

    test('quarter, years and custom periods are unavailable', () {
      final fy = FinancialYear(startYear: 2026, startMonth: 4);
      for (final period in [
        ReportPeriod.quarter(fy, 1),
        ReportPeriod.financialYear(fy),
        ReportPeriod.calendarYear(2026),
        ReportPeriod.custom(LocalDate(2026, 10, 1), LocalDate(2026, 10, 31)),
      ]) {
        final t = reviewTarget(period, today) as ReviewUnavailable;
        expect(t.message, _unavailableMonth);
      }
    });
  });

  group('screen', () {
    late ReportsHarness h;
    setUp(() async => h = await ReportsHarness.create());
    tearDown(() => h.dispose());

    Future<void> show(
      WidgetTester tester, {
      ReportPeriod? at,
      Size size = phoneSize,
      List<Override> overrides = const [],
    }) => h.pump(
      tester,
      Scaffold(body: ReviewTab(period: at ?? _month(2026, 11))),
      size: size,
      overrides: overrides,
    );

    Future<Account> octoberBank() => h.base.services.personal.createAccount(
      name: 'Synthetic bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 9, 1),
    );

    for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
      group(name, () {
        testWidgets('current month shows the previous month with the note', (
          tester,
        ) async {
          await show(tester, size: size);
          expect(find.text('Review of 2026-10'), findsOneWidget);
          expect(
            find.text(
              '2026-11 is not over yet, so this is the review of '
              '2026-10.',
            ),
            findsOneWidget,
          );
          expect(find.textContaining('Net worth'), findsOneWidget);
          expect(find.textContaining('figures may change'), findsNothing);
        });

        testWidgets('a finished month has no note', (tester) async {
          await show(tester, at: _month(2026, 10), size: size);
          expect(find.text('Review of 2026-10'), findsOneWidget);
          expect(find.textContaining('is not over yet'), findsNothing);
        });

        testWidgets('a year period shows only the one-month message', (
          tester,
        ) async {
          await show(tester, at: ReportPeriod.calendarYear(2026), size: size);
          expect(find.text(_unavailableMonth), findsOneWidget);
          expect(find.textContaining('Review of'), findsNothing);
        });

        testWidgets('a future month shows the not-happened message', (
          tester,
        ) async {
          await show(tester, at: _month(2026, 12), size: size);
          expect(find.text('This month has not happened yet.'), findsOneWidget);
        });

        testWidgets('a provisional month shows the banner and a caveat', (
          tester,
        ) async {
          final bank = await octoberBank();
          await h.entry(
            bank.id,
            kind: TransactionKind.unclassified,
            paise: 50000,
            date: LocalDate(2026, 10, 12),
          );
          await show(tester, size: size);
          expect(find.textContaining('Provisional:'), findsOneWidget);
          expect(find.textContaining('· figures may change'), findsWidgets);
        });

        testWidgets('hidden insights are counted', (tester) async {
          await show(
            tester,
            size: size,
            overrides: [
              monthlyInsightsProvider.overrideWith(
                (ref, month) async => MonthlyInsights(
                  month: month,
                  shown: [
                    const NetWorthSplitInsight(
                      change: Money(100000),
                      saved: Money(100000),
                      market: null,
                      other: null,
                    ),
                  ],
                  hiddenCount: 3,
                  flags: ReportFlags.none,
                ),
              ),
            ],
          );
          expect(find.text('3 more not shown'), findsOneWidget);
        });

        testWidgets('a failing insight load shows the error view', (
          tester,
        ) async {
          await show(
            tester,
            size: size,
            overrides: [
              monthlyInsightsProvider.overrideWith(
                (ref, month) async =>
                    throw const ReportException(ReportErrorCode.overflow),
              ),
            ],
          );
          expect(find.text('Could not load.'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });

        testWidgets('an ArgumentError from the service is not a crash', (
          tester,
        ) async {
          await show(
            tester,
            size: size,
            overrides: [
              monthlyInsightsProvider.overrideWith(
                (ref, month) async => throw ArgumentError('Month is not done'),
              ),
            ],
          );
          expect(find.text('Could not load.'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      });
    }

    testWidgets('the Reports screen has a Review tab', (tester) async {
      await h.pump(tester, const ReportsScreen());
      expect(find.text('Review'), findsOneWidget);
      await openTab(tester, 'Review');
      expect(find.text('Review of 2026-10'), findsOneWidget);
    });

    testWidgets('initialTab can open the Review tab', (tester) async {
      await h.pump(
        tester,
        const ReportsScreen(initialTab: ReportsTab.review),
        size: tabletSize,
      );
      expect(find.text('Review of 2026-10'), findsOneWidget);
    });
  });
}
