import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/recurring/services/recurring_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/services/analytics_service.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

typedef _Fixture = ({
  AppDatabase db,
  AnalyticsService analytics,
  ReportService reports,
  RecurringRepository schedules,
});

_Fixture _fixture(AppDatabase db, LocalDate today) {
  final clock = FixedClock(
    DateTime.utc(today.year, today.month, today.day),
    today: today,
  );
  final ids = SequentialIdGenerator(prefix: 'an');
  final queries = ReportQueries(db);
  final reports = ReportService(
    queries: queries,
    imports: ImportRepository(db, clock: clock, ids: ids),
    clock: clock,
  );
  final schedules = RecurringRepository(db, clock: clock, ids: ids);
  return (
    db: db,
    reports: reports,
    schedules: schedules,
    analytics: AnalyticsService(
      queries: queries,
      reports: reports,
      recurring: RecurringService(db, clock: clock, ids: ids),
      schedules: schedules,
    ),
  );
}

void main() {
  group('hand-built', () {
    late _Fixture f;

    setUp(() async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      f = _fixture(db, LocalDate(2024, 3, 20));
      await db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
        "tracking, archived) VALUES ('bank', 'Bank', 'bank', 0, "
        "'2024-01-01', 'manual', 0)",
      );
    });

    Future<void> entry(
      String id,
      String date,
      String direction,
      String kind,
      int paise, {
      String? source,
    }) => f.db.customStatement(
      'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
      'direction, kind, income_source_id, owner_id, source, created_at, '
      "updated_at) VALUES (?, 'bank', ?, ?, ?, ?, ?, 'default', 'manual', "
      '?, ?)',
      [
        id,
        date,
        paise,
        direction,
        kind,
        source,
        '${date}T12:00:00.000Z',
        '${date}T12:00:00.000Z',
      ],
    );

    test(
      'sips: matched, skipped and overdue months; rent is not listed',
      () async {
        final sip = await f.schedules.create(
          name: 'SIP',
          type: ScheduleType.sip,
          dayOfMonth: 5,
          accountId: 'bank',
          startMonth: YearMonth(2024, 1),
          amount: Money(2500000),
        );
        await f.schedules.create(
          name: 'Rent',
          type: ScheduleType.rent,
          dayOfMonth: 1,
          accountId: 'bank',
          startMonth: YearMonth(2024, 1),
          amount: Money(1000000),
        );
        await entry('inv1', '2024-01-05', 'debit', 'investment', 2500000);
        await f.schedules.recordMatch(sip.id, YearMonth(2024, 1), 'inv1');
        await f.schedules.skip(sip.id, YearMonth(2024, 2));

        final t = await f.analytics.sips(
          YearMonth(2024, 1),
          YearMonth(2024, 3),
        );
        final s = t.schedules.single;
        expect(s.scheduleId, sip.id);
        expect(
          [s.matched, s.skipped, s.pending, s.overdue, s.amountDiffers],
          [1, 1, 0, 1, 0],
        );
        expect(s.expectedTotal.paise, 7500000);
        expect(t.archivedAccountScheduleIds, isEmpty);
      },
    );

    test('sips: a range error propagates unchanged', () async {
      expect(
        () => f.analytics.sips(YearMonth(2024, 3), YearMonth(2024, 1)),
        throwsArgumentError,
      );
    });

    test("sips: another profile's SIP schedule is not listed", () async {
      await f.db.customStatement(
        "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
      );
      await f.db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
        "tracking, archived, owner_id) VALUES ('other-bank', 'Other bank', "
        "'bank', 0, '2024-01-01', 'manual', 0, 'other')",
      );
      await f.db.customStatement(
        'INSERT INTO recurring_schedules (id, owner_id, type, name, '
        'day_of_month, account_id, start_month, created_at, updated_at) '
        "VALUES ('s-other', 'other', 'sip', 'Other SIP', 5, 'other-bank', "
        "'2024-01', '2024-01-01T00:00:00.000Z', '2024-01-01T00:00:00.000Z')",
      );
      await f.db.customStatement(
        'INSERT INTO schedule_changes (schedule_id, effective_month, '
        "amount_paise) VALUES ('s-other', '2024-01', 2500000)",
      );
      final mine = await f.schedules.create(
        name: 'SIP',
        type: ScheduleType.sip,
        dayOfMonth: 5,
        accountId: 'bank',
        startMonth: YearMonth(2024, 1),
        amount: Money(2500000),
      );

      final t = await f.analytics.sips(YearMonth(2024, 1), YearMonth(2024, 3));
      expect([for (final s in t.schedules) s.scheduleId], [mine.id]);
      expect(t.archivedAccountScheduleIds, isEmpty);
    });

    test('income succeeds when the expenditure overflows (ANA-4)', () async {
      // Two accounts, so no balance or monthly fact leaves 64 bits; only the
      // period's expenditure total does.
      await f.db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
        "tracking, archived) VALUES ('bank2', 'Bank 2', 'bank', 0, "
        "'2024-01-01', 'manual', 0)",
      );
      const big = 5000000000000000000;
      await entry('i1', '2024-01-31', 'credit', 'income', 500000);
      await entry('x1', '2024-01-10', 'debit', 'expense', big);
      await f.db.customStatement(
        'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
        'direction, kind, owner_id, source, created_at, updated_at) VALUES '
        "('x2', 'bank2', '2024-02-10', ?, 'debit', 'expense', 'default', "
        "'manual', '2024-02-10T12:00:00.000Z', '2024-02-10T12:00:00.000Z')",
        [big],
      );
      final period = ReportPeriod.custom(
        LocalDate(2024, 1, 1),
        LocalDate(2024, 3, 31),
      );
      await expectLater(
        f.reports.incomeExpenditure(period),
        throwsA(
          isA<ReportException>().having(
            (e) => e.code,
            'code',
            ReportErrorCode.overflow,
          ),
        ),
      );
      final a = await f.analytics.income(period);
      expect(a.total.paise, 500000);
      expect(a.flags, await f.reports.flags(period));
    });

    test('income: sources, months and flags come from the records', () async {
      await entry('i1', '2024-01-31', 'credit', 'income', 500000, source: null);
      await f.db.customStatement(
        'INSERT INTO income_sources (id, name, type, archived) VALUES '
        "('src', 'Employer', 'salary', 0)",
      );
      await entry(
        'i2',
        '2024-02-29',
        'credit',
        'income',
        700000,
        source: 'src',
      );
      await entry('r1', '2024-02-10', 'credit', 'reimbursement', 9000);
      final a = await f.analytics.income(
        ReportPeriod.custom(LocalDate(2024, 1, 1), LocalDate(2024, 3, 31)),
      );
      expect([for (final s in a.sources) s.incomeSourceId], ['src', null]);
      expect([for (final m in a.monthTotals) m.paise], [500000, 700000, 0]);
      expect(a.total.paise, 1200000);
      final statement = await f.reports.incomeExpenditure(a.period);
      expect(a.total, statement.income);
      expect(a.flags, statement.flags);
    });
  });

  group('synthetic', () {
    late _Fixture f;

    setUpAll(() async {
      final db = AppDatabase(NativeDatabase.memory());
      await seedSyntheticHistory(db);
      await seedReportExtras(db);
      f = _fixture(db, LocalDate(2026, 12, 31));
    });
    tearDownAll(() => f.db.close());

    test(
      'income matches Income & Expenditure for every financial year',
      () async {
        for (var year = 2021; year <= 2025; year++) {
          final period = ReportPeriod.financialYear(
            FinancialYear(startYear: year, startMonth: 4),
          );
          final a = await f.analytics.income(period);
          final statement = await f.reports.incomeExpenditure(period);
          expect(a.total, statement.income, reason: '$period');
          expect(a.months, hasLength(12));
          for (final s in a.sources) {
            final lines = statement.incomeLines.where(
              (l) => l.incomeSourceId == s.incomeSourceId,
            );
            expect(
              s.total.paise,
              lines.fold<int>(0, (sum, l) => sum + l.amount.paise),
              reason: '$period ${s.incomeSourceId}',
            );
            expect(s.count, lines.fold<int>(0, (sum, l) => sum + l.count));
          }
          expect(
            a.sources.length,
            statement.incomeLines.map((l) => l.incomeSourceId).toSet().length,
          );
        }
      },
    );

    test(
      'the SIP tracker lists the synthetic SIP with its matched months',
      () async {
        final t = await f.analytics.sips(
          YearMonth(2021, 4),
          YearMonth(2026, 3),
        );
        final sip = t.schedules.singleWhere(
          (s) => s.scheduleId == 'syn-sched-sip',
        );
        final rows = await f.db
            .customSelect(
              'SELECT COUNT(*) AS n FROM expected_entries '
              "WHERE schedule_id = 'syn-sched-sip' AND status = 'matched' "
              "AND month BETWEEN '2021-04' AND '2026-03'",
            )
            .getSingle();
        expect(sip.matched, rows.read<int>('n'));
        expect(sip.matched, greaterThan(0));
        expect(sip.holdingId, 'syn-hold-flexi');
        expect(sip.amountDiffers, greaterThan(0));
        expect(t.schedules.every((s) => s.scheduleId.isNotEmpty), isTrue);
      },
    );
  });
}
