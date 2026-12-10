import 'package:drift/drift.dart'
    show
        BatchedStatements,
        QueryExecutor,
        QueryInterceptor,
        ApplyInterceptor,
        TransactionExecutor;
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
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart' show refuses;

/// Records price reads and every write once [recording] is on.
final class _Spy extends QueryInterceptor {
  bool recording = false;
  final List<List<Object?>> priceReads = [];
  int writes = 0;
  int selects = 0;
  int selectsOutsideTransaction = 0;

  void _write() {
    if (recording) writes++;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (recording && statement.contains('"prices"')) priceReads.add(args);
    if (recording) {
      selects++;
      if (executor is! TransactionExecutor) selectsOutsideTransaction++;
    }
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runInsert(QueryExecutor e, String s, List<Object?> a) {
    _write();
    return super.runInsert(e, s, a);
  }

  @override
  Future<int> runUpdate(QueryExecutor e, String s, List<Object?> a) {
    _write();
    return super.runUpdate(e, s, a);
  }

  @override
  Future<int> runDelete(QueryExecutor e, String s, List<Object?> a) {
    _write();
    return super.runDelete(e, s, a);
  }

  @override
  Future<void> runCustom(QueryExecutor e, String s, List<Object?> a) {
    _write();
    return super.runCustom(e, s, a);
  }

  @override
  Future<void> runBatched(QueryExecutor e, BatchedStatements s) {
    _write();
    return super.runBatched(e, s);
  }
}

LocalDate _d(int m, int d) => LocalDate(2024, m, d);
Money _rs(int rupees) => Money(rupees * 100);

void main() {
  late _Spy spy;
  late AppDatabase db;
  late InvestmentRepository repo;
  late ValuationService service;

  setUp(() async {
    spy = _Spy();
    db = AppDatabase(NativeDatabase.memory().interceptWith(spy));
    addTearDown(db.close);
    await seedInstrumentCategories(db);
    repo = InvestmentRepository(
      database: db,
      clock: FixedClock(DateTime.utc(2026, 11, 20, 10)),
      ids: SequentialIdGenerator(prefix: 'inv'),
    );
    service = ValuationService(investments: repo, prices: PriceRepository(db));
  });

  Future<void> insertPrice(String instrumentId, LocalDate date, String price) =>
      db.customStatement(
        'INSERT INTO prices (instrument_id, date, price_micro, source) '
        "VALUES (?, ?, ?, 'amfi')",
        [instrumentId, date.toIso(), UnitPrice.tryParse(price)!.micro],
      );

  Future<Holding> open(
    String categoryId,
    ValuationMethod method, {
    LocalDate? closedOn,
    bool deposit = false,
  }) async {
    final i = await repo.createInstrument(
      categoryId: categoryId,
      name: 'Synthetic $categoryId ${method.name}',
      valuationMethod: method,
    );
    return repo.createHolding(
      instrumentId: i.id,
      openedOn: _d(1, 1),
      closedOn: closedOn,
      rateBp: deposit ? 725 : null,
      compounding: deposit ? Compounding.quarterly : null,
      payout: deposit ? FdPayout.cumulative : null,
      maturityDate: deposit ? LocalDate(2025, 1, 1) : null,
    );
  }

  group('portfolioOn', () {
    test('values every holding by its method and flags the total', () async {
      // nav fund with a stored price.
      final fund = await open('equity_mf', ValuationMethod.nav);
      await repo.addTransaction(
        holdingId: fund.id,
        date: _d(1, 2),
        type: InvestmentTxnType.buy,
        units: Units.tryParse('10'),
        amount: _rs(100),
      );
      await insertPrice(fund.instrumentId, _d(3, 1), '12.5');
      await insertPrice(fund.instrumentId, _d(3, 11), '99');
      // Stock without any price, with a priced sell.
      final stock = await open('stocks', ValuationMethod.price);
      await repo.addTransaction(
        holdingId: stock.id,
        date: _d(1, 5),
        type: InvestmentTxnType.buy,
        units: Units.tryParse('10'),
        price: UnitPrice.tryParse('100'),
        amount: _rs(1000),
      );
      await repo.addTransaction(
        holdingId: stock.id,
        date: _d(2, 1),
        type: InvestmentTxnType.sell,
        units: Units.tryParse('4'),
        price: UnitPrice.tryParse('150'),
        amount: _rs(600),
      );
      // PPF with a valuation and a later deposit; its stray price row must be ignored.
      final ppf = await open('ppf', ValuationMethod.manual);
      await repo.addValuation(
        holdingId: ppf.id,
        date: _d(2, 29),
        value: _rs(50000),
      );
      await repo.addTransaction(
        holdingId: ppf.id,
        date: _d(3, 5),
        type: InvestmentTxnType.sip,
        amount: _rs(10000),
      );
      await insertPrice(ppf.instrumentId, _d(3, 1), '1');
      // Loan given.
      final loan = await open('loans_given', ValuationMethod.principal);
      await repo.addTransaction(
        holdingId: loan.id,
        date: _d(1, 1),
        type: InvestmentTxnType.opening,
        amount: _rs(100000),
      );
      // Cumulative FD.
      final fd = await open('fd', ValuationMethod.fdAccrual, deposit: true);
      await repo.addTransaction(
        holdingId: fd.id,
        date: _d(1, 1),
        type: InvestmentTxnType.opening,
        amount: _rs(100000),
      );
      // A closed holding.
      final closed = await open(
        'equity_mf',
        ValuationMethod.nav,
        closedOn: _d(2, 15),
      );
      // A holding of an archived instrument in an archived category: unknown.
      final gold = await open('gold', ValuationMethod.price);
      await repo.addTransaction(
        holdingId: gold.id,
        date: _d(1, 3),
        type: InvestmentTxnType.opening,
        units: Units.tryParse('2'),
      );
      final goldInstrument = (await repo.instrument(gold.instrumentId))!;
      await repo.updateInstrument(
        Instrument(
          id: goldInstrument.id,
          categoryId: goldInstrument.categoryId,
          name: goldInstrument.name,
          valuationMethod: goldInstrument.valuationMethod,
          archived: true,
        ),
      );
      final goldCategory = (await repo.category('gold'))!;
      await repo.updateCategory(
        InstrumentCategory(
          id: goldCategory.id,
          name: goldCategory.name,
          assetClass: goldCategory.assetClass,
          archived: true,
        ),
      );

      spy.recording = true;
      final p = await service.portfolioOn(_d(3, 8));

      expect(p.date, _d(3, 8));
      final byId = {for (final h in p.holdings) h.holding.id: h};
      expect(
        byId.keys,
        unorderedEquals([
          fund.id,
          stock.id,
          ppf.id,
          loan.id,
          fd.id,
          closed.id,
          gold.id,
        ]),
      );
      expect(
        p.holdings.map((h) => h.holding.id),
        (await repo.holdings()).map((h) => h.id),
      );

      final fundValue = byId[fund.id]!.value;
      expect(fundValue.basis, ValueBasis.nav);
      expect(fundValue.value, const Money(12500));
      expect(fundValue.asOf, _d(3, 1));
      expect(fundValue.stale, isFalse);

      final stockValue = byId[stock.id]!.value;
      expect(stockValue.basis, ValueBasis.lastTransaction);
      expect(stockValue.value, _rs(900));
      expect(stockValue.stale, isTrue);

      final ppfValue = byId[ppf.id]!.value;
      expect(ppfValue.basis, ValueBasis.manual);
      expect(ppfValue.value, _rs(60000));
      expect(ppfValue.asOf, _d(2, 29));

      final loanValue = byId[loan.id]!.value;
      expect(loanValue.basis, ValueBasis.principal);
      expect(loanValue.value, _rs(100000));

      final fdValue = byId[fd.id]!.value;
      expect(fdValue.basis, ValueBasis.accrual);
      // 67 days: 10,000,000 × 725 × 67 ÷ 3,650,000 = 133,082.19 → 133,082.
      expect(fdValue.value, const Money(10133082));
      expect(fdValue.estimate, isTrue);

      expect(byId[closed.id]!.value.basis, ValueBasis.notHeld);
      expect(byId[closed.id]!.value.value, Money.zero);

      final goldValuation = byId[gold.id]!;
      expect(goldValuation.instrument.archived, isTrue);
      expect(goldValuation.value.basis, ValueBasis.unknown);
      expect(goldValuation.value.value, isNull);

      final t = p.total;
      expect(
        t.knownTotal,
        const Money(12500 + 90000 + 6000000 + 10000000 + 10133082),
      );
      expect(t.hasUnknown, isTrue);
      expect(t.unknownCount, 1);
      expect(t.categoriesWithUnknown, ['gold']);
      expect(t.byCategory, {
        'equity_mf': const Money(12500),
        'fd': const Money(10133082),
        'gold': Money.zero,
        'loans_given': _rs(100000),
        'ppf': _rs(60000),
        'stocks': _rs(900),
      });
      expect(t.hasStale, isTrue);
      expect(t.hasEstimate, isTrue);

      // Prices only for unit-valued instruments (the closed nav one too);
      // never for the PPF, loan or FD; no writes.
      final asked = spy.priceReads.map((args) => args.first).toList();
      expect(
        asked,
        unorderedEquals([
          fund.instrumentId,
          stock.instrumentId,
          closed.instrumentId,
          gold.instrumentId,
        ]),
      );
      expect(asked, isNot(contains(ppf.instrumentId)));
      expect(asked, isNot(contains(loan.instrumentId)));
      expect(asked, isNot(contains(fd.instrumentId)));
      expect(spy.writes, 0);
    });

    test('no holdings → empty portfolio, zero total', () async {
      spy.recording = true;
      final p = await service.portfolioOn(_d(3, 8));
      expect(p.holdings, isEmpty);
      expect(p.total.knownTotal, Money.zero);
      expect(p.total.hasUnknown, isFalse);
      expect(spy.writes, 0);
    });
  });

  group('portfolioOn audit E-08', () {
    test('every read happens inside one transaction', () async {
      final fund = await open('equity_mf', ValuationMethod.nav);
      await repo.addTransaction(
        holdingId: fund.id,
        date: _d(1, 2),
        type: InvestmentTxnType.buy,
        units: Units.tryParse('10'),
        amount: _rs(100),
      );
      await insertPrice(fund.instrumentId, _d(3, 1), '12.5');
      spy.recording = true;
      final p = await service.portfolioOn(_d(3, 8));
      expect(p.holdings.single.value.value, const Money(12500));
      expect(spy.selects, greaterThan(0));
      expect(spy.selectsOutsideTransaction, 0);
      expect(spy.writes, 0);
    });

    test(
      'two holdings of one nav instrument → one price read, same price',
      () async {
        final instrument = await repo.createInstrument(
          categoryId: 'equity_mf',
          name: 'Synthetic shared fund',
          valuationMethod: ValuationMethod.nav,
        );
        final first = await repo.createHolding(
          instrumentId: instrument.id,
          accountRef: 'folio-a',
          openedOn: _d(1, 1),
        );
        final second = await repo.createHolding(
          instrumentId: instrument.id,
          accountRef: 'folio-b',
          openedOn: _d(1, 1),
        );
        for (final (holding, units) in [(first, '10'), (second, '4')]) {
          await repo.addTransaction(
            holdingId: holding.id,
            date: _d(1, 2),
            type: InvestmentTxnType.buy,
            units: Units.tryParse(units),
            amount: _rs(100),
          );
        }
        await insertPrice(instrument.id, _d(3, 1), '12.5');
        spy.recording = true;
        final p = await service.portfolioOn(_d(3, 8));
        final byId = {for (final h in p.holdings) h.holding.id: h.value};
        expect(byId[first.id]!.value, const Money(12500));
        expect(byId[first.id]!.asOf, _d(3, 1));
        expect(byId[second.id]!.value, const Money(5000));
        expect(byId[second.id]!.asOf, _d(3, 1));
        expect(spy.priceReads, hasLength(1));
        expect(p.total.knownTotal, const Money(17500));
      },
    );

    test(
      'a missing price is read once and both holdings stay unknown',
      () async {
        final instrument = await repo.createInstrument(
          categoryId: 'equity_mf',
          name: 'Synthetic unpriced fund',
          valuationMethod: ValuationMethod.nav,
        );
        for (final ref in ['folio-a', 'folio-b']) {
          final h = await repo.createHolding(
            instrumentId: instrument.id,
            accountRef: ref,
            openedOn: _d(1, 1),
          );
          await repo.addTransaction(
            holdingId: h.id,
            date: _d(1, 2),
            type: InvestmentTxnType.buy,
            units: Units.tryParse('1'),
            amount: _rs(10),
          );
        }
        spy.recording = true;
        final p = await service.portfolioOn(_d(3, 8));
        expect(p.holdings.map((h) => h.value.basis), [
          ValueBasis.unknown,
          ValueBasis.unknown,
        ]);
        expect(spy.priceReads, hasLength(1));
      },
    );

    test('no holdings → empty portfolio inside a transaction', () async {
      spy.recording = true;
      final p = await service.portfolioOn(_d(3, 8));
      expect(p.holdings, isEmpty);
      expect(p.total.knownTotal, Money.zero);
      expect(spy.selectsOutsideTransaction, 0);
      expect(spy.writes, 0);
    });
  });

  group('valueHolding', () {
    test('values one holding with its stored price', () async {
      final fund = await open('equity_mf', ValuationMethod.nav);
      await repo.addTransaction(
        holdingId: fund.id,
        date: _d(1, 2),
        type: InvestmentTxnType.buy,
        units: Units.tryParse('2'),
        amount: _rs(20),
      );
      await insertPrice(fund.instrumentId, _d(3, 1), '11');
      spy.recording = true;
      final v = await service.valueHolding(fund.id, _d(3, 4));
      expect(v.value, _rs(22));
      expect(v.basis, ValueBasis.nav);
      expect(spy.priceReads, hasLength(1));
      expect(spy.writes, 0);
    });

    test(
      'works with no prices at all: a nav holding is unknown, not 0',
      () async {
        final fund = await open('equity_mf', ValuationMethod.nav);
        await repo.addTransaction(
          holdingId: fund.id,
          date: _d(1, 2),
          type: InvestmentTxnType.buy,
          units: Units.tryParse('2'),
          amount: _rs(20),
        );
        final v = await service.valueHolding(fund.id, _d(3, 4));
        expect(v.value, isNull);
        expect(v.basis, ValueBasis.unknown);
      },
    );

    test('never asks for a price for a unitless method', () async {
      final loan = await open('loans_given', ValuationMethod.principal);
      await repo.addTransaction(
        holdingId: loan.id,
        date: _d(1, 1),
        type: InvestmentTxnType.opening,
        amount: _rs(5000),
      );
      await insertPrice(loan.instrumentId, _d(2, 1), '1');
      spy.recording = true;
      final v = await service.valueHolding(loan.id, _d(3, 4));
      expect(v.value, _rs(5000));
      expect(spy.priceReads, isEmpty);
      expect(spy.writes, 0);
    });

    test('unknown id → notFound', () async {
      await expectLater(
        service.valueHolding('missing', _d(3, 4)),
        refuses(InvestmentProblem.notFound),
      );
    });
  });
}
