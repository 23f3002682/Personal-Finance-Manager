import 'dart:convert';

import 'package:drift/drift.dart' show QueryRow, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/cas_batch_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/cas_evidence.dart';
import 'package:expense_manager/features/investments/domain/cas_import_errors.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/services/cas_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

/// Apr–Sep: SIPs of 1 unit on 05-10, 06-10, 07-10 (closing 3 units) and a NAV on [navDate].
ParsedCasScheme aprSep({
  String isin = synIsin,
  String name = synSchemeName,
  String navDate = '2026-09-30',
  int nav = 55 * unit,
}) => casScheme(
  name: name,
  isin: isin,
  closing: 3 * unit,
  txns: [
    casSip('2026-05-10', line: 11),
    casSip('2026-06-10', line: 12),
    casSip('2026-07-10', line: 13),
  ],
  navDate: navDate,
  nav: nav,
);

/// Apr–Oct: [aprSep] plus a SIP on 10-10 (closing 4 units).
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

Matcher refusesCas(CasImportProblem problem) => throwsA(
  isA<CasImportException>().having((e) => e.problem, 'problem', problem),
);

void main() {
  late CasServiceFixture f;

  setUp(() async {
    f = await CasServiceFixture.create();
  });

  Future<List<QueryRow>> rows(String table) =>
      f.db.customSelect('SELECT * FROM "$table" ORDER BY rowid').get();

  group('constructor and review', () {
    test('repositories on different databases → ArgumentError', () {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      addTearDown(
        () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false,
      );
      final other = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      expect(
        () => CasImportService(
          investments: f.investments,
          prices: PriceRepository(other),
          batches: f.batches,
        ),
        throwsArgumentError,
      );
      expect(
        () => CasImportService(
          investments: f.investments,
          prices: f.prices,
          batches: CasBatchRepository(
            database: other,
            clock: FixedClock(DateTime.utc(2026)),
            ids: SequentialIdGenerator(),
          ),
        ),
        throwsArgumentError,
      );
    });

    test('a bad file hash → ArgumentError', () async {
      final cas = casOne(aprSep());
      for (final hash in [
        synHash(1).substring(1),
        synHash(1).replaceFirst('0', 'A'),
        '${synHash(1)}0',
        '',
      ]) {
        await expectLater(
          f.service.review(cas, fileHash: hash),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Invalid file hash.',
            ),
          ),
        );
      }
    });

    test(
      'review writes nothing and plans against the stored records',
      () async {
        final before = await f.dump();
        final review = await f.service.review(
          casOne(aprSep()),
          fileHash: synHash(1),
        );
        expect(await f.dump(), before);
        expect(review.alreadyImported, isFalse);
        expect(review.fileHash, synHash(1));
        expect(review.plan.readyCount, 1);
        expect(review.plan.newInstrumentIsins, [synIsin]);
      },
    );

    test('alreadyImported: true after a commit of that hash, false after '
        'its undo', () async {
      final result = await f.import(casOne(aprSep()));
      final again = await f.service.review(
        casOne(aprSep()),
        fileHash: synHash(1),
      );
      expect(again.alreadyImported, isTrue);
      expect(
        (await f.service.review(
          casOne(aprSep()),
          fileHash: synHash(2),
        )).alreadyImported,
        isFalse,
      );
      await f.service.undo(result.batchId);
      final afterUndo = await f.service.review(
        casOne(aprSep()),
        fileHash: synHash(1),
      );
      expect(afterUndo.alreadyImported, isFalse);
    });
  });

  group('commit', () {
    test('first import of a new fund with opening 0', () async {
      final review = await f.service.review(
        casOne(aprSep()),
        fileHash: synHash(1),
      );
      final result = await f.service.commit(
        review,
        // Extra keys are ignored.
        categoryIdByIsin: {synIsin: 'debt_mf', synIsin2: 'equity_mf'},
      );
      expect(result.schemesCommitted, 1);
      expect(result.schemesBlocked, 0);
      expect(result.txnsCreated, 3);
      expect(result.instrumentsCreated, 1);
      expect(result.holdingsCreated, 1);
      expect(result.pricesInserted, 4);

      final instrument = (await f.investments.instruments()).single;
      expect(instrument.valuationMethod, ValuationMethod.nav);
      expect(instrument.categoryId, 'debt_mf');
      expect(instrument.isin, synIsin);
      expect(instrument.name, synSchemeName);
      expect(instrument.amfiCode, isNull);
      expect(instrument.symbol, isNull);

      final holding = (await f.investments.holdings()).single;
      expect(holding.instrumentId, instrument.id);
      expect(holding.accountRef, synFolio);
      expect(holding.openedOn, d('2026-05-10'));

      final txnRows = await rows('investment_txns');
      expect(txnRows, hasLength(3));
      for (final (i, r) in txnRows.indexed) {
        expect(r.data['source'], 'cas');
        expect(r.data['cas_batch_id'], result.batchId);
        expect(r.data['holding_id'], holding.id);
        expect(jsonDecode(r.data['evidence_json']! as String), {
          'line': 11 + i,
          'raw': synRawText,
        });
      }

      final batch = (await f.batches.batch(result.batchId))!;
      expect(batch.status, CasBatchStatus.committed);
      expect(batch.casType, CasType.rta);
      expect(batch.fileHash, synHash(1));
      expect(batch.periodStart, d(synStart));
      expect(batch.periodEnd, d(synEnd));
      final evidence = CasBatchEvidence.tryParse(batch.evidenceJson)!;
      expect(evidence.parserVersion, 'synthetic-1');
      expect(evidence.ready, 1);
      expect(evidence.nothingToDo, 0);
      expect(evidence.blocked, 0);
      expect(evidence.blockedSchemes, isEmpty);
      expect(evidence.txnsCreated, 3);
      expect(evidence.duplicatesSkipped, 0);
      expect(evidence.ignoredLines, 0);
      expect(evidence.createdInstrumentIds, [instrument.id]);
      expect(evidence.createdHoldingIds, [holding.id]);
      expect(evidence.insertedPrices, [
        (instrumentId: instrument.id, date: d('2026-09-30')),
        (instrumentId: instrument.id, date: d('2026-05-10')),
        (instrumentId: instrument.id, date: d('2026-06-10')),
        (instrumentId: instrument.id, date: d('2026-07-10')),
      ]);
      for (final secret in [synFolio, synIsin, synSchemeName, synRawText]) {
        expect(batch.evidenceJson.contains(secret), isFalse);
      }
    });

    test('ignoredLines counts the file and every scheme', () async {
      final cas = ParsedCas(
        periodStart: d(synStart),
        periodEnd: d(synEnd),
        parserVersion: 'synthetic-1',
        ignoredLines: 2,
        folios: [
          casFolio([
            ParsedCasScheme(
              name: synSchemeName,
              isin: synIsin,
              openingUnits: Units.zero,
              closingUnits: const Units(unit),
              txns: [casSip('2026-05-10')],
              ignoredLines: 3,
            ),
            // Blocked (no ISIN): its lines still count.
            ParsedCasScheme(
              name: synSchemeName2,
              openingUnits: Units.zero,
              closingUnits: Units.zero,
              txns: const [],
              ignoredLines: 4,
            ),
          ]),
        ],
      );
      final result = await f.import(cas);
      final evidence = CasBatchEvidence.tryParse(
        (await f.batches.batch(result.batchId))!.evidenceJson,
      )!;
      expect(evidence.ignoredLines, 9);
      expect(evidence.blockedSchemes, [
        (folio: 0, scheme: 1, issue: 'missingIsin'),
      ]);
    });

    test('first import with a non-zero opening derives an opening row '
        'without cost', () async {
      final result = await f.import(
        casOne(
          casScheme(
            opening: 2 * unit,
            closing: 3 * unit,
            txns: [casSip('2026-05-10')],
          ),
        ),
      );
      expect(result.txnsCreated, 2);
      final holding = (await f.investments.holdings()).single;
      expect(holding.openedOn, d('2026-03-31'));
      final txns = await f.investments.transactions(holding.id);
      expect(txns.first.type, InvestmentTxnType.opening);
      expect(txns.first.date, d('2026-03-31'));
      expect(txns.first.units, const Units(2 * unit));
      expect(txns.first.amount, isNull);
      expect(isCostComplete(txns), isFalse);
      expect(unitsOn(txns, d(synEnd)), const Units(3 * unit));
      final opening = (await rows('investment_txns'))
          .firstWhere((r) => r.data['type'] == 'opening');
      expect(opening.data['evidence_json'], '{"derived":"opening"}');
    });

    test('two folios of one new ISIN → one instrument, two holdings', () async {
      final result = await f.import(
        casFile([
          casFolio([aprSep()]),
          casFolio([aprSep()], folio: synFolio2),
        ]),
      );
      expect(result.instrumentsCreated, 1);
      expect(result.holdingsCreated, 2);
      expect(result.txnsCreated, 6);
      final instrument = (await f.investments.instruments()).single;
      final holdings = await f.investments.holdings();
      expect(holdings.map((h) => h.accountRef).toSet(), {synFolio, synFolio2});
      expect(holdings.every((h) => h.instrumentId == instrument.id), isTrue);
      // The second folio's prices are already there.
      expect(result.pricesInserted, 4);
    });

    test(
      'partial commit: a blocked scheme is recorded and left alone',
      () async {
        await f.import(casOne(aprSep()));
        final holding = (await f.investments.holdings()).single;
        final storedBefore = await f.investments.transactions(holding.id);
        final result = await f.import(
          casFile(
            [
              casFolio([
                // Stored units at 09-30 are 3, the file says 5: continuityGap.
                casScheme(
                  opening: 5 * unit,
                  closing: 6 * unit,
                  txns: [casSip('2026-11-10')],
                ),
                casScheme(
                  name: synSchemeName2,
                  isin: synIsin2,
                  closing: unit,
                  txns: [casSip('2026-11-10')],
                ),
              ]),
            ],
            start: '2026-10-01',
            end: '2026-12-31',
          ),
          hash: 2,
        );
        expect(result.schemesCommitted, 1);
        expect(result.schemesBlocked, 1);
        expect(result.txnsCreated, 1);
        final batch = (await f.batches.batch(result.batchId))!;
        expect(batch.status, CasBatchStatus.committed);
        final evidence = CasBatchEvidence.tryParse(batch.evidenceJson)!;
        expect(evidence.blockedSchemes, [
          (folio: 0, scheme: 0, issue: 'continuityGap'),
        ]);
        expect(evidence.ready, 1);
        expect(evidence.blocked, 1);
        final storedAfter = await f.investments.transactions(holding.id);
        expect(
          storedAfter.map((t) => t.id).toList(),
          storedBefore.map((t) => t.id).toList(),
        );
      },
    );

    test('the same file twice → alreadyImported, nothing written', () async {
      await f.import(casOne(aprSep()));
      final before = await f.dump();
      final review = await f.service.review(
        casOne(aprSep()),
        fileHash: synHash(1),
      );
      expect(review.alreadyImported, isTrue);
      await expectLater(
        f.service.commit(review),
        refusesCas(CasImportProblem.alreadyImported),
      );
      expect(await f.dump(), before);
    });

    test(
      'overlapping CAS adds only the new rows; units equal the closing',
      () async {
        await f.import(casOne(aprSep()));
        final result = await f.import(aprOct(), hash: 2);
        expect(result.txnsCreated, 1);
        expect(result.holdingsCreated, 0);
        expect(result.instrumentsCreated, 0);
        final holding = (await f.investments.holdings()).single;
        final txns = await f.investments.transactions(holding.id);
        expect(txns, hasLength(4));
        expect(txns.last.date, d('2026-10-10'));
        expect(txns.last.casBatchId, result.batchId);
        expect(unitsOn(txns, d('2026-10-31')), const Units(4 * unit));
        final evidence = CasBatchEvidence.tryParse(
          (await f.batches.batch(result.batchId))!.evidenceJson,
        )!;
        expect(evidence.duplicatesSkipped, 3);
        expect(evidence.createdHoldingIds, isEmpty);
      },
    );

    test(
      'identical content under a new hash → nothingToCommit, no batch',
      () async {
        await f.import(casOne(aprSep()));
        final before = await f.dump();
        await expectLater(
          f.import(casOne(aprSep()), hash: 2),
          refusesCas(CasImportProblem.nothingToCommit),
        );
        expect(await f.dump(), before);
        expect(await f.batches.batches(), hasLength(1));
      },
    );

    test('two identical purchases on one day are both stored; a re-import '
        'adds nothing', () async {
      final cas = casOne(
        casScheme(
          closing: 2 * unit,
          txns: [
            casSip('2026-05-10', line: 11),
            casSip('2026-05-10', line: 12),
          ],
        ),
      );
      final result = await f.import(cas);
      expect(result.txnsCreated, 2);
      final holding = (await f.investments.holdings()).single;
      expect(await f.investments.transactions(holding.id), hasLength(2));
      await expectLater(
        f.import(cas, hash: 2),
        refusesCas(CasImportProblem.nothingToCommit),
      );
      expect(await f.investments.transactions(holding.id), hasLength(2));
    });

    test(
      'a manual row added between review and commit → reviewStale',
      () async {
        await f.import(casOne(aprSep()));
        final holding = (await f.investments.holdings()).single;
        final review = await f.service.review(
          casOne(
            casScheme(
              opening: 3 * unit,
              closing: 4 * unit,
              txns: [casSip('2026-11-10')],
            ),
            start: '2026-10-01',
            end: '2026-12-31',
          ),
          fileHash: synHash(2),
        );
        expect(review.plan.readyCount, 1);
        await f.investments.addTransaction(
          holdingId: holding.id,
          date: d('2026-09-15'),
          type: InvestmentTxnType.buy,
          units: const Units(unit),
          amount: const Money(5000),
        );
        final before = await f.dump();
        await expectLater(
          f.service.commit(review),
          refusesCas(CasImportProblem.reviewStale),
        );
        expect(await f.dump(), before);
      },
    );

    test(
      'a new ISIN without a category → categoryRequired, nothing written',
      () async {
        final before = await f.dump();
        final review = await f.service.review(
          casOne(aprSep()),
          fileHash: synHash(1),
        );
        await expectLater(
          f.service.commit(review, categoryIdByIsin: {synIsin2: 'equity_mf'}),
          refusesCas(CasImportProblem.categoryRequired),
        );
        expect(await f.dump(), before);
      },
    );

    test(
      'an unknown category id fails in createInstrument and rolls back',
      () async {
        final before = await f.dump();
        final review = await f.service.review(
          casOne(aprSep()),
          fileHash: synHash(1),
        );
        await expectLater(
          f.service.commit(review, categoryIdByIsin: {synIsin: 'no_such'}),
          throwsA(
            isA<InvestmentException>().having(
              (e) => e.problem,
              'problem',
              InvestmentProblem.notFound,
            ),
          ),
        );
        expect(await f.dump(), before);
      },
    );

    test(
      'prices: NAV and row prices go in as cas; a stored amfi price is kept',
      () async {
        final instrument = await f.investments.createInstrument(
          categoryId: 'equity_mf',
          name: 'Synthetic stored fund',
          isin: synIsin,
          valuationMethod: ValuationMethod.nav,
        );
        await f.prices.upsertFeedPrice(
          instrumentId: instrument.id,
          date: d('2026-09-30'),
          price: const UnitPrice(54 * unit),
          source: PriceSource.amfi,
        );
        final result = await f.import(casOne(aprSep()));
        expect(result.instrumentsCreated, 0);
        expect(result.pricesInserted, 3);
        final stored = {
          for (final r in await rows('prices'))
            r.data['date']: (r.data['source'], r.data['price_micro']),
        };
        expect(stored, {
          '2026-09-30': ('amfi', 54 * unit),
          '2026-05-10': ('cas', 50 * unit),
          '2026-06-10': ('cas', 50 * unit),
          '2026-07-10': ('cas', 50 * unit),
        });
      },
    );

    test('prices of a nothingToDo scheme are cached too', () async {
      await f.import(casOne(aprSep()));
      final result = await f.import(
        casFile([
          casFolio([aprSep(navDate: '2026-09-29', nav: 54 * unit)]),
          casFolio([
            casScheme(
              name: synSchemeName2,
              isin: synIsin2,
              closing: unit,
              txns: [casSip('2026-08-10')],
            ),
          ], folio: synFolio2),
        ]),
        hash: 2,
      );
      expect(result.schemesCommitted, 1);
      // 09-29 for the nothingToDo fund, 08-10 for the new one.
      expect(result.pricesInserted, 2);
      final evidence = CasBatchEvidence.tryParse(
        (await f.batches.batch(result.batchId))!.evidenceJson,
      )!;
      expect(evidence.nothingToDo, 1);
      final first = (await f.investments.instruments()).firstWhere(
        (i) => i.isin == synIsin,
      );
      expect(evidence.insertedPrices.first, (
        instrumentId: first.id,
        date: d('2026-09-29'),
      ));
    });
  });

  group('one transaction (fault injection)', () {
    late Map<String, List<Map<String, Object?>>> before;

    setUp(() async {
      // Manual data stored first, so the rollback has rows to protect.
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
      before = await f.dump();
    });

    Future<void> failBeforeInsert(String table, {String when = ''}) =>
        f.db.customStatement(
          'CREATE TRIGGER t_fail BEFORE INSERT ON $table $when '
          "BEGIN SELECT RAISE(ABORT, 'test'); END",
        );

    test('abort on INSERT INTO cas_batches', () async {
      await failBeforeInsert('cas_batches');
      await expectLater(f.import(casOne(aprSep())), throwsA(anything));
      expect(await f.dump(), before);
    });

    test('abort on the third cas row insert', () async {
      await failBeforeInsert(
        'investment_txns',
        when: "WHEN (SELECT count(*) FROM investment_txns WHERE source = 'cas') >= 2",
      );
      await expectLater(f.import(casOne(aprSep())), throwsA(anything));
      expect(await f.dump(), before);
    });

    test('abort on INSERT INTO prices', () async {
      await failBeforeInsert('prices');
      await expectLater(f.import(casOne(aprSep())), throwsA(anything));
      expect(await f.dump(), before);
    });

    test('post-condition: stored units differ from the closing → '
        'postConditionFailed', () async {
      await f.db.customStatement(
        'CREATE TRIGGER t_units AFTER INSERT ON investment_txns '
        "WHEN NEW.source = 'cas' AND NEW.type = 'sip' "
        'BEGIN UPDATE investment_txns SET units_micro = units_micro + 1 '
        'WHERE id = NEW.id; END',
      );
      await expectLater(
        f.import(casOne(aprSep())),
        refusesCas(CasImportProblem.postConditionFailed),
      );
      expect(await f.dump(), before);
    });

    test('post-condition: stored units overflowing 64-bit → '
        'postConditionFailed', () async {
      await f.db.customStatement(
        'CREATE TRIGGER t_overflow AFTER INSERT ON investment_txns '
        "WHEN NEW.source = 'cas' AND NEW.type = 'sip' "
        'BEGIN UPDATE investment_txns SET units_micro = 9000000000000000000 '
        'WHERE id = NEW.id; END',
      );
      await expectLater(
        f.import(casOne(aprSep())),
        refusesCas(CasImportProblem.postConditionFailed),
      );
      expect(await f.dump(), before);
    });
  });
}
