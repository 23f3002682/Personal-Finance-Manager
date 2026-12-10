import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart';

void main() {
  late RepoFixture f;

  setUp(() async {
    f = await RepoFixture.create();
  });

  group('holdings', () {
    test('create on an archived instrument is archivedInstrument', () async {
      final i = await f.instrument(ValuationMethod.nav);
      await f.repo.updateInstrument(
        Instrument(
          id: i.id,
          categoryId: i.categoryId,
          name: i.name,
          valuationMethod: ValuationMethod.nav,
          archived: true,
        ),
      );
      await expectLater(
        f.repo.createHolding(
          instrumentId: i.id,
          openedOn: LocalDate(2026, 1, 1),
        ),
        refuses(InvestmentProblem.archivedInstrument),
      );
      await expectLater(
        f.repo.createHolding(
          instrumentId: 'missing',
          openedOn: LocalDate(2026, 1, 1),
        ),
        refuses(InvestmentProblem.notFound),
      );
      expect(await f.repo.holdings(), isEmpty);
    });

    test('the account reference is trimmed', () async {
      final h = await f.holding(
        ValuationMethod.nav,
        accountRef: '  SYN-FD-1  ',
      );
      expect(h.accountRef, 'SYN-FD-1');
      expect((await f.repo.holding(h.id))!.accountRef, 'SYN-FD-1');
    });

    test(
      'duplicate (instrument, reference) is refused; others are fine',
      () async {
        final a = await f.instrument(ValuationMethod.nav, name: 'A');
        final b = await f.instrument(ValuationMethod.nav, name: 'B');
        final open = LocalDate(2026, 1, 1);
        await f.repo.createHolding(
          instrumentId: a.id,
          accountRef: 'F1',
          openedOn: open,
        );
        await expectLater(
          f.repo.createHolding(
            instrumentId: a.id,
            accountRef: ' F1 ',
            openedOn: open,
          ),
          refuses(InvestmentProblem.duplicateHolding),
        );
        await f.repo.createHolding(
          instrumentId: b.id,
          accountRef: 'F1',
          openedOn: open,
        );
        await f.repo.createHolding(instrumentId: a.id, openedOn: open);
        await expectLater(
          f.repo.createHolding(instrumentId: a.id, openedOn: open),
          refuses(InvestmentProblem.duplicateHolding),
        );
        expect(await f.repo.holdings(), hasLength(3));
      },
    );

    test('terms must fit the valuation method', () async {
      final open = LocalDate(2026, 1, 1);
      final fd = await f.instrument(ValuationMethod.fdAccrual, name: 'FD');
      await expectLater(
        f.repo.createHolding(instrumentId: fd.id, openedOn: open),
        throwsA(
          isA<InvestmentException>()
              .having(
                (e) => e.problem,
                'problem',
                InvestmentProblem.invalidTerms,
              )
              .having(
                (e) => e.terms,
                'terms',
                HoldingTermsProblem.termsRequired,
              ),
        ),
      );
      final nav = await f.instrument(ValuationMethod.nav, name: 'Nav');
      await expectLater(
        f.repo.createHolding(
          instrumentId: nav.id,
          openedOn: open,
          rateBp: 700,
          compounding: Compounding.quarterly,
          payout: FdPayout.cumulative,
        ),
        throwsA(
          isA<InvestmentException>().having(
            (e) => e.terms,
            'terms',
            HoldingTermsProblem.termsNotAllowed,
          ),
        ),
      );
      expect(await f.repo.holdings(), isEmpty);

      final loan = await f.instrument(ValuationMethod.principal, name: 'Loan');
      final made = await f.repo.createHolding(
        instrumentId: loan.id,
        openedOn: open,
        maturityDate: LocalDate(2027, 1, 1),
      );
      expect(made.maturityDate, LocalDate(2027, 1, 1));
      expect(made.hasTerms, isFalse);
    });

    test('FD terms round-trip through the database', () async {
      final h = await f.holding(ValuationMethod.fdAccrual);
      final read = (await f.repo.holding(h.id))!;
      expect(read.rateBp, 700);
      expect(read.compounding, Compounding.quarterly);
      expect(read.payout, FdPayout.cumulative);
      expect(read.maturityDate, LocalDate(2028, 1, 1));
    });

    test('update cannot change the instrument', () async {
      final h = await f.holding(ValuationMethod.nav);
      final other = await f.instrument(ValuationMethod.nav, name: 'Other');
      await expectLater(
        f.repo.updateHolding(
          Holding(
            id: h.id,
            instrumentId: other.id,
            accountRef: h.accountRef,
            openedOn: h.openedOn,
          ),
        ),
        refuses(InvestmentProblem.immutableField),
      );
      expect(await f.logs(), isEmpty);
    });

    test('update of an unknown holding is notFound', () async {
      final i = await f.instrument(ValuationMethod.nav);
      await expectLater(
        f.repo.updateHolding(
          Holding(
            id: 'nope',
            instrumentId: i.id,
            accountRef: '',
            openedOn: LocalDate(2026, 1, 1),
          ),
        ),
        refuses(InvestmentProblem.notFound),
      );
    });

    test(
      'update to a duplicate reference is refused; own reference is fine',
      () async {
        final i = await f.instrument(ValuationMethod.nav);
        final open = LocalDate(2026, 1, 1);
        final a = await f.repo.createHolding(
          instrumentId: i.id,
          accountRef: 'A',
          openedOn: open,
        );
        await f.repo.createHolding(
          instrumentId: i.id,
          accountRef: 'B',
          openedOn: open,
        );
        Holding withRef(String ref) => Holding(
          id: a.id,
          instrumentId: i.id,
          accountRef: ref,
          openedOn: open,
        );
        await expectLater(
          f.repo.updateHolding(withRef('B')),
          refuses(InvestmentProblem.duplicateHolding),
        );
        await f.repo.updateHolding(withRef('A'));
        expect(await f.logs(), hasLength(1));
      },
    );

    test('moving openedOn after a transaction is dateBeforeOpened, nothing '
        'changes', () async {
      final h = await f.holding(ValuationMethod.nav);
      await f.repo.addTransaction(
        holdingId: h.id,
        date: LocalDate(2026, 3, 1),
        type: InvestmentTxnType.buy,
        units: const Units(1000000),
        amount: const Money(100000),
      );
      final before = await dumpInvestmentTables(f.db);
      await expectLater(
        f.repo.updateHolding(
          Holding(
            id: h.id,
            instrumentId: h.instrumentId,
            accountRef: h.accountRef,
            openedOn: LocalDate(2026, 4, 1),
          ),
        ),
        refuses(InvestmentProblem.dateBeforeOpened),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });

    test(
      'a successful update writes one audit row with the old values',
      () async {
        final h = await f.holding(ValuationMethod.nav);
        await f.repo.updateHolding(
          Holding(
            id: h.id,
            instrumentId: h.instrumentId,
            accountRef: h.accountRef,
            openedOn: LocalDate(2026, 1, 5),
            closedOn: LocalDate(2026, 6, 1),
          ),
        );
        final logs = await f.logs();
        expect(logs, hasLength(1));
        expect(logs.single.entityType, 'holding');
        expect(logs.single.entityId, h.id);
        expect(logs.single.action, 'edit');
        final previous =
            jsonDecode(logs.single.previousJson) as Map<String, dynamic>;
        expect(previous['openedOn'], '2026-01-01');
        final read = (await f.repo.holding(h.id))!;
        expect(read.openedOn, LocalDate(2026, 1, 5));
        expect(read.closedOn, LocalDate(2026, 6, 1));
      },
    );

    test(
      'delete with a transaction or a valuation is holdingHasRecords',
      () async {
        final nav = await f.holding(ValuationMethod.nav);
        await f.repo.addTransaction(
          holdingId: nav.id,
          date: LocalDate(2026, 2, 1),
          type: InvestmentTxnType.buy,
          units: const Units(1000000),
          amount: const Money(100000),
        );
        final manual = await f.holding(ValuationMethod.manual);
        await f.repo.addValuation(
          holdingId: manual.id,
          date: LocalDate(2026, 2, 1),
          value: const Money(100000),
        );
        final before = await dumpInvestmentTables(f.db);
        await expectLater(
          f.repo.deleteHolding(nav.id),
          refuses(InvestmentProblem.holdingHasRecords),
        );
        await expectLater(
          f.repo.deleteHolding(manual.id),
          refuses(InvestmentProblem.holdingHasRecords),
        );
        expect(await dumpInvestmentTables(f.db), before);
      },
    );

    test('delete of an empty holding writes a delete audit row', () async {
      final h = await f.holding(ValuationMethod.nav);
      await f.repo.deleteHolding(h.id);
      expect(await f.repo.holding(h.id), isNull);
      final logs = await f.logs();
      expect(logs, hasLength(1));
      expect(logs.single.entityType, 'holding');
      expect(logs.single.action, 'delete');
      expect(logs.single.entityId, h.id);
      await expectLater(
        f.repo.deleteHolding(h.id),
        refuses(InvestmentProblem.notFound),
      );
    });

    test('deleting an empty holding clears a SIP schedule hint and keeps '
        'the schedule (TASK-087)', () async {
      final h = await f.holding(ValuationMethod.nav);
      await f.db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_date) '
        "VALUES ('acc-bank', 'Bank', 'bank', '2026-01-01')",
      );
      await f.db.customStatement(
        'INSERT INTO recurring_schedules (id, type, name, day_of_month, '
        'account_id, holding_id, start_month, created_at, updated_at) '
        "VALUES ('sched-sip', 'sip', 'SIP', 5, 'acc-bank', ?, '2026-01', "
        "'2026-01-01T00:00:00.000Z', '2026-01-01T00:00:00.000Z')",
        [h.id],
      );
      await f.repo.deleteHolding(h.id);
      expect(await f.repo.holding(h.id), isNull);
      final schedule = await f.db.select(f.db.recurringSchedules).getSingle();
      expect(schedule.id, 'sched-sip');
      expect(schedule.holdingId, isNull);
    });

    test(
      'includeClosed: false, instrument filter and (opened, id) order',
      () async {
        final a = await f.instrument(ValuationMethod.nav, name: 'A');
        final b = await f.instrument(ValuationMethod.nav, name: 'B');
        final late = await f.repo.createHolding(
          instrumentId: a.id,
          accountRef: 'late',
          openedOn: LocalDate(2026, 5, 1),
        );
        final closed = await f.repo.createHolding(
          instrumentId: a.id,
          accountRef: 'closed',
          openedOn: LocalDate(2026, 2, 1),
          closedOn: LocalDate(2026, 3, 1),
        );
        final other = await f.repo.createHolding(
          instrumentId: b.id,
          openedOn: LocalDate(2026, 2, 1),
        );
        expect((await f.repo.holdings()).map((h) => h.id), [
          closed.id,
          other.id,
          late.id,
        ]);
        expect((await f.repo.holdings(includeClosed: false)).map((h) => h.id), [
          other.id,
          late.id,
        ]);
        expect((await f.repo.holdings(instrumentId: b.id)).map((h) => h.id), [
          other.id,
        ]);
      },
    );

    test('a second profile\'s holding is invisible', () async {
      final i = await f.instrument(ValuationMethod.nav);
      await f.db.customInsert(
        "INSERT INTO profiles (id, name) VALUES ('p2', 'Second')",
      );
      await f.db.customInsert(
        'INSERT INTO holdings (id, owner_id, instrument_id, account_ref, '
        "opened_on) VALUES ('h-p2', 'p2', '${i.id}', '', '2026-01-01')",
      );
      expect(await f.repo.holdings(), isEmpty);
      expect(await f.repo.holding('h-p2'), isNull);
      await expectLater(
        f.repo.deleteHolding('h-p2'),
        refuses(InvestmentProblem.notFound),
      );
      await expectLater(
        f.repo.addTransaction(
          holdingId: 'h-p2',
          date: LocalDate(2026, 2, 1),
          type: InvestmentTxnType.buy,
          units: const Units(1000000),
          amount: const Money(100000),
        ),
        refuses(InvestmentProblem.notFound),
      );
    });
  });
}
