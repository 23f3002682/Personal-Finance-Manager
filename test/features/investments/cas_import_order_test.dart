import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/cas_import_errors.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/cas_plan.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

/// TASK-091: commit order = periodEnd order (D-060 a) and the shared
/// instrument kept at undo (D-060 b), through the service.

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

/// SIPs on 05-10 and 07-10 (closing 2 units), period 2026-04-01..[end].
ParsedCas _twoSips(String end) => casOne(
  casScheme(
    closing: 2 * unit,
    txns: [casSip('2026-05-10', line: 11), casSip('2026-07-10', line: 13)],
  ),
  end: end,
);

/// Apr–Aug: SIPs on 05-10, 06-10, 07-10 (closing 3 units).
ParsedCas _aprAug() => casOne(
  casScheme(
    closing: 3 * unit,
    txns: [
      casSip('2026-05-10', line: 11),
      casSip('2026-06-10', line: 12),
      casSip('2026-07-10', line: 13),
    ],
  ),
  end: '2026-08-31',
);

void main() {
  late CasServiceFixture f;

  setUp(() async {
    f = await CasServiceFixture.create();
  });

  Future<void> insertOtherProfile() => f.db.customStatement(
    "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
  );

  Future<void> insertOtherHolding(String instrumentId) => f.db.customStatement(
    'INSERT INTO holdings (id, owner_id, instrument_id, account_ref, '
    "opened_on) VALUES ('hold-other', 'other', ?, '', '2026-01-01')",
    [instrumentId],
  );

  Future<bool> otherHoldingExists() async =>
      (await f.db
              .customSelect("SELECT id FROM holdings WHERE id = 'hold-other'")
              .get())
          .isNotEmpty;

  Future<Holding> casHolding() async => (await f.investments.holdings())
      .singleWhere((h) => h.accountRef == synFolio);

  group('commit order = periodEnd order (D-060 a)', () {
    test('an older statement is blocked under a newer committed one; after '
        'undoing the newer one it commits', () async {
      final a = await f.import(_twoSips('2026-09-30'));
      final before = await f.dump();

      final review = await f.service.review(_aprAug(), fileHash: synHash(2));
      final scheme = review.plan.schemes.single;
      expect(scheme.status, CasSchemeStatus.blocked);
      expect(scheme.issues, [
        const CasIssue(CasIssueCode.periodEndBeforeCommittedBatch),
      ]);
      await expectLater(
        f.service.commit(review, categoryIdByIsin: const {}),
        throwsA(
          isA<CasImportException>().having(
            (e) => e.problem,
            'problem',
            CasImportProblem.nothingToCommit,
          ),
        ),
      );
      expect(await f.dump(), before);

      await f.service.undo(a.batchId);
      final again = await f.service.review(_aprAug(), fileHash: synHash(2));
      expect(again.plan.schemes.single.status, CasSchemeStatus.ready);
      final result = await f.import(_aprAug(), hash: 2);
      expect(result.txnsCreated, 3);
    });

    test('an equal periodEnd commits', () async {
      await f.import(_twoSips('2026-09-30'));
      final same = casOne(
        casScheme(
          closing: 3 * unit,
          txns: [
            casSip('2026-05-10', line: 11),
            casSip('2026-07-10', line: 13),
            casSip('2026-09-30', line: 14),
          ],
        ),
      );
      final result = await f.import(same, hash: 2);
      expect(result.txnsCreated, 1);
    });

    test('an undone batch leaves no cas rows, so it sets no bound', () async {
      final instrument = await f.investments.createInstrument(
        categoryId: 'equity_mf',
        name: 'Synthetic stored fund',
        isin: synIsin,
        valuationMethod: ValuationMethod.nav,
      );
      await f.investments.createHolding(
        instrumentId: instrument.id,
        accountRef: synFolio,
        openedOn: d('2026-01-01'),
      );
      final c = await f.import(_twoSips('2026-10-31'));
      await f.service.undo(c.batchId);
      expect((await f.batches.batch(c.batchId))!.status, CasBatchStatus.undone);

      final result = await f.import(_twoSips('2026-09-30'), hash: 2);
      expect(result.txnsCreated, 2);
    });
  });

  group('shared instrument at undo (D-060 b)', () {
    test('another profile\'s holding keeps the created instrument', () async {
      await insertOtherProfile();
      final result = await f.import(aprSep());
      final held = await casHolding();
      await insertOtherHolding(held.instrumentId);

      await f.service.undo(result.batchId);
      expect(
        (await f.batches.batch(result.batchId))!.status,
        CasBatchStatus.undone,
      );
      expect(await f.investments.holding(held.id), isNull);
      expect(await f.investments.instrument(held.instrumentId), isNotNull);
      expect(await otherHoldingExists(), isTrue);
    });

    test('no other holding: the created instrument is deleted', () async {
      final result = await f.import(aprSep());
      final held = await casHolding();
      await f.service.undo(result.batchId);
      expect(await f.investments.instrument(held.instrumentId), isNull);
    });
  });

  group('instrumentHasAnyHolding', () {
    test(
      'false without holdings, true with a default-profile holding',
      () async {
        final instrument = await f.investments.createInstrument(
          categoryId: 'equity_mf',
          name: 'Synthetic stored fund',
          isin: synIsin,
          valuationMethod: ValuationMethod.nav,
        );
        expect(
          await f.investments.instrumentHasAnyHolding(instrument.id),
          false,
        );
        await f.investments.createHolding(
          instrumentId: instrument.id,
          accountRef: synFolio,
          openedOn: d('2026-01-01'),
        );
        expect(
          await f.investments.instrumentHasAnyHolding(instrument.id),
          true,
        );
      },
    );

    test('true with only another profile\'s holding', () async {
      await insertOtherProfile();
      final instrument = await f.investments.createInstrument(
        categoryId: 'equity_mf',
        name: 'Synthetic stored fund',
        isin: synIsin,
        valuationMethod: ValuationMethod.nav,
      );
      await insertOtherHolding(instrument.id);
      expect(
        await f.investments.holdings(instrumentId: instrument.id),
        isEmpty,
      );
      expect(await f.investments.instrumentHasAnyHolding(instrument.id), true);
    });

    test('false for an unknown id', () async {
      expect(await f.investments.instrumentHasAnyHolding('missing'), false);
    });
  });
}
