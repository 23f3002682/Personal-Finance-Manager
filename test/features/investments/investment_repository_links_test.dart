import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/ledger_links.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'investment_repo_test_helpers.dart';

const _stamp = '2026-01-01T00:00:00.000Z';

Matcher _refusesLink(LinkProblem link) => throwsA(
  isA<InvestmentException>()
      .having((e) => e.problem, 'problem', InvestmentProblem.ledgerLink)
      .having((e) => e.link, 'link', link),
);

void main() {
  late RepoFixture f;

  setUp(() async {
    f = await RepoFixture.create();
    await f.db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_date) VALUES '
      "('acc-bank', 'Bank', 'bank', '2025-01-01'), "
      "('acc-card', 'Card', 'creditCard', '2025-01-01')",
    );
  });

  Future<void> entry(
    String id, {
    String date = '2026-02-01',
    int paise = 100000,
    String direction = 'debit',
    String kind = 'investment',
    String account = 'acc-bank',
    String owner = 'default',
  }) => f.db.customStatement(
    'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
    'direction, kind, owner_id, created_at, updated_at) VALUES '
    "('$id', '$account', '$date', $paise, '$direction', '$kind', '$owner', "
    "'$_stamp', '$_stamp')",
  );

  Future<InvestmentTxn> add(
    Holding h, {
    LocalDate? date,
    InvestmentTxnType type = InvestmentTxnType.buy,
    int? paise = 100000,
  }) => f.repo.addTransaction(
    holdingId: h.id,
    date: date ?? LocalDate(2026, 2, 1),
    type: type,
    units: type.units == UnitEffect.none ? null : const Units(1000000),
    amount: paise == null ? null : Money(paise),
  );

  Future<String> dump() async => jsonEncode(await dumpInvestmentTables(f.db));

  group('linkLedgerEntry', () {
    test('links a group; linkedTransactions reads it by (date, id); '
        'one link audit row per transaction', () async {
      final h = await f.holding(ValuationMethod.nav);
      final later = await add(h, date: LocalDate(2026, 2, 3), paise: 60000);
      final early = await add(h, date: LocalDate(2026, 1, 30), paise: 40000);
      await entry('le-1');
      f.clock.set(DateTime.utc(2026, 11, 21, 9));
      await f.repo.linkLedgerEntry('le-1', [later.id, early.id]);

      final linked = await f.repo.linkedTransactions('le-1');
      expect(linked.map((t) => t.id), [early.id, later.id]);
      expect(linked.every((t) => t.ledgerEntryId == 'le-1'), isTrue);
      final rows = await f.db
          .customSelect('SELECT updated_at FROM investment_txns')
          .get();
      expect(rows.map((r) => r.data['updated_at']).toSet(), {
        '2026-11-21T09:00:00.000Z',
      });
      final logs = await f.logs();
      expect(logs.map((l) => l.action), ['link', 'link']);
      expect(logs.map((l) => l.entityType).toSet(), {'investment_txn'});
      expect(logs.map((l) => l.entityId).toSet(), {early.id, later.id});
      // The audit keeps the row as it was before the link.
      expect(
        logs
            .map(
              (l) =>
                  (jsonDecode(l.previousJson)
                      as Map<String, Object?>)['ledgerEntryId'],
            )
            .toSet(),
        {null},
      );
    });

    test('linkedTransactions is empty for an entry without links', () async {
      await entry('le-1');
      expect(await f.repo.linkedTransactions('le-1'), isEmpty);
    });

    test('a CAS row links', () async {
      final h = await f.holding(ValuationMethod.nav);
      await f.db.customStatement(
        'INSERT INTO cas_batches (id, owner_id, file_hash, cas_type, '
        'period_start, period_end, status, created_at) VALUES '
        "('batch-1', 'default', '${'a' * 64}', 'rta', '2026-01-01', "
        "'2026-01-31', 'committed', '$_stamp')",
      );
      await f.db.customStatement(
        'INSERT INTO investment_txns (id, holding_id, date, type, units_micro, '
        'amount_paise, source, cas_batch_id, created_at, updated_at) VALUES '
        "('cas-1', '${h.id}', '2026-02-01', 'buy', 5000000, 50000, 'cas', "
        "'batch-1', '$_stamp', '$_stamp')",
      );
      await entry('le-1', paise: 50000);
      await f.repo.linkLedgerEntry('le-1', ['cas-1']);
      expect((await f.repo.linkedTransactions('le-1')).single.id, 'cas-1');
    });

    group('refusals write nothing', () {
      late Holding h;
      late InvestmentTxn t1;

      setUp(() async {
        h = await f.holding(ValuationMethod.nav);
        t1 = await add(h);
        await entry('le-1');
      });

      Future<void> refused(
        Future<void> Function() call,
        Matcher matcher,
      ) async {
        final before = await dump();
        await expectLater(call, matcher);
        expect(await dump(), before);
      }

      test('no transaction ids → ledgerLink/noTransactions', () async {
        await refused(
          () => f.repo.linkLedgerEntry('le-1', const []),
          _refusesLink(LinkProblem.noTransactions),
        );
      });

      test('duplicate ids → ArgumentError with a fixed text', () async {
        await refused(
          () => f.repo.linkLedgerEntry('le-1', [t1.id, t1.id]),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Transaction ids must be distinct.',
            ),
          ),
        );
      });

      test('missing entry → notFound', () async {
        await refused(
          () => f.repo.linkLedgerEntry('nope', [t1.id]),
          refuses(InvestmentProblem.notFound),
        );
      });

      test('entry of another profile → notFound', () async {
        await f.db.customStatement(
          "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
        );
        await entry('le-other', owner: 'other');
        await refused(
          () => f.repo.linkLedgerEntry('le-other', [t1.id]),
          refuses(InvestmentProblem.notFound),
        );
      });

      test('entry that already has links → entryLinked', () async {
        final t2 = await add(h, paise: 100000);
        await f.repo.linkLedgerEntry('le-1', [t1.id]);
        await refused(
          () => f.repo.linkLedgerEntry('le-1', [t2.id]),
          refuses(InvestmentProblem.entryLinked),
        );
      });

      test('missing transaction → notFound', () async {
        await refused(
          () => f.repo.linkLedgerEntry('le-1', [t1.id, 'nope']),
          refuses(InvestmentProblem.notFound),
        );
      });

      test('transaction of another profile\'s holding → notFound', () async {
        await f.db.customStatement(
          "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
        );
        await f.db.customStatement(
          'INSERT INTO holdings (id, instrument_id, owner_id, account_ref, '
          "opened_on) VALUES ('hold-other', '${h.instrumentId}', 'other', '', "
          "'2026-01-01')",
        );
        await f.db.customStatement(
          'INSERT INTO investment_txns (id, holding_id, date, type, '
          'units_micro, amount_paise, source, created_at, updated_at) VALUES '
          "('itx-other', 'hold-other', '2026-02-01', 'buy', 1000000, 100000, "
          "'manual', '$_stamp', '$_stamp')",
        );
        await refused(
          () => f.repo.linkLedgerEntry('le-1', ['itx-other']),
          refuses(InvestmentProblem.notFound),
        );
      });

      test('transaction linked to another entry → txnLinked', () async {
        await entry('le-2');
        await f.repo.linkLedgerEntry('le-2', [t1.id]);
        await refused(
          () => f.repo.linkLedgerEntry('le-1', [t1.id]),
          refuses(InvestmentProblem.txnLinked),
        );
      });

      test('a group that breaks the rule → ledgerLink with its code', () async {
        await entry('le-odd', paise: 100001);
        await refused(
          () => f.repo.linkLedgerEntry('le-odd', [t1.id]),
          _refusesLink(LinkProblem.amount),
        );
        await entry(
          'le-card',
          account: 'acc-card',
          kind: 'income',
          direction: 'credit',
        );
        await refused(
          () => f.repo.linkLedgerEntry('le-card', [t1.id]),
          _refusesLink(LinkProblem.accountType),
        );
        await entry('le-expense', kind: 'expense');
        await refused(
          () => f.repo.linkLedgerEntry('le-expense', [t1.id]),
          _refusesLink(LinkProblem.entryKind),
        );
        await entry('le-late', date: '2026-02-09');
        await refused(
          () => f.repo.linkLedgerEntry('le-late', [t1.id]),
          _refusesLink(LinkProblem.dateWindow),
        );
      });

      test(
        'a later transaction failing a check leaves the first unlinked',
        () async {
          final t2 = await add(h, paise: 100000);
          await entry('le-2');
          await f.repo.linkLedgerEntry('le-2', [t2.id]);
          await refused(
            () => f.repo.linkLedgerEntry('le-1', [t1.id, t2.id]),
            refuses(InvestmentProblem.txnLinked),
          );
          expect(await f.repo.linkedTransactions('le-1'), isEmpty);
        },
      );
    });

    test(
      'failure in the middle rolls back the first link and its audit row',
      () async {
        final h = await f.holding(ValuationMethod.nav);
        final a = await add(h, paise: 40000);
        final b = await add(h, paise: 60000);
        await entry('le-1');
        final ids = [a.id, b.id]..sort();
        await f.db.customStatement(
          'CREATE TRIGGER t_fail BEFORE UPDATE ON investment_txns '
          "WHEN OLD.id = '${ids[1]}' BEGIN SELECT RAISE(ABORT, 'test'); END",
        );
        final before = await dump();
        await expectLater(
          () => f.repo.linkLedgerEntry('le-1', [a.id, b.id]),
          throwsA(isA<SqliteException>()),
        );
        expect(await dump(), before);
        expect(await f.repo.linkedTransactions('le-1'), isEmpty);
        expect(await f.logs(), isEmpty);
      },
    );
  });

  group('unlinkLedgerEntry', () {
    test(
      'clears every transaction of the group, audits each, keeps the entry',
      () async {
        final h = await f.holding(ValuationMethod.nav);
        final a = await add(h, paise: 40000);
        final b = await add(h, paise: 60000);
        await entry('le-1');
        await f.repo.linkLedgerEntry('le-1', [a.id, b.id]);
        final entryBefore = await f.db
            .customSelect("SELECT * FROM ledger_entries WHERE id = 'le-1'")
            .getSingle();
        f.clock.set(DateTime.utc(2026, 11, 22, 8));

        await f.repo.unlinkLedgerEntry('le-1');

        expect(await f.repo.linkedTransactions('le-1'), isEmpty);
        final rows = await f.db
            .customSelect(
              'SELECT ledger_entry_id, updated_at FROM investment_txns',
            )
            .get();
        expect(rows.map((r) => r.data['ledger_entry_id']).toSet(), {null});
        expect(rows.map((r) => r.data['updated_at']).toSet(), {
          '2026-11-22T08:00:00.000Z',
        });
        final unlinkLogs = (await f.logs()).where((l) => l.action == 'unlink');
        expect(unlinkLogs.map((l) => l.entityId).toSet(), {a.id, b.id});
        expect(
          unlinkLogs.map(
            (l) =>
                (jsonDecode(l.previousJson)
                    as Map<String, Object?>)['ledgerEntryId'],
          ),
          ['le-1', 'le-1'],
        );
        final entryAfter = await f.db
            .customSelect("SELECT * FROM ledger_entries WHERE id = 'le-1'")
            .getSingle();
        expect(entryAfter.data, entryBefore.data);
      },
    );

    test('no linked transaction → notFound, nothing written', () async {
      await entry('le-1');
      final before = await dump();
      await expectLater(
        () => f.repo.unlinkLedgerEntry('le-1'),
        refuses(InvestmentProblem.notFound),
      );
      expect(await dump(), before);
    });

    test('missing entry or another profile\'s entry → notFound', () async {
      await f.db.customStatement(
        "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
      );
      await entry('le-other', owner: 'other');
      await expectLater(
        () => f.repo.unlinkLedgerEntry('nope'),
        refuses(InvestmentProblem.notFound),
      );
      await expectLater(
        () => f.repo.unlinkLedgerEntry('le-other'),
        refuses(InvestmentProblem.notFound),
      );
    });
  });

  test('InvestmentException.toString carries only codes', () {
    expect(
      const InvestmentException(
        InvestmentProblem.ledgerLink,
        link: LinkProblem.amount,
      ).toString(),
      'InvestmentException(ledgerLink, amount)',
    );
  });
}
