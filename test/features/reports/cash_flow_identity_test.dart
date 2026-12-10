import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/cash_flow.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

late AppDatabase _db;
late ReportService _service;

Future<CashFlow> _expectIdentity(ReportPeriod period) async {
  final flow = await _service.cashFlow(period);
  expect(flow.unexplained, Money.zero, reason: '$period');
  expect(flow.change, flow.explained, reason: '$period');
  return flow;
}

Future<CashFlow> _month(int year, int month) =>
    _service.cashFlow(ReportPeriod.month(YearMonth(year, month)));

void main() {
  setUpAll(() async {
    _db = AppDatabase(NativeDatabase.memory());
    await seedSyntheticHistory(_db);
    await seedReportExtras(_db);
    final clock = FixedClock(
      DateTime.utc(2026, 12, 31),
      today: LocalDate(2026, 12, 31),
    );
    _service = ReportService(
      queries: ReportQueries(_db),
      imports: ImportRepository(
        _db,
        clock: clock,
        ids: SequentialIdGenerator(),
      ),
      clock: clock,
    );
  });
  tearDownAll(() => _db.close());

  final months = [for (var i = 0; i < 60; i++) YearMonth(2021, 4).addMonths(i)];

  test('test 2 holds for every month 2021-04..2026-03', () async {
    for (final month in months) {
      await _expectIdentity(ReportPeriod.month(month));
    }
  });

  test('test 2 holds for every financial year (April start)', () async {
    for (var year = 2021; year <= 2025; year++) {
      await _expectIdentity(
        ReportPeriod.financialYear(
          FinancialYear(startYear: year, startMonth: 4),
        ),
      );
    }
  });

  test('test 2 holds for every calendar year 2021..2026', () async {
    for (var year = 2021; year <= 2026; year++) {
      await _expectIdentity(ReportPeriod.calendarYear(year));
    }
  });

  test('test 2 holds for 2021-04-01..2026-03-31', () async {
    await _expectIdentity(
      ReportPeriod.custom(LocalDate(2021, 4, 1), LocalDate(2026, 3, 31)),
    );
  });

  test('rx-tr1 is in transit across the January 2022 month end', () async {
    expect((await _month(2022, 1)).transfersInTransit, const Money(-300000));
    expect((await _month(2022, 2)).transfersInTransit, const Money(300000));
  });

  test('every month has exactly one EMI in financing', () async {
    for (final month in months) {
      final flow = await _service.cashFlow(ReportPeriod.month(month));
      expect(flow.financing, const Money(-4500000), reason: '$month');
    }
  });

  test('the wallet opening lands in June 2023', () async {
    expect((await _month(2023, 6)).openingAdded, const Money(50000));
  });
}
