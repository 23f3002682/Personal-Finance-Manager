import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/budgets/data/budget_repository.dart';
import 'package:expense_manager/features/budgets/services/budget_service.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:expense_manager/features/networth/services/networth_change_service.dart';
import 'package:expense_manager/features/networth/services/networth_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/recurring/services/recurring_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/services/insight_service.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:expense_manager/features/reports/services/spending_service.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;
final _april = YearMonth(2024, 4);
final _ids = SequentialIdGenerator(prefix: 'ins');

FixedClock _clock(LocalDate today) =>
    FixedClock(DateTime.utc(today.year, today.month, today.day), today: today);

MonthlyInsightService _service(LocalDate today) {
  final clock = _clock(today);
  final queries = ReportQueries(_db);
  final imports = ImportRepository(_db, clock: clock, ids: _ids);
  final reports = ReportService(
    queries: queries,
    imports: imports,
    clock: clock,
  );
  final categories = CategoryRepository(database: _db, clock: clock, ids: _ids);
  final spending = SpendingService(
    queries: queries,
    reports: reports,
    categories: categories,
  );
  final investments = InvestmentRepository(
    database: _db,
    clock: clock,
    ids: _ids,
  );
  final prices = PriceRepository(_db);
  final valuation = ValuationService(investments: investments, prices: prices);
  return MonthlyInsightService(
    queries: queries,
    reports: reports,
    spending: spending,
    budgets: BudgetService(
      budgets: BudgetRepository(_db),
      spending: spending,
      categories: categories,
    ),
    netWorthChange: NetWorthChangeService(
      queries: queries,
      reports: reports,
      netWorth: NetWorthService(
        queries: queries,
        valuation: valuation,
        imports: imports,
        clock: clock,
      ),
      investments: investments,
      prices: prices,
      valuation: valuation,
      clock: clock,
    ),
    recurring: RecurringService(_db, clock: clock, ids: _ids),
    schedules: RecurringRepository(_db, clock: clock, ids: _ids),
    clock: clock,
  );
}

Future<MonthlyInsights> _insights([LocalDate? today]) =>
    _service(today ?? LocalDate(2024, 6, 30)).month(_april);

Future<void> _entry(
  String id,
  String date,
  int paise, {
  String kind = 'expense',
  String direction = 'debit',
  String? category,
  String? merchant,
}) => _db.customStatement(
  'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
  'direction, kind, category_id, merchant, owner_id, source, created_at, '
  "updated_at) VALUES (?, 'bank', ?, ?, ?, ?, ?, ?, 'default', 'manual', "
  '?, ?)',
  [
    id,
    date,
    paise,
    direction,
    kind,
    category,
    merchant,
    '${date}T12:00:00.000Z',
    '${date}T12:00:00.000Z',
  ],
);

Future<void> _income(String id, String date, int paise) =>
    _entry(id, date, paise, kind: 'income', direction: 'credit');

T _one<T extends Insight>(MonthlyInsights result, [String? key]) => result.shown
    .whereType<T>()
    .singleWhere((i) => key == null || i.sortKey == key);

Future<Map<String, int>> _rowCounts() async {
  final tables = await _db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' ORDER BY name",
      )
      .get();
  return {
    for (final t in tables)
      t.read<String>('name'):
          (await _db
                  .customSelect(
                    'SELECT COUNT(*) AS n FROM "${t.read<String>('name')}"',
                  )
                  .getSingle())
              .read<int>('n'),
  };
}

void main() {
  setUp(() async {
    _db = AppDatabase(NativeDatabase.memory());
    final clock = _clock(LocalDate(2024, 6, 30));
    await CategoryRepository(
      database: _db,
      clock: clock,
      ids: _ids,
    ).seedCategories();
    await seedInstrumentCategories(_db);
    await _db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
      "tracking, archived) VALUES ('bank', 'Bank', 'bank', 10000000, "
      "'2023-01-01', 'manual', 0)",
    );
  });
  tearDown(() => _db.close());

  group('month guard', () {
    test('a month whose last day is after today → ArgumentError', () {
      expect(_insights(LocalDate(2024, 4, 29)), throwsArgumentError);
    });

    test('last day == today → works', () async {
      final result = await _insights(LocalDate(2024, 4, 30));
      expect(result.month, _april);
    });

    test('month 0001-12 → ArgumentError', () {
      expect(
        _service(LocalDate(2024, 6, 30)).month(YearMonth(1, 12)),
        throwsArgumentError,
      );
    });
  });

  test('no entries at all → only netWorthSplit', () async {
    final result = await _insights();
    expect(result.shown.single, isA<NetWorthSplitInsight>());
    expect(result.hiddenCount, 0);
  });

  test('empty April with history → only netWorthSplit', () async {
    await _entry('h1', '2024-01-05', 10000, category: 'food', merchant: 'A');
    await _income('h2', '2024-02-05', 50000);
    final result = await _insights();
    expect(result.shown.single, isA<NetWorthSplitInsight>());
  });

  test('averages read Jan–Mar; children roll up into the parent', () async {
    // December is M−4: it must not move the average.
    await _entry('dec', '2023-12-10', 9000000, category: 'food_delivery');
    for (final (i, month) in ['01', '02', '03'].indexed) {
      await _entry('f$i', '2024-$month-10', 800000, category: 'food_delivery');
    }
    await _entry('apr', '2024-04-10', 1000000, category: 'restaurants');
    final up = _one<CategoryChangeInsight>(await _insights(), 'food');
    expect(up.code, InsightCode.categoryUp);
    expect(up.previousAverage, const Money(800000));
    expect(up.current, const Money(1000000));
  });

  test('savings rate of all four months from Income & Expenditure', () async {
    for (final month in ['01', '02', '03']) {
      await _income('i$month', '2024-$month-01', 1000000);
      await _entry('x$month', '2024-$month-02', 500000, category: 'rent');
    }
    await _income('i04', '2024-04-01', 1000000);
    await _entry('x04', '2024-04-02', 800000, category: 'rent');
    final s = _one<SavingsRateInsight>(await _insights());
    expect(s.currentBp, 2000);
    expect(s.previousAverageBp, 5000);
    expect(s.changeBp, -3000);
  });

  group('large transaction window (Oct–Mar) and month edges', () {
    Future<List<LargeTransactionInsight>> large() async =>
        (await _insights()).shown.whereType<LargeTransactionInsight>().toList();

    test(
      'a sample on M−6.firstDay counts; entry on M.lastDay checked',
      () async {
        await _entry('s1', '2023-10-01', 100000, category: 'fuel');
        await _entry('s2', '2023-11-15', 100000, category: 'fuel');
        await _entry('s3', '2024-03-31', 100000, category: 'fuel');
        await _entry('big', '2024-04-30', 1000000, category: 'fuel');
        expect((await large()).single.entryId, 'big');
      },
    );

    test('a sample dated M−7 is ignored', () async {
      await _entry('s1', '2023-09-30', 100000, category: 'fuel');
      await _entry('s2', '2023-11-15', 100000, category: 'fuel');
      await _entry('s3', '2024-03-31', 100000, category: 'fuel');
      await _entry('big', '2024-04-30', 1000000, category: 'fuel');
      expect(await large(), isEmpty);
    });

    test(
      'M.firstDay counts as new; the day after M.lastDay does not',
      () async {
        await _entry('h', '2024-01-05', 100, merchant: 'Old');
        await _entry('first', '2024-04-01', 100000, merchant: 'Edge');
        await _entry('after', '2024-05-01', 900000, merchant: 'Later');
        await _entry('bigAfter', '2024-05-01', 9000000, category: 'fuel');
        final result = await _insights();
        final merchants = result.shown.whereType<NewMerchantInsight>();
        expect(merchants.map((m) => m.merchant), ['Edge']);
        expect(result.shown.whereType<LargeTransactionInsight>(), isEmpty);
      },
    );
  });

  test(
    'budget: a template alone gives nothing; a planned month is used',
    () async {
      await _entry('h', '2024-01-05', 100);
      await _entry('b', '2024-04-05', 130000, category: 'food');
      final repo = BudgetRepository(_db);
      await repo.setTemplate('food', const Money(100000));
      expect((await _insights()).shown.whereType<BudgetInsight>(), isEmpty);
      await repo.setPlanned(_april, 'food', const Money(100000));
      final over = _one<BudgetInsight>(await _insights());
      expect(over.code, InsightCode.budgetOver);
      expect(over.rankAmount, const Money(30000));
    },
  );

  test('recurring: only a matched item with a different amount', () async {
    final schedules = RecurringRepository(
      _db,
      clock: _clock(LocalDate(2024, 6, 30)),
      ids: _ids,
    );
    Future<RecurringSchedule> schedule(String name, int day) =>
        schedules.create(
          name: name,
          type: ScheduleType.rent,
          dayOfMonth: day,
          accountId: 'bank',
          startMonth: YearMonth(2024, 1),
          amount: const Money(100000),
        );
    final changed = await schedule('Rent', 1);
    final same = await schedule('Gym', 2);
    final skipped = await schedule('Club', 3);
    await schedule('Pending', 4);
    await _entry('rent', '2024-04-01', 120000);
    await _entry('gym', '2024-04-02', 100000);
    await schedules.recordMatch(changed.id, _april, 'rent');
    await schedules.recordMatch(same.id, _april, 'gym');
    await schedules.skip(skipped.id, _april);
    final result = await _insights();
    final r = result.shown.whereType<RecurringChangedInsight>().single;
    expect(r.scheduleId, changed.id);
    expect(r.scheduleName, 'Rent');
    expect(r.expected, const Money(100000));
    expect(r.actual, const Money(120000));
    expect(r.difference, const Money(20000));
  });

  test('carries the month\'s flags', () async {
    await _entry('u', '2024-04-05', 1000, kind: 'unclassified');
    expect((await _insights()).flags.unclassifiedCount, 1);
  });

  group('valuation flags come from the net-worth change (F15-1)', () {
    InvestmentRepository repo() => InvestmentRepository(
      database: _db,
      clock: _clock(LocalDate(2024, 6, 30)),
      ids: _ids,
    );
    // One holding + transaction (+ price) on 2024-01-10, then April's flags.
    Future<void> expectFlag(
      bool Function(ReportFlags flags) flag,
      String category,
      ValuationMethod method,
      InvestmentTxnType type, {
      String? units,
      Money? amount,
      String? price,
    }) async {
      final fd = method == ValuationMethod.fdAccrual;
      final instrument = await repo().createInstrument(
        categoryId: category,
        name: 'Synthetic $category',
        valuationMethod: method,
      );
      final held = await repo().createHolding(
        instrumentId: instrument.id,
        openedOn: LocalDate(2024, 1, 10),
        rateBp: fd ? 700 : null,
        compounding: fd ? Compounding.quarterly : null,
        payout: fd ? FdPayout.cumulative : null,
        maturityDate: fd ? LocalDate(2025, 1, 10) : null,
      );
      await repo().addTransaction(
        holdingId: held.id,
        date: LocalDate(2024, 1, 10),
        type: type,
        units: units == null ? null : Units.tryParse(units),
        amount: amount,
      );
      if (price != null) {
        await _db.customStatement(
          'INSERT INTO prices (instrument_id, date, price_micro, source) '
          "VALUES (?, '2024-01-10', ?, 'amfi')",
          [instrument.id, UnitPrice.tryParse(price)!.micro],
        );
      }
      final flags = (await _insights()).flags;
      expect(flag(flags), isTrue);
      expect(flags.isClean, isFalse);
    }

    test('an unknown holding value → unknownValues', () async {
      await expectFlag(
        (f) => f.unknownValues,
        'stocks',
        ValuationMethod.price,
        InvestmentTxnType.opening,
        units: '5',
      );
    });
    test('a months-old price → staleValues', () async {
      await expectFlag(
        (f) => f.staleValues,
        'equity_mf',
        ValuationMethod.nav,
        InvestmentTxnType.buy,
        units: '10',
        amount: const Money(100000),
        price: '100',
      );
    });
    test('an FD accrual estimate → estimatedValues', () async {
      await expectFlag(
        (f) => f.estimatedValues,
        'fd',
        ValuationMethod.fdAccrual,
        InvestmentTxnType.buy,
        amount: const Money(100000),
      );
    });
  });

  test('never writes: every table\'s row count is unchanged', () async {
    await _entry('h', '2024-01-05', 100, category: 'food', merchant: 'A');
    await _entry('b', '2024-04-05', 130000, category: 'food', merchant: 'B');
    await BudgetRepository(_db).setTemplate('food', const Money(100000));
    final before = await _rowCounts();
    expect(before['budgets'], 0);
    expect(before['budget_templates'], isNotNull);
    await _insights();
    expect(await _rowCounts(), before);
  });
}
