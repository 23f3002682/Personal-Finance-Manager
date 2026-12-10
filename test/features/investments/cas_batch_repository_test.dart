import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/cas_batch_repository.dart';
import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

void main() {
  late CasServiceFixture f;
  late CasBatchRepository repo;

  setUp(() async {
    f = await CasServiceFixture.create();
    repo = f.batches;
  });

  Future<String> insert({int hash = 1, String end = synEnd}) =>
      repo.insertBatch(
        fileHash: synHash(hash),
        casType: CasType.rta,
        periodStart: d(synStart),
        periodEnd: d(end),
      );

  Future<Holding> holding({
    String isin = synIsin,
    String folio = synFolio,
  }) async {
    final instrument = await f.investments.createInstrument(
      categoryId: 'equity_mf',
      name: 'Synthetic fund $isin',
      isin: isin,
      valuationMethod: ValuationMethod.nav,
    );
    return f.investments.createHolding(
      instrumentId: instrument.id,
      accountRef: folio,
      openedOn: d('2026-01-01'),
    );
  }

  PlannedCasTxn sip(String date, {int line = 10}) =>
      PlannedCasTxn.fromParsed(casSip(date, line: line));

  group('batches', () {
    test('insertBatch then batch() reads every field back', () async {
      final id = await insert();
      final b = await repo.batch(id);
      expect(b, isNotNull);
      expect(b!.id, id);
      expect(b.fileHash, synHash(1));
      expect(b.casType, CasType.rta);
      expect(b.periodStart, d(synStart));
      expect(b.periodEnd, d(synEnd));
      expect(b.status, CasBatchStatus.committed);
      expect(b.evidenceJson, '{}');
      expect(b.createdAt, f.clock.nowUtc());
      expect(b.createdAt.isUtc, isTrue);
      expect(b.undoneAt, isNull);
      expect(await repo.batch('missing'), isNull);
    });

    test(
      'hasCommitted: true while committed, false after markUndone',
      () async {
        expect(await repo.hasCommitted(synHash(1)), isFalse);
        final id = await insert();
        expect(await repo.hasCommitted(synHash(1)), isTrue);
        expect(await repo.hasCommitted(synHash(2)), isFalse);
        f.clock.advance(const Duration(hours: 1));
        await repo.markUndone(id);
        expect(await repo.hasCommitted(synHash(1)), isFalse);
        final b = await repo.batch(id);
        expect(b!.status, CasBatchStatus.undone);
        expect(b.undoneAt, f.clock.nowUtc());
      },
    );

    test('a second committed batch with the same hash violates cas_live_hash; '
        'allowed after the first is undone', () async {
      final first = await insert();
      await expectLater(insert(), throwsA(anything));
      await repo.markUndone(first);
      final second = await insert();
      expect(second, isNot(first));
      expect(await repo.hasCommitted(synHash(1)), isTrue);
    });

    test('batches(): created_at descending, then id descending', () async {
      final a = await insert(hash: 1); // cas-1
      final b = await insert(hash: 2); // cas-2, same created_at
      f.clock.advance(const Duration(minutes: 1));
      final c = await insert(hash: 3);
      expect((await repo.batches()).map((x) => x.id), [c, b, a]);
    });

    test('updateEvidence replaces the JSON', () async {
      final id = await insert();
      await repo.updateEvidence(id, '{"version":1}');
      expect((await repo.batch(id))!.evidenceJson, '{"version":1}');
    });

    test('updateEvidence/markUndone on an unknown id → StateError', () async {
      for (final call in [
        () => repo.updateEvidence('missing', '{}'),
        () => repo.markUndone('missing'),
      ]) {
        await expectLater(
          call(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'CAS batch not found.',
            ),
          ),
        );
      }
    });
  });

  group('cas rows', () {
    test('insertCasTxns writes source cas, the batch id and evidence, '
        'returns ids in order', () async {
      final h = await holding();
      final batchId = await insert();
      final opening = PlannedCasTxn(
        date: d('2026-03-31'),
        type: InvestmentTxnType.opening,
        units: const Units(2 * unit),
      );
      final ids = await repo.insertCasTxns(
        batchId: batchId,
        holdingId: h.id,
        rows: [opening, sip('2026-05-10', line: 7), sip('2026-05-10', line: 8)],
      );
      expect(ids, hasLength(3));
      final stored = {
        for (final r
            in await f.db.customSelect('SELECT * FROM investment_txns').get())
          r.data['id']: r.data,
      };
      expect(stored.keys.toSet(), ids.toSet());
      for (final id in ids) {
        expect(stored[id]!['source'], 'cas');
        expect(stored[id]!['cas_batch_id'], batchId);
        expect(stored[id]!['holding_id'], h.id);
        expect(stored[id]!['note'], '');
        expect(stored[id]!['created_at'], f.clock.nowUtc().toIso8601String());
        expect(stored[id]!['updated_at'], f.clock.nowUtc().toIso8601String());
      }
      expect(stored[ids[0]]!['evidence_json'], '{"derived":"opening"}');
      expect(stored[ids[0]]!['amount_paise'], isNull);
      expect(stored[ids[0]]!['type'], 'opening');
      expect(jsonDecode(stored[ids[1]]!['evidence_json']! as String), {
        'line': 7,
        'raw': synRawText,
      });
      expect(jsonDecode(stored[ids[2]]!['evidence_json']! as String), {
        'line': 8,
        'raw': synRawText,
      });
      expect(stored[ids[1]]!['units_micro'], unit);
      expect(stored[ids[1]]!['price_micro'], 50 * unit);
      expect(stored[ids[1]]!['amount_paise'], 5000);

      final read = await repo.txnsOfBatch(batchId);
      expect(read.map((t) => t.id), [ids[0], ids[1], ids[2]]);
      expect(read.every((t) => t.source == TxnSource.cas), isTrue);
      expect(read[1].amount, const Money(5000));
    });

    test('txnsOfBatch orders by holding, date, id', () async {
      final h2 = await holding(isin: synIsin2);
      final h1 = await holding(isin: synIsin3);
      final batchId = await insert();
      // h2 id sorts before h1 id ("cas-2" < "cas-4"); insert h1 first.
      final late1 = await repo.insertCasTxns(
        batchId: batchId,
        holdingId: h1.id,
        rows: [sip('2026-06-10'), sip('2026-05-10')],
      );
      final early2 = await repo.insertCasTxns(
        batchId: batchId,
        holdingId: h2.id,
        rows: [sip('2026-07-10')],
      );
      final read = await repo.txnsOfBatch(batchId);
      expect(h2.id.compareTo(h1.id), lessThan(0));
      expect(read.map((t) => t.id), [early2[0], late1[1], late1[0]]);
    });

    group('hasLaterCasTxns', () {
      late Holding h;
      late Holding other;
      late String a;
      late String b;

      setUp(() async {
        h = await holding();
        other = await holding(isin: synIsin2);
        a = await insert(hash: 1);
        b = await insert(hash: 2, end: '2026-10-31');
      });

      Future<bool> later(String after, {String? excluding}) =>
          repo.hasLaterCasTxns(
            holdingIds: {h.id},
            excludingBatchId: excluding ?? a,
            after: d(after),
          );

      test('a row dated `after` → false; `after + 1` → true', () async {
        await repo.insertCasTxns(
          batchId: b,
          holdingId: h.id,
          rows: [sip('2026-09-30')],
        );
        expect(await later('2026-09-30'), isFalse);
        expect(await later('2026-09-29'), isTrue);
      });

      test('the excluded batch is ignored', () async {
        await repo.insertCasTxns(
          batchId: a,
          holdingId: h.id,
          rows: [sip('2026-10-10')],
        );
        expect(await later('2026-09-30'), isFalse);
        expect(await later('2026-09-30', excluding: b), isTrue);
      });

      test('another holding is ignored', () async {
        await repo.insertCasTxns(
          batchId: b,
          holdingId: other.id,
          rows: [sip('2026-10-10')],
        );
        expect(await later('2026-09-30'), isFalse);
      });

      test('manual rows are ignored', () async {
        await f.investments.addTransaction(
          holdingId: h.id,
          date: d('2026-10-10'),
          type: InvestmentTxnType.buy,
          units: const Units(unit),
          amount: const Money(5000),
        );
        expect(await later('2026-09-30'), isFalse);
      });

      test('no holdings → false', () async {
        await repo.insertCasTxns(
          batchId: b,
          holdingId: h.id,
          rows: [sip('2026-10-10')],
        );
        expect(
          await repo.hasLaterCasTxns(
            holdingIds: const {},
            excludingBatchId: a,
            after: LocalDate(2000, 1, 1),
          ),
          isFalse,
        );
      });
    });

    test('deleteBatchTxns deletes only that batch\'s rows', () async {
      final h = await holding();
      final a = await insert(hash: 1);
      final b = await insert(hash: 2);
      await repo.insertCasTxns(
        batchId: a,
        holdingId: h.id,
        rows: [sip('2026-05-10'), sip('2026-06-10')],
      );
      final kept = await repo.insertCasTxns(
        batchId: b,
        holdingId: h.id,
        rows: [sip('2026-07-10')],
      );
      final manual = await f.investments.addTransaction(
        holdingId: h.id,
        date: d('2026-08-10'),
        type: InvestmentTxnType.buy,
        units: const Units(unit),
        amount: const Money(5000),
      );
      await repo.deleteBatchTxns(a);
      expect(await repo.txnsOfBatch(a), isEmpty);
      expect((await f.investments.transactions(h.id)).map((t) => t.id), [
        kept.single,
        manual.id,
      ]);
    });

    test(
      'clearLedgerLinks sets ledger_entry_id NULL on the batch rows only',
      () async {
        final h = await holding();
        final a = await insert(hash: 1);
        final b = await insert(hash: 2);
        final ofA = await repo.insertCasTxns(
          batchId: a,
          holdingId: h.id,
          rows: [sip('2026-05-10')],
        );
        final ofB = await repo.insertCasTxns(
          batchId: b,
          holdingId: h.id,
          rows: [sip('2026-06-10')],
        );
        // Synthetic link values without ledger rows: foreign keys off for the setup only.
        await f.db.customStatement('PRAGMA foreign_keys = OFF');
        await f.db.customStatement(
          "UPDATE investment_txns SET ledger_entry_id = 'le-' || id",
        );
        await f.db.customStatement('PRAGMA foreign_keys = ON');
        await repo.clearLedgerLinks(a);
        final links = {
          for (final r
              in await f.db
                  .customSelect(
                    'SELECT id, ledger_entry_id FROM investment_txns',
                  )
                  .get())
            r.data['id']: r.data['ledger_entry_id'],
        };
        expect(links[ofA.single], isNull);
        expect(links[ofB.single], 'le-${ofB.single}');
      },
    );
  });
}
