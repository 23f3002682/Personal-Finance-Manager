import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart';

LocalDate _d(int m, int d) => LocalDate(2026, m, d);

void main() {
  late RepoFixture f;

  setUp(() async {
    f = await RepoFixture.create();
  });

  Future<InvestmentTxn> buy(
    Holding h, {
    LocalDate? date,
    int units = 10000000,
    int paise = 100000,
    InvestmentTxnType type = InvestmentTxnType.buy,
  }) => f.repo.addTransaction(
    holdingId: h.id,
    date: date ?? _d(2, 1),
    type: type,
    units: Units(units),
    amount: Money(paise),
  );

  Future<void> insertCasTxn(String holdingId, String id) async {
    await f.db.customInsert(
      'INSERT INTO cas_batches (id, owner_id, file_hash, cas_type, '
      'period_start, period_end, status, created_at) VALUES '
      "('batch-1', 'default', '${'a' * 64}', 'rta', '2026-01-01', "
      "'2026-01-31', 'committed', '2026-02-01T00:00:00.000Z')",
    );
    await f.db.customInsert(
      'INSERT INTO investment_txns (id, holding_id, date, type, units_micro, '
      'amount_paise, source, cas_batch_id, created_at, updated_at) VALUES '
      "('$id', '$holdingId', '2026-02-01', 'buy', 5000000, 50000, 'cas', "
      "'batch-1', '2026-02-01T00:00:00.000Z', '2026-02-01T00:00:00.000Z')",
    );
  }

  group('transactions', () {
    test('a SIP on a nav holding reads back with identical values', () async {
      final h = await f.holding(ValuationMethod.nav);
      final added = await f.repo.addTransaction(
        holdingId: h.id,
        date: _d(2, 5),
        type: InvestmentTxnType.sip,
        units: const Units(12345678),
        price: const UnitPrice(48123400),
        amount: const Money(594123),
        note: 'monthly',
      );
      final read = (await f.repo.transactions(h.id)).single;
      expect(read.id, added.id);
      expect(read.date, _d(2, 5));
      expect(read.type, InvestmentTxnType.sip);
      expect(read.units!.micro, 12345678);
      expect(read.price!.micro, 48123400);
      expect(read.amount!.paise, 594123);
      expect(read.note, 'monthly');
      expect(read.source, TxnSource.manual);
      expect(read.casBatchId, isNull);
      expect(read.ledgerEntryId, isNull);
      expect(await f.logs(), isEmpty);
      final row = await f.db
          .customSelect('SELECT * FROM investment_txns')
          .get();
      expect(row.single.data['evidence_json'], '{}');
      expect(row.single.data['created_at'], row.single.data['updated_at']);
    });

    test('buy without units on nav is refused and writes nothing', () async {
      final h = await f.holding(ValuationMethod.nav);
      final before = await dumpInvestmentTables(f.db);
      await expectLater(
        f.repo.addTransaction(
          holdingId: h.id,
          date: _d(2, 1),
          type: InvestmentTxnType.buy,
          amount: const Money(100),
        ),
        throwsA(
          isA<InvestmentException>()
              .having(
                (e) => e.problem,
                'problem',
                InvestmentProblem.invalidTxnShape,
              )
              .having((e) => e.shape, 'shape', TxnShapeProblem.unitsRequired),
        ),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });

    test(
      'unknown holding is notFound; before openedOn is dateBeforeOpened',
      () async {
        await expectLater(
          f.repo.addTransaction(
            holdingId: 'nope',
            date: _d(2, 1),
            type: InvestmentTxnType.buy,
            units: const Units(1000000),
            amount: const Money(100),
          ),
          refuses(InvestmentProblem.notFound),
        );
        final h = await f.holding(ValuationMethod.nav, openedOn: _d(3, 1));
        await expectLater(
          buy(h, date: _d(2, 28)),
          refuses(InvestmentProblem.dateBeforeOpened),
        );
        expect(await f.repo.transactions(h.id), isEmpty);
      },
    );

    test('a sell larger than the units held is unitsNegative', () async {
      final h = await f.holding(ValuationMethod.nav);
      await buy(h, units: 10000000);
      await expectLater(
        buy(h, date: _d(3, 1), units: 12000000, type: InvestmentTxnType.sell),
        throwsA(
          isA<InvestmentException>()
              .having(
                (e) => e.problem,
                'problem',
                InvestmentProblem.unitsNegative,
              )
              .having((e) => e.date, 'date', _d(3, 1))
              .having((e) => e.units, 'units', const Units(-2000000)),
        ),
      );
      expect(await f.repo.transactions(h.id), hasLength(1));
    });

    test('a same-day sell and buy succeed in either order', () async {
      final a = await f.holding(ValuationMethod.nav);
      await buy(a, date: _d(2, 1), units: 10000000);
      await buy(
        a,
        date: _d(3, 1),
        units: 10000000,
        type: InvestmentTxnType.sell,
      );
      await buy(a, date: _d(3, 1), units: 5000000);
      expect(await f.repo.transactions(a.id), hasLength(3));

      // Sell first, covered by a buy of the same day that is added afterwards.
      final b = await f.holding(ValuationMethod.nav);
      await buy(b, date: _d(2, 1), units: 10000000);
      await buy(
        b,
        date: _d(3, 1),
        units: 10000000,
        type: InvestmentTxnType.sell,
      );
      await buy(b, date: _d(3, 1), units: 3000000);
      await buy(
        b,
        date: _d(3, 1),
        units: 3000000,
        type: InvestmentTxnType.sell,
      );
      expect(await f.repo.transactions(b.id), hasLength(4));
    });

    test('opening with a NULL amount on a price holding succeeds', () async {
      final h = await f.holding(ValuationMethod.price);
      final t = await f.repo.addTransaction(
        holdingId: h.id,
        date: _d(1, 1),
        type: InvestmentTxnType.opening,
        units: const Units(5000000),
      );
      expect((await f.repo.transactions(h.id)).single.amount, isNull);
      expect(t.amount, isNull);
    });

    test(
      'a loan opening with an amount on a principal holding succeeds',
      () async {
        final h = await f.holding(ValuationMethod.principal);
        await f.repo.addTransaction(
          holdingId: h.id,
          date: _d(1, 1),
          type: InvestmentTxnType.opening,
          amount: const Money(5000000),
        );
        expect((await f.repo.transactions(h.id)).single.amount!.paise, 5000000);
      },
    );

    test('update writes one edit audit row; created_at stays', () async {
      final h = await f.holding(ValuationMethod.nav);
      final t = await buy(h);
      final createdBefore =
          (await f.db
                  .customSelect(
                    'SELECT created_at, updated_at FROM investment_txns',
                  )
                  .get())
              .single
              .data;
      f.clock.advance(const Duration(hours: 1));
      await f.repo.updateTransaction(
        InvestmentTxn(
          id: t.id,
          holdingId: t.holdingId,
          date: t.date,
          type: t.type,
          units: t.units,
          amount: const Money(120000),
          source: TxnSource.manual,
          note: 'fixed',
        ),
      );
      final read = (await f.repo.transactions(h.id)).single;
      expect(read.amount!.paise, 120000);
      expect(read.note, 'fixed');
      final after =
          (await f.db
                  .customSelect(
                    'SELECT created_at, updated_at FROM investment_txns',
                  )
                  .get())
              .single
              .data;
      expect(after['created_at'], createdBefore['created_at']);
      expect(after['updated_at'], isNot(createdBefore['updated_at']));
      final logs = await f.logs();
      expect(logs, hasLength(1));
      expect(logs.single.entityType, 'investment_txn');
      expect(logs.single.action, 'edit');
      final previous =
          jsonDecode(logs.single.previousJson) as Map<String, dynamic>;
      expect(previous['amountPaise'], 100000);
    });

    test(
      'update cannot change the holding or the source; unknown is notFound',
      () async {
        final h = await f.holding(ValuationMethod.nav);
        final other = await f.holding(ValuationMethod.nav);
        final t = await buy(h);
        await expectLater(
          f.repo.updateTransaction(
            InvestmentTxn(
              id: t.id,
              holdingId: other.id,
              date: t.date,
              type: t.type,
              units: t.units,
              amount: t.amount,
              source: TxnSource.manual,
            ),
          ),
          refuses(InvestmentProblem.immutableField),
        );
        await insertCasTxn(h.id, 'cas-1');
        await expectLater(
          f.repo.updateTransaction(
            InvestmentTxn(
              id: t.id,
              holdingId: t.holdingId,
              date: t.date,
              type: t.type,
              units: t.units,
              amount: t.amount,
              source: TxnSource.cas,
              casBatchId: 'batch-1',
            ),
          ),
          refuses(InvestmentProblem.immutableField),
        );
        await expectLater(
          f.repo.updateTransaction(
            InvestmentTxn(
              id: 'nope',
              holdingId: h.id,
              date: t.date,
              type: t.type,
              units: t.units,
              amount: t.amount,
              source: TxnSource.manual,
            ),
          ),
          refuses(InvestmentProblem.notFound),
        );
        expect(await f.logs(), isEmpty);
      },
    );

    test('update or delete of a cas row is casRowReadOnly', () async {
      final h = await f.holding(ValuationMethod.nav);
      await insertCasTxn(h.id, 'cas-1');
      final before = await dumpInvestmentTables(f.db);
      final cas = (await f.repo.transactions(h.id)).single;
      await expectLater(
        f.repo.updateTransaction(
          InvestmentTxn(
            id: cas.id,
            holdingId: cas.holdingId,
            date: cas.date,
            type: cas.type,
            units: cas.units,
            amount: const Money(1),
            source: TxnSource.cas,
            casBatchId: cas.casBatchId,
          ),
        ),
        refuses(InvestmentProblem.casRowReadOnly),
      );
      await expectLater(
        f.repo.deleteTransaction(cas.id),
        refuses(InvestmentProblem.casRowReadOnly),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });

    test('update that breaks the set is refused and changes nothing', () async {
      final h = await f.holding(ValuationMethod.nav);
      final t = await buy(h, units: 10000000);
      await buy(
        h,
        date: _d(3, 1),
        units: 10000000,
        type: InvestmentTxnType.sell,
      );
      final before = await dumpInvestmentTables(f.db);
      await expectLater(
        f.repo.updateTransaction(
          InvestmentTxn(
            id: t.id,
            holdingId: t.holdingId,
            date: t.date,
            type: t.type,
            units: const Units(2000000),
            amount: t.amount,
            source: TxnSource.manual,
          ),
        ),
        refuses(InvestmentProblem.unitsNegative),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });

    test('deleting the buy that a later sell needs is refused', () async {
      final h = await f.holding(ValuationMethod.nav);
      final b = await buy(h, units: 10000000);
      await buy(
        h,
        date: _d(3, 1),
        units: 4000000,
        type: InvestmentTxnType.sell,
      );
      final before = await dumpInvestmentTables(f.db);
      await expectLater(
        f.repo.deleteTransaction(b.id),
        refuses(InvestmentProblem.unitsNegative),
      );
      expect(await dumpInvestmentTables(f.db), before);
      expect(await f.logs(), isEmpty);
    });

    test('a successful delete writes a delete audit row', () async {
      final h = await f.holding(ValuationMethod.nav);
      final t = await buy(h);
      await f.repo.deleteTransaction(t.id);
      expect(await f.repo.transactions(h.id), isEmpty);
      final logs = await f.logs();
      expect(logs, hasLength(1));
      expect(logs.single.entityType, 'investment_txn');
      expect(logs.single.action, 'delete');
      expect(logs.single.entityId, t.id);
      await expectLater(
        f.repo.deleteTransaction(t.id),
        refuses(InvestmentProblem.notFound),
      );
    });

    test(
      'onOrBefore includes the boundary; same-date rows order by id',
      () async {
        final h = await f.holding(ValuationMethod.nav);
        final x = await buy(h, date: _d(3, 1));
        final y = await buy(h, date: _d(3, 1));
        final early = await buy(h, date: _d(2, 1));
        final late = await buy(h, date: _d(4, 1));
        final all = (await f.repo.transactions(h.id)).map((t) => t.id).toList();
        expect(all, [
          early.id,
          ...([x.id, y.id]..sort()),
          late.id,
        ]);
        final upTo = await f.repo.transactions(h.id, onOrBefore: _d(3, 1));
        expect(upTo.map((t) => t.id), [
          early.id,
          ...([x.id, y.id]..sort()),
        ]);
        expect(
          (await f.repo.transactions(h.id, onOrBefore: _d(1, 31))),
          isEmpty,
        );
      },
    );

    test(
      'closed holdings and archived instruments still accept transactions',
      () async {
        final h = await f.holding(ValuationMethod.nav);
        await f.repo.updateHolding(
          Holding(
            id: h.id,
            instrumentId: h.instrumentId,
            accountRef: h.accountRef,
            openedOn: h.openedOn,
            closedOn: _d(3, 1),
          ),
        );
        final i = (await f.repo.instrument(h.instrumentId))!;
        await f.repo.updateInstrument(
          Instrument(
            id: i.id,
            categoryId: i.categoryId,
            name: i.name,
            valuationMethod: i.valuationMethod,
            archived: true,
          ),
        );
        await f.repo.addTransaction(
          holdingId: h.id,
          date: _d(4, 1),
          type: InvestmentTxnType.opening,
          units: const Units(1000000),
        );
        expect(await f.repo.transactions(h.id), hasLength(1));
      },
    );

    test('a refused add leaves the database identical', () async {
      final h = await f.holding(ValuationMethod.nav);
      await buy(h);
      final before = await dumpInvestmentTables(f.db);
      // The refusal happens before any write: no row and no log appear.
      // (Real mid-write rollback is covered in the rollback test file.)
      await expectLater(
        f.repo.addTransaction(
          holdingId: h.id,
          date: _d(2, 2),
          type: InvestmentTxnType.sell,
          units: const Units(99000000),
          amount: const Money(1),
        ),
        refuses(InvestmentProblem.unitsNegative),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });
  });

  group('a linked transaction is frozen (TASK-086)', () {
    late Holding h;
    late InvestmentTxn t;

    setUp(() async {
      h = await f.holding(ValuationMethod.nav);
      t = await buy(h);
      await f.db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_date) VALUES '
        "('acc-bank', 'Bank', 'bank', '2025-01-01')",
      );
      await f.db.customStatement(
        'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
        'direction, kind, created_at, updated_at) VALUES '
        "('le-1', 'acc-bank', '2026-02-01', 100000, 'debit', 'investment', "
        "'2026-01-01T00:00:00.000Z', '2026-01-01T00:00:00.000Z')",
      );
      await f.repo.linkLedgerEntry('le-1', [t.id]);
    });

    InvestmentTxn edited({
      LocalDate? date,
      InvestmentTxnType? type,
      Money? amount,
      Units? units,
      String? note,
      String? ledgerEntryId = 'le-1',
    }) => InvestmentTxn(
      id: t.id,
      holdingId: t.holdingId,
      date: date ?? t.date,
      type: type ?? t.type,
      units: units ?? t.units,
      price: t.price,
      amount: amount ?? t.amount,
      source: t.source,
      ledgerEntryId: ledgerEntryId,
      note: note ?? t.note,
    );

    test(
      'changing date, type or amount → txnLinked, nothing written',
      () async {
        for (final change in [
          edited(date: _d(2, 2)),
          edited(type: InvestmentTxnType.sip),
          edited(amount: const Money(100001)),
        ]) {
          final before = await dumpInvestmentTables(f.db);
          await expectLater(
            f.repo.updateTransaction(change),
            refuses(InvestmentProblem.txnLinked),
          );
          expect(await dumpInvestmentTables(f.db), before);
        }
      },
    );

    test('changing only the note or the units is allowed', () async {
      await f.repo.updateTransaction(edited(note: 'checked'));
      await f.repo.updateTransaction(
        edited(note: 'checked', units: const Units(20000000)),
      );
      final read = (await f.repo.transactions(h.id)).single;
      expect(read.note, 'checked');
      expect(read.units!.micro, 20000000);
      expect(read.ledgerEntryId, 'le-1');
    });

    test('changing ledgerEntryId directly stays immutableField', () async {
      await expectLater(
        f.repo.updateTransaction(edited(ledgerEntryId: null)),
        refuses(InvestmentProblem.immutableField),
      );
    });

    test('delete → txnLinked, nothing written', () async {
      final before = await dumpInvestmentTables(f.db);
      await expectLater(
        f.repo.deleteTransaction(t.id),
        refuses(InvestmentProblem.txnLinked),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });

    test('after unlink, update and delete work again', () async {
      await f.repo.unlinkLedgerEntry('le-1');
      final unlinked = edited(date: _d(2, 2), ledgerEntryId: null);
      await f.repo.updateTransaction(unlinked);
      expect((await f.repo.transactions(h.id)).single.date, _d(2, 2));
      await f.repo.deleteTransaction(t.id);
      expect(await f.repo.transactions(h.id), isEmpty);
    });
  });
}
