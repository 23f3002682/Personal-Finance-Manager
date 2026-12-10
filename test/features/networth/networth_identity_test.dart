import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:expense_manager/features/networth/services/networth_change_service.dart';
import 'package:expense_manager/features/networth/services/networth_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/networth_change.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

late AppDatabase _db;
late NetWorthService _netWorth;
late NetWorthChangeService _service;

/// Test 3 on one period; returns the split for the coverage checks.
Future<NetWorthChange> _check(ReportPeriod period) async {
  final c = await _service.change(period);
  final market = c.market;
  if (market == null) {
    expect(c.flags.unknownValues, isTrue, reason: '$period');
    return c;
  }
  expect(c.unexplained, Money.zero, reason: '$period');
  expect(c.change, [c.saved, market, c.other!].total, reason: '$period');
  final opening = await _netWorth.at(period.from.addDays(-1));
  final closing = await _netWorth.at(period.to);
  expect(c.change, closing.netWorth - opening.netWorth, reason: '$period');
  return c;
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
    final queries = ReportQueries(_db);
    final imports = ImportRepository(
      _db,
      clock: clock,
      ids: SequentialIdGenerator(),
    );
    final investments = InvestmentRepository(
      database: _db,
      clock: clock,
      ids: SequentialIdGenerator(prefix: 'inv'),
    );
    final prices = PriceRepository(_db);
    final valuation = ValuationService(
      investments: investments,
      prices: prices,
    );
    _netWorth = NetWorthService(
      queries: queries,
      valuation: valuation,
      imports: imports,
      clock: clock,
    );
    _service = NetWorthChangeService(
      queries: queries,
      reports: ReportService(queries: queries, imports: imports, clock: clock),
      netWorth: _netWorth,
      investments: investments,
      prices: prices,
      valuation: valuation,
      clock: clock,
    );
  });
  tearDownAll(() => _db.close());

  test(
    'test 3: Δ net worth = Saved + Market + Other, every month and FY',
    () async {
      final months = <NetWorthChange>[];
      for (var i = 0; i < 60; i++) {
        months.add(
          await _check(ReportPeriod.month(YearMonth(2021, 4).addMonths(i))),
        );
      }
      final years = <NetWorthChange>[];
      for (var year = 2021; year <= 2025; year++) {
        years.add(
          await _check(
            ReportPeriod.financialYear(
              FinancialYear(startYear: year, startMonth: 4),
            ),
          ),
        );
      }

      // Not vacuous.
      final knownMonths = months.where((c) => c.market != null).toList();
      expect(knownMonths.length, greaterThanOrEqualTo(30));
      expect(
        years.where((c) => c.market != null).length,
        greaterThanOrEqualTo(2),
      );
      expect(knownMonths.any((c) => !c.openingAdded.isZero), isTrue);
      expect(knownMonths.any((c) => !c.investmentNotMatched.isZero), isTrue);
      final april2021 = months.first;
      expect(april2021.period, ReportPeriod.month(YearMonth(2021, 4)));
      expect(april2021.openingAdded.isZero, isFalse);
      final january2022 = months[9];
      expect(january2022.period, ReportPeriod.month(YearMonth(2022, 1)));
      expect(january2022.market, isNull);
      expect(january2022.flags.unknownValues, isTrue);
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
