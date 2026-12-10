import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/cas_import_errors.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

/// Apr–Sep: SIPs of 1 unit on 05-10, 06-10, 07-10 (closing 3 units), NAV on 09-30.
ParsedCas aprSep() => casOne(
  casScheme(
    closing: 3 * unit,
    txns: [
      casSip('2026-05-10', line: 11),
      casSip('2026-06-10', line: 12),
      casSip('2026-07-10', line: 13),
    ],
    navDate: '2026-09-30',
    nav: 55 * unit,
  ),
);

/// Apr–Oct: [aprSep] plus a SIP on 10-10 (closing 4 units), NAV on 10-31.
ParsedCas aprOct() => casOne(
  casScheme(
    closing: 4 * unit,
    txns: [
      casSip('2026-05-10', line: 11),
      casSip('2026-06-10', line: 12),
      casSip('2026-07-10', line: 13),
      casSip('2026-10-10', line: 14),
    ],
    navDate: '2026-10-31',
    nav: 56 * unit,
  ),
  end: '2026-10-31',
);

Matcher refusesCas(
  CasImportProblem problem, {
  InvestmentProblem? recordProblem,
}) => throwsA(
  isA<CasImportException>()
      .having((e) => e.problem, 'problem', problem)
      .having((e) => e.recordProblem, 'recordProblem', recordProblem),
);

void main() {
  late CasServiceFixture f;

  setUp(() async {
    f = await CasServiceFixture.create();
  });

  /// An unrelated manual fund with a buy and an amfi price.
  Future<void> storeManualFund() async {
    final instrument = await f.investments.createInstrument(
      categoryId: 'equity_mf',
      name: 'Synthetic manual fund',
      isin: synIsin3,
      valuationMethod: ValuationMethod.nav,
    );
    final holding = await f.investments.createHolding(
      instrumentId: instrument.id,
      accountRef: synFolio2,
      openedOn: d('2026-01-01'),
    );
    await f.investments.addTransaction(
      holdingId: holding.id,
      date: d('2026-02-01'),
      type: InvestmentTxnType.buy,
      units: const Units(unit),
      amount: const Money(5000),
    );
    await f.prices.upsertFeedPrice(
      instrumentId: instrument.id,
      date: d('2026-02-01'),
      price: const UnitPrice(50 * unit),
      source: PriceSource.amfi,
    );
  }

  Future<Holding> casHolding() async => (await f.investments.holdings())
      .singleWhere((h) => h.accountRef == synFolio);

  Future<List<Map<String, Object?>>> pricesRows() async => [
    for (final r
        in await f.db
            .customSelect('SELECT * FROM prices ORDER BY instrument_id, date')
            .get())
      r.data,
  ];

  test('commit then undo equals never happened; the same hash may be '
      'imported again', () async {
    await storeManualFund();
    final before = await f.dumpRecords();
    final result = await f.import(aprSep());
    expect(result.pricesInserted, 4);
    f.clock.advance(const Duration(hours: 2));
    await f.service.undo(result.batchId);
    expect(await f.dumpRecords(), before);
    final batch = (await f.batches.batch(result.batchId))!;
    expect(batch.status, CasBatchStatus.undone);
    expect(batch.undoneAt, f.clock.nowUtc());
    final again = await f.import(aprSep());
    expect(again.txnsCreated, 3);
  });

  test(
    'undo refuses while a later batch has rows after its period end',
    () async {
      final a = await f.import(aprSep());
      await f.import(aprOct(), hash: 2);
      final before = await f.dump();
      await expectLater(
        f.service.undo(a.batchId),
        refusesCas(CasImportProblem.laterBatchDepends),
      );
      expect(await f.dump(), before);
    },
  );

  test('undo the later batch, then the earlier: both succeed', () async {
    await storeManualFund();
    final before = await f.dumpRecords();
    final a = await f.import(aprSep());
    final afterA = await f.dumpRecords();
    final b = await f.import(aprOct(), hash: 2);
    await f.service.undo(b.batchId);
    expect(await f.dumpRecords(), afterA);
    await f.service.undo(a.batchId);
    expect(await f.dumpRecords(), before);
  });

  test(
    'undo refuses when later batch has its sole new row on A.periodEnd',
    () async {
      final a = await f.import(aprSep());
      final sep30 = casOne(
        casScheme(
          opening: 3 * unit,
          closing: 4 * unit,
          txns: [casSip('2026-09-30', line: 14)],
          navDate: '2026-10-31',
          nav: 56 * unit,
        ),
        start: '2026-09-30',
        end: '2026-10-31',
      );
      final b = await f.import(sep30, hash: 2);
      final before = await f.dump();
      await expectLater(
        f.service.undo(a.batchId),
        refusesCas(CasImportProblem.laterBatchDepends),
      );
      expect(await f.dump(), before);

      // Undoing B first, then A, succeeds.
      await f.service.undo(b.batchId);
      await f.service.undo(a.batchId);
    },
  );

  test('undo refuses when overlapping later-period batch has its sole new row '
      'inside A\'s period', () async {
    final a = await f.import(aprSep());
    final latePosted = casOne(
      casScheme(
        closing: 4 * unit,
        txns: [
          casSip('2026-05-10', line: 11),
          casSip('2026-06-10', line: 12),
          casSip('2026-07-10', line: 13),
          casSip('2026-08-15', line: 14),
        ],
        navDate: '2026-10-31',
        nav: 56 * unit,
      ),
      end: '2026-10-31',
    );
    final b = await f.import(latePosted, hash: 2);
    final before = await f.dump();
    await expectLater(
      f.service.undo(a.batchId),
      refusesCas(CasImportProblem.laterBatchDepends),
    );
    expect(await f.dump(), before);

    await f.service.undo(b.batchId);
    await f.service.undo(a.batchId);
  });

  test(
    'same periodEnd committed later (even with microsecond timestamp) blocks '
    'earlier batch without deadlocking undo(B) then undo(A)',
    () async {
      final firstCas = casOne(
        casScheme(
          closing: unit,
          txns: [casSip('2026-09-30', line: 11)],
          navDate: '2026-09-30',
          nav: 55 * unit,
        ),
      );
      final a = await f.import(firstCas);
      // 100 microseconds later: ISO text has 6 fractional digits (.000100Z < .000Z
      // as raw strings, so UTC DateTime comparison is exercised).
      f.clock.advance(const Duration(microseconds: 100));
      final secondCas = casOne(
        casScheme(
          closing: 2 * unit,
          txns: [
            casSip('2026-09-30', line: 11),
            casSip('2026-09-30', line: 12),
          ],
          navDate: '2026-09-30',
          nav: 55 * unit,
        ),
      );
      final b = await f.import(secondCas, hash: 2);
      final before = await f.dump();
      await expectLater(
        f.service.undo(a.batchId),
        refusesCas(CasImportProblem.laterBatchDepends),
      );
      expect(await f.dump(), before);

      await f.service.undo(b.batchId);
      await f.service.undo(a.batchId);
    },
  );

  test('a manual sell the CAS units cover → undoBreaksRecords(unitsNegative), '
      'nothing changed', () async {
    final result = await f.import(aprSep());
    await f.investments.addTransaction(
      holdingId: (await casHolding()).id,
      date: d('2026-10-15'),
      type: InvestmentTxnType.sell,
      units: const Units(2 * unit),
      amount: const Money(11000),
    );
    final before = await f.dump();
    await expectLater(
      f.service.undo(result.batchId),
      refusesCas(
        CasImportProblem.undoBreaksRecords,
        recordProblem: InvestmentProblem.unitsNegative,
      ),
    );
    expect(await f.dump(), before);
  });

  test('a manual buy on a CAS-created holding keeps the holding and its '
      'instrument', () async {
    final result = await f.import(aprSep());
    final holding = await casHolding();
    final manual = await f.investments.addTransaction(
      holdingId: holding.id,
      date: d('2026-10-15'),
      type: InvestmentTxnType.buy,
      units: const Units(unit),
      amount: const Money(5000),
    );
    await f.service.undo(result.batchId);
    expect(await f.investments.holding(holding.id), isNotNull);
    expect(await f.investments.instrument(holding.instrumentId), isNotNull);
    expect((await f.investments.transactions(holding.id)).map((t) => t.id), [
      manual.id,
    ]);
    // Its own cas prices still go.
    expect(await pricesRows(), isEmpty);
    expect(
      (await f.batches.batch(result.batchId))!.status,
      CasBatchStatus.undone,
    );
  });

  test('undo clears a whole link group: the manual charge linked with a CAS '
      'sip survives unlinked and the ledger entry is unchanged '
      '(TASK-086)', () async {
    final result = await f.import(aprSep());
    final holding = await casHolding();
    final casSip = (await f.investments.transactions(holding.id))
        .firstWhere((t) => t.date == d('2026-05-10'));
    final charge = await f.investments.addTransaction(
      holdingId: holding.id,
      date: d('2026-05-10'),
      type: InvestmentTxnType.charge,
      amount: const Money(50),
    );
    final entryPaise = casSip.amount!.paise + 50;
    await f.db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_date) VALUES '
      "('acc-bank', 'Bank', 'bank', '2026-01-01')",
    );
    await f.db.customStatement(
      'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
      'direction, kind, created_at, updated_at) VALUES '
      "('le-sip', 'acc-bank', '2026-05-10', $entryPaise, 'debit', "
      "'investment', '2026-05-10T00:00:00.000Z', '2026-05-10T00:00:00.000Z')",
    );
    await f.investments.linkLedgerEntry('le-sip', [casSip.id, charge.id]);
    final entryBefore = await f.db
        .customSelect("SELECT * FROM ledger_entries WHERE id = 'le-sip'")
        .getSingle();

    await f.service.undo(result.batchId);

    final rows = await f.db.select(f.db.investmentTxns).get();
    expect(rows.map((r) => r.id), [charge.id]);
    expect(rows.single.ledgerEntryId, isNull);
    expect(await f.investments.linkedTransactions('le-sip'), isEmpty);
    final entryAfter = await f.db
        .customSelect("SELECT * FROM ledger_entries WHERE id = 'le-sip'")
        .getSingle();
    expect(entryAfter.data, entryBefore.data);
  });

  test('a second manual holding on a CAS-created instrument keeps the '
      'instrument', () async {
    final result = await f.import(aprSep());
    final casHeld = await casHolding();
    final manual = await f.investments.createHolding(
      instrumentId: casHeld.instrumentId,
      accountRef: synFolio2,
      openedOn: d('2026-01-01'),
    );
    await f.service.undo(result.batchId);
    expect(await f.investments.holding(casHeld.id), isNull);
    expect(await f.investments.holding(manual.id), isNotNull);
    expect(await f.investments.instrument(casHeld.instrumentId), isNotNull);
  });

  test(
    'a cas price later replaced by an amfi price stays after undo',
    () async {
      final instrument = await f.investments.createInstrument(
        categoryId: 'equity_mf',
        name: 'Synthetic stored fund',
        isin: synIsin,
        valuationMethod: ValuationMethod.nav,
      );
      final result = await f.import(aprSep());
      expect(result.instrumentsCreated, 0);
      expect(await pricesRows(), hasLength(4));
      await f.prices.upsertFeedPrice(
        instrumentId: instrument.id,
        date: d('2026-06-10'),
        price: const UnitPrice(51 * unit),
        source: PriceSource.amfi,
      );
      await f.service.undo(result.batchId);
      expect(await pricesRows(), [
        {
          'instrument_id': instrument.id,
          'date': '2026-06-10',
          'price_micro': 51 * unit,
          'source': 'amfi',
        },
      ]);
      expect(await f.investments.instrument(instrument.id), isNotNull);
      expect(await f.investments.holdings(), isEmpty);
    },
  );

  test('an unknown batch → notFound', () async {
    await expectLater(
      f.service.undo('missing'),
      refusesCas(CasImportProblem.notFound),
    );
  });

  test('a second undo → alreadyUndone, nothing changed', () async {
    final result = await f.import(aprSep());
    await f.service.undo(result.batchId);
    final before = await f.dump();
    f.clock.advance(const Duration(hours: 1));
    await expectLater(
      f.service.undo(result.batchId),
      refusesCas(CasImportProblem.alreadyUndone),
    );
    expect(await f.dump(), before);
  });

  test('malformed evidence: rows deleted and batch undone, but created '
      'holdings, instruments and prices left in place', () async {
    final result = await f.import(aprSep());
    final holding = await casHolding();
    await f.db.customStatement(
      "UPDATE cas_batches SET evidence_json = '{}' WHERE id = ?",
      [result.batchId],
    );
    await f.service.undo(result.batchId);
    expect(await f.batches.txnsOfBatch(result.batchId), isEmpty);
    expect(await f.investments.transactions(holding.id), isEmpty);
    expect(await f.investments.holding(holding.id), isNotNull);
    expect(await f.investments.instrument(holding.instrumentId), isNotNull);
    expect(await pricesRows(), hasLength(4));
    expect(
      (await f.batches.batch(result.batchId))!.status,
      CasBatchStatus.undone,
    );
  });

  test(
    'abort on UPDATE cas_batches → undo throws, every table unchanged',
    () async {
      await storeManualFund();
      final result = await f.import(aprSep());
      await f.db.customStatement(
        'CREATE TRIGGER t_fail BEFORE UPDATE ON cas_batches '
        "BEGIN SELECT RAISE(ABORT, 'test'); END",
      );
      final before = await f.dump();
      await expectLater(f.service.undo(result.batchId), throwsA(anything));
      expect(await f.dump(), before);
    },
  );
}
