import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/personal/data/ledger_validator.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

late AppDatabase _db;
late ReportService _service;

Future<void> _expectIdentity(ReportPeriod period) async {
  final result = await _service.balanceChange(period);
  expect(result.unexplained, Money.zero, reason: '$period');
  expect(result.change, result.explained, reason: '$period');
}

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

  final months = [
    for (var i = 0; i < 60; i++)
      ReportPeriod.month(YearMonth(2021, 4).addMonths(i)),
  ];

  test('the identity holds for every month 2021-04..2026-03', () async {
    for (final period in months) {
      await _expectIdentity(period);
    }
  });

  test('the identity holds for every financial year (April start)', () async {
    for (var year = 2021; year <= 2025; year++) {
      await _expectIdentity(
        ReportPeriod.financialYear(
          FinancialYear(startYear: year, startMonth: 4),
        ),
      );
    }
  });

  test('the identity holds for every calendar year 2021..2026', () async {
    for (var year = 2021; year <= 2026; year++) {
      await _expectIdentity(ReportPeriod.calendarYear(year));
    }
  });

  test('the identity holds for the custom periods', () async {
    await _expectIdentity(
      ReportPeriod.custom(LocalDate(2021, 4, 1), LocalDate(2026, 3, 31)),
    );
    await _expectIdentity(
      ReportPeriod.custom(LocalDate(2020, 1, 1), LocalDate(2021, 3, 31)),
    );
  });

  test('expenditure equals the purchases view for every month', () async {
    final accounts = await PersonalRepository(
      database: _db,
      clock: FixedClock(DateTime.utc(2026, 12, 31)),
      ids: SequentialIdGenerator(),
    ).accounts();
    final entries = [
      for (final row in await _db.select(_db.ledgerEntries).get())
        ledgerEntryFromRow(row),
    ];
    for (final period in months) {
      final report = const LedgerCalculator().report(
        accounts: accounts,
        transactions: entries,
        view: LedgerView.purchases,
        from: period.from,
        to: period.to,
      );
      final statement = await _service.incomeExpenditure(period);
      expect(statement.expenditure, report.total, reason: '$period');
    }
  });

  test(
    'opening balances added land where the extras opened accounts',
    () async {
      Future<Money> added(ReportPeriod period) async =>
          (await _service.balanceChange(period)).openingAdded;
      expect(
        await added(ReportPeriod.month(YearMonth(2023, 6))),
        const Money(50000),
      );
      expect(await added(ReportPeriod.month(YearMonth(2024, 4))), Money.zero);
      expect(await added(ReportPeriod.calendarYear(2024)), const Money(-30000));
    },
  );

  test('net invested follows the SIP debits and the redemption', () async {
    Future<Money> invested(YearMonth month) async =>
        (await _service.balanceChange(ReportPeriod.month(month))).netInvested;
    expect(await invested(YearMonth(2024, 10)), const Money(2500000));
    expect(await invested(YearMonth(2024, 11)), const Money(500000));
  });

  test('the travel reimbursement is in July 2022', () async {
    final statement = await _service.incomeExpenditure(
      ReportPeriod.month(YearMonth(2022, 7)),
    );
    expect(statement.reimbursements.paise, greaterThanOrEqualTo(350000));
  });
}
