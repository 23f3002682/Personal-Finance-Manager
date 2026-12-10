import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/xirr.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:expense_manager/features/reports/domain/investments_report.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/services/investments_report_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';

final _today = LocalDate(2026, 12, 31);

typedef _Fixture = ({
  AppDatabase db,
  InvestmentRepository repo,
  ValuationService valuation,
  InvestmentsReportService service,
});

_Fixture _fixture(AppDatabase db) {
  final clock = FixedClock(DateTime.utc(2026, 12, 31), today: _today);
  final repo = InvestmentRepository(
    database: db,
    clock: clock,
    ids: SequentialIdGenerator(prefix: 'inv'),
  );
  final valuation = ValuationService(
    investments: repo,
    prices: PriceRepository(db),
  );
  return (
    db: db,
    repo: repo,
    valuation: valuation,
    service: InvestmentsReportService(
      investments: repo,
      valuation: valuation,
      clock: clock,
    ),
  );
}

Object? _x(XirrResult? r) => switch (r) {
  null => null,
  XirrRate(:final basisPoints, :final shortPeriod) => (
    basisPoints,
    shortPeriod,
  ),
  XirrNotAvailable(:final reason) => reason,
};

final _overflow = throwsA(
  isA<ReportException>().having(
    (e) => e.code,
    'code',
    ReportErrorCode.overflow,
  ),
);

void main() {
  group('hand-built', () {
    late _Fixture f;

    setUp(() async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedInstrumentCategories(db);
      f = _fixture(db);
    });

    Future<String> open(
      String categoryId,
      ValuationMethod method, {
      LocalDate? closedOn,
    }) async {
      final i = await f.repo.createInstrument(
        categoryId: categoryId,
        name: 'Synthetic $categoryId',
        valuationMethod: method,
      );
      final h = await f.repo.createHolding(
        instrumentId: i.id,
        openedOn: LocalDate(2024, 1, 1),
        closedOn: closedOn,
      );
      return h.id;
    }

    test('values, invests and rates each line from the records', () async {
      final fund = await open('equity_mf', ValuationMethod.nav);
      await f.repo.addTransaction(
        holdingId: fund,
        date: LocalDate(2024, 1, 2),
        type: InvestmentTxnType.buy,
        units: Units.tryParse('10'),
        amount: const Money(10000),
      );
      final instrumentId = (await f.repo.holding(fund))!.instrumentId;
      await f.db.customStatement(
        'INSERT INTO prices (instrument_id, date, price_micro, source) '
        "VALUES (?, '2024-03-01', ?, 'amfi')",
        [instrumentId, UnitPrice.tryParse('12.5')!.micro],
      );
      final loan = await open('loans_given', ValuationMethod.principal);
      await f.repo.addTransaction(
        holdingId: loan,
        date: LocalDate(2024, 1, 1),
        type: InvestmentTxnType.opening,
        amount: const Money(100000),
      );
      await open(
        'gold',
        ValuationMethod.manual,
        closedOn: LocalDate(2024, 2, 1),
      );

      final date = LocalDate(2024, 3, 31);
      final r = await f.service.report(date);
      expect(r.date, date);
      expect(r.holdings.map((l) => l.holdingId).toSet(), {fund, loan});
      final line = r.holdings.firstWhere((l) => l.holdingId == fund);
      expect(line.value.value, const Money(12500));
      expect(line.invested, const Money(10000));
      expect(line.gain, const Money(2500));
      expect(line.absoluteReturnBp, 2500);
      final flows = cashFlows(
        await f.repo.transactions(fund),
        onOrBefore: date,
      );
      expect(
        _x(line.xirr),
        _x(xirr(flows: flows, finalValue: const Money(12500), asOf: date)),
      );
      final loanLine = r.holdings.firstWhere((l) => l.holdingId == loan);
      expect(loanLine.xirr, isNull);
      expect(loanLine.assetClass, AssetClass.debt);
      expect(r.categories.map((c) => c.categoryId), [
        'equity_mf',
        'loans_given',
      ]);
      expect(r.value, const Money(112500));
      expect(_x(r.xirr), _x(line.xirr));
      expect(
        [for (final a in r.allocation) (a.assetClass, a.shareBp)],
        [(AssetClass.equity, 1111), (AssetClass.debt, 8889)],
      );
    });

    Future<void> buy(String holdingId, LocalDate date, int paise) =>
        f.repo.addTransaction(
          holdingId: holdingId,
          date: date,
          type: InvestmentTxnType.buy,
          units: Units.tryParse('10'),
          amount: Money(paise),
        );

    Future<void> sell(String holdingId, LocalDate date, int paise) =>
        f.repo.addTransaction(
          holdingId: holdingId,
          date: date,
          type: InvestmentTxnType.sell,
          units: Units.tryParse('10'),
          amount: Money(paise),
        );

    Future<List<Object?>> investedParity() async {
      final points = await f.service.portfolioGrowth(
        YearMonth(2024, 1),
        YearMonth(2024, 3),
      );
      return [
        for (final p in points) ...[
          p.invested,
          (await f.service.report(p.date)).invested,
        ],
      ];
    }

    Future<void> twoPlotsOf5e18() async {
      for (final _ in [1, 2]) {
        final plot = await open('real_estate', ValuationMethod.manual);
        await f.repo.addValuation(
          holdingId: plot,
          date: LocalDate(2024, 3, 1),
          value: const Money(5000000000000000000),
        );
      }
    }

    test('report: a 5e18 + 5e18 portfolio → overflow (ANA-1)', () async {
      await twoPlotsOf5e18();
      await expectLater(f.service.report(LocalDate(2024, 3, 31)), _overflow);
    });

    test('portfolioGrowth: a 5e18 + 5e18 portfolio → overflow', () async {
      await twoPlotsOf5e18();
      await expectLater(
        f.service.portfolioGrowth(YearMonth(2024, 2), YearMonth(2024, 3)),
        _overflow,
      );
    });

    test('portfolioGrowth invested = report invested after a profitable '
        'holding closes (ANA-2)', () async {
      final kept = await open('equity_mf', ValuationMethod.nav);
      await buy(kept, LocalDate(2024, 1, 2), 10000);
      final closed = await open(
        'equity_mf',
        ValuationMethod.nav,
        closedOn: LocalDate(2024, 2, 1),
      );
      await buy(closed, LocalDate(2024, 1, 2), 10000);
      await sell(closed, LocalDate(2024, 2, 1), 15000);
      const m20000 = Money(20000);
      const m10000 = Money(10000);
      expect(await investedParity(), [
        m20000, m20000, // Jan: both held.
        m10000, m10000, // Feb: the closed one's −5000 no longer counts.
        m10000, m10000,
      ]);
    });

    test('portfolioGrowth invested = report invested after a cost-incomplete '
        'holding closes (ANA-2)', () async {
      final kept = await open('equity_mf', ValuationMethod.nav);
      await buy(kept, LocalDate(2024, 1, 2), 10000);
      final closed = await open(
        'equity_mf',
        ValuationMethod.nav,
        closedOn: LocalDate(2024, 2, 1),
      );
      await f.repo.addTransaction(
        holdingId: closed,
        date: LocalDate(2024, 1, 1),
        type: InvestmentTxnType.opening,
        units: Units.tryParse('10'),
      );
      await sell(closed, LocalDate(2024, 2, 1), 12000);
      const m10000 = Money(10000);
      expect(await investedParity(), [
        null, null, // Jan: the held holding's cost is unknown.
        m10000, m10000, // Not null for ever once it is closed.
        m10000, m10000,
      ]);
    });

    test("another profile's holdings never count", () async {
      final mine = await open('equity_mf', ValuationMethod.nav);
      await buy(mine, LocalDate(2024, 1, 2), 10000);
      final instrumentId = (await f.repo.holding(mine))!.instrumentId;
      await f.db.customStatement(
        "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
      );
      await f.db.customStatement(
        'INSERT INTO holdings (id, owner_id, instrument_id, account_ref, '
        "opened_on) VALUES ('h-other', 'other', ?, '', '2024-01-01')",
        [instrumentId],
      );
      await f.db.customStatement(
        'INSERT INTO investment_txns (id, holding_id, date, type, units_micro, '
        'amount_paise, source, created_at, updated_at) VALUES (?, ?, ?, ?, '
        "?, ?, 'manual', ?, ?)",
        [
          't-other',
          'h-other',
          '2024-01-02',
          'buy',
          Units.tryParse('10')!.micro,
          70000,
          '2024-01-02T00:00:00.000Z',
          '2024-01-02T00:00:00.000Z',
        ],
      );
      await f.db.customStatement(
        'INSERT INTO prices (instrument_id, date, price_micro, source) '
        "VALUES (?, '2024-03-01', ?, 'amfi')",
        [instrumentId, UnitPrice.tryParse('12.5')!.micro],
      );
      final date = LocalDate(2024, 3, 31);
      final r = await f.service.report(date);
      expect(r.holdings.map((l) => l.holdingId), [mine]);
      expect(r.value, const Money(12500));
      expect(r.invested, const Money(10000));
      final growth = await f.service.portfolioGrowth(
        YearMonth(2024, 3),
        YearMonth(2024, 3),
      );
      expect(growth.single.value, const Money(12500));
      expect(growth.single.invested, const Money(10000));
    });

    test('report(tomorrow) → ArgumentError', () async {
      expect(() => f.service.report(_today.addDays(1)), throwsArgumentError);
      expect((await f.service.report(_today)).holdings, isEmpty);
    });

    test('holdingGrowth of an unknown id → notFound', () async {
      await expectLater(
        f.service.holdingGrowth(
          'no-such-holding',
          YearMonth(2024, 1),
          YearMonth(2024, 3),
        ),
        throwsA(
          isA<InvestmentException>().having(
            (e) => e.problem,
            'problem',
            InvestmentProblem.notFound,
          ),
        ),
      );
    });

    test('growth months after today → ArgumentError', () async {
      expect(
        () =>
            f.service.portfolioGrowth(YearMonth(2026, 12), YearMonth(2027, 1)),
        throwsArgumentError,
      );
    });
  });

  group('synthetic history', () {
    late _Fixture f;

    setUpAll(() async {
      final db = AppDatabase(NativeDatabase.memory());
      await seedSyntheticHistory(db);
      f = _fixture(db);
    });

    tearDownAll(() => f.db.close());

    test('the report on 2024-03-31 matches the portfolio valuation', () async {
      final d = LocalDate(2024, 3, 31);
      final r = await f.service.report(d);
      final p = await f.valuation.portfolioOn(d);
      expect(r.value, p.total.knownTotal);
      expect(r.hasUnknown, p.total.hasUnknown);
      expect(r.flags.unknownValues, p.total.hasUnknown);
      final stock = r.holdings.firstWhere(
        (l) => l.holdingId == 'syn-hold-stock',
      );
      expect(stock.costComplete, isFalse);
      expect(stock.invested, isNull);
      final loan = r.holdings.firstWhere((l) => l.holdingId == 'syn-hold-loan');
      expect(loan.categoryId, loansGivenCategoryId);
      expect(loan.value.value, const Money(100000000));
      expect(loan.xirr, isNull);
      expect(r.categories.map((c) => c.value).total, r.value);
      // The FD closed in 2022 is not held on the date.
      expect(
        r.holdings.map((l) => l.holdingId),
        isNot(contains('syn-hold-fd-old')),
      );
      expect(r.allocation.map((a) => a.value).total, r.value);
    });

    test('holdingGrowth of syn-hold-flexi, 2024-01..03', () async {
      final points = await f.service.holdingGrowth(
        'syn-hold-flexi',
        YearMonth(2024, 1),
        YearMonth(2024, 3),
      );
      final txns = await f.repo.transactions('syn-hold-flexi');
      expect(points.map((p) => p.date), [
        LocalDate(2024, 1, 31),
        LocalDate(2024, 2, 29),
        LocalDate(2024, 3, 31),
      ]);
      for (final p in points) {
        final v = await f.valuation.valueHolding('syn-hold-flexi', p.date);
        expect(p.value, v.value);
        expect(p.value, isNotNull);
        expect(p.stale, v.stale);
        expect(p.invested, netInvested(txns, onOrBefore: p.date));
      }
    });

    test('portfolioGrowth follows portfolioOn at each month end', () async {
      final points = await f.service.portfolioGrowth(
        YearMonth(2024, 1),
        YearMonth(2024, 3),
      );
      expect(points, hasLength(3));
      for (final p in points) {
        final total = (await f.valuation.portfolioOn(p.date)).total;
        expect(p.value, total.hasUnknown ? null : total.knownTotal);
        // syn-hold-stock has no known cost.
        expect(p.invested, isNull);
      }
    });
  });
}
