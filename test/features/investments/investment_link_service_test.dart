import 'package:drift/drift.dart' show OrderingTerm;
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/ledger_links.dart';
import 'package:expense_manager/features/investments/services/investment_link_service.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'investment_repo_test_helpers.dart';

const _stamp = '2026-01-01T00:00:00.000Z';
const _day = '2026-03-10';

void main() {
  late RepoFixture f;
  late InvestmentLinkService service;
  late String holdA;
  late String holdB;

  setUp(() async {
    f = await RepoFixture.create();
    service = InvestmentLinkService(
      db: f.db,
      investments: f.repo,
      writer: ImportedLedgerWriter(f.db, clock: f.clock, ids: f.ids),
    );
    await f.db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_date, archived) VALUES '
      "('acc-bank', 'Bank', 'bank', '2025-01-01', 0), "
      "('acc-card', 'Card', 'creditCard', '2025-01-01', 0), "
      "('acc-old', 'Old', 'bank', '2025-01-01', 1)",
    );
    await f.db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await f.db.customStatement(
      'INSERT INTO import_batches (id, account_id, file_hash, status, '
      'reconcile_status, committed_at, created_at) VALUES '
      "('batch-ok', 'acc-bank', 'hash-ok', 'committed', 'reconciled', "
      "'$_stamp', '$_stamp'), "
      "('batch-staged', 'acc-bank', 'hash-staged', 'staged', 'pending', "
      "NULL, '$_stamp')",
    );
    holdA = (await f.holding(ValuationMethod.nav)).id;
    holdB = (await f.holding(ValuationMethod.nav)).id;
  });

  Future<void> entry(
    String id, {
    String date = _day,
    int paise = 500000,
    String direction = 'debit',
    String kind = 'investment',
    String account = 'acc-bank',
    String owner = 'default',
    String? batch,
  }) => f.db.customStatement(
    'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
    'direction, kind, owner_id, source, import_batch_id, created_at, '
    'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      id,
      account,
      date,
      paise,
      direction,
      kind,
      owner,
      batch == null ? 'manual' : 'import',
      batch,
      _stamp,
      _stamp,
    ],
  );

  Future<void> txn(
    String id,
    String holding, {
    String date = _day,
    String type = 'sip',
    int? paise = 500000,
    int? units = 1000000,
    String? linkedTo,
  }) => f.db.customStatement(
    'INSERT INTO investment_txns (id, holding_id, date, type, units_micro, '
    'amount_paise, source, ledger_entry_id, created_at, updated_at) '
    "VALUES (?, ?, ?, ?, ?, ?, 'manual', ?, ?, ?)",
    [id, holding, date, type, units, paise, linkedTo, _stamp, _stamp],
  );

  Future<String> otherProfileHolding() async {
    final instrument = await f.instrument(
      ValuationMethod.nav,
      name: 'Other instrument',
    );
    await f.db.customStatement(
      'INSERT INTO holdings (id, owner_id, instrument_id, account_ref, '
      "opened_on) VALUES ('hold-other', 'other', ?, '', '2026-01-01')",
      [instrument.id],
    );
    return 'hold-other';
  }

  Future<LedgerRow> ledgerRow(String id) => (f.db.select(
    f.db.ledgerEntries,
  )..where((t) => t.id.equals(id))).getSingle();

  Future<String?> linkOf(String txnId) async => (await (f.db.select(
    f.db.investmentTxns,
  )..where((t) => t.id.equals(txnId))).getSingle()).ledgerEntryId;

  Future<int> logCount() async => (await f.logs()).length;

  group('suggestions', () {
    test('no unlinked cash txns: empty', () async {
      await entry('e1');
      expect(await service.suggestions(), isEmpty);
    });

    test('ignores linked items, archived and card accounts, other profiles, '
        'out-of-span entries and non-committed batches', () async {
      await txn('t-a', holdA);
      // Linked: neither the txn nor the entry may appear.
      await entry('e-linked');
      await txn('t-b-linked', holdB, linkedTo: 'e-linked');
      // Another profile's holding and entry.
      await txn('t-other', await otherProfileHolding());
      await entry('e-other', owner: 'other');
      await entry('e-archived', account: 'acc-old');
      await entry('e-card', account: 'acc-card');
      await entry('e-far', date: '2026-03-18');
      await entry('e-staged', batch: 'batch-staged', kind: 'unclassified');
      // A paired transfer leg is never a candidate.
      await f.db.customStatement(
        "INSERT INTO movement_links (id, kind) VALUES ('mv', 'transfer')",
      );
      await f.db.customStatement(
        'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
        'direction, kind, link_group_id, created_at, updated_at) VALUES '
        "('e-transfer', 'acc-bank', '$_day', 500000, 'debit', 'transfer', "
        "'mv', '$_stamp', '$_stamp')",
      );
      // Candidates.
      await entry('e-good', date: '2026-03-11');
      await entry('e-import', batch: 'batch-ok', kind: 'unclassified');

      final before = await dumpInvestmentTables(f.db);
      final result = await service.suggestions();
      expect(result, hasLength(1));
      final s = result.single;
      expect(s.holdingId, holdA);
      expect(s.txnIds, ['t-a']);
      expect(s.date, LocalDate(2026, 3, 10));
      expect(s.kind, TransactionKind.investment);
      expect(s.amount, Money(500000));
      expect(s.direction, EntryDirection.debit);
      expect(s.candidateEntryIds, ['e-import', 'e-good']);
      expect(s.offeredEntryId, isNull);
      // Nothing is written.
      expect(await dumpInvestmentTables(f.db), before);
      expect((await ledgerRow('e-import')).kind, 'unclassified');
    });

    test(
      'the entry date span is the txn span ± the link window, inclusive',
      () async {
        await txn('t-1', holdA, date: '2026-03-01');
        await txn('t-2', holdA, date: '2026-03-20');
        await entry('e-early', date: '2026-02-22');
        await entry('e-late', date: '2026-03-27');
        final result = await service.suggestions();
        expect(result.map((s) => s.candidateEntryIds), [
          ['e-early'],
          ['e-late'],
        ]);
        expect(linkWindowDays, 7);
      },
    );

    test('ignores null-amount and non-linkable txns', () async {
      await txn('t-open', holdA, type: 'opening', paise: null);
      await txn('t-reinvest', holdA, type: 'dividend_reinvest', paise: null);
      await txn('t-switch', holdA, type: 'switch_in');
      await entry('e1');
      expect(await service.suggestions(), isEmpty);
    });

    test('income groups use income entries', () async {
      await txn(
        't-div',
        holdA,
        type: 'dividend_payout',
        units: null,
        paise: 7000,
      );
      await entry('e-income', paise: 7000, direction: 'credit', kind: 'income');
      await entry(
        'e-unclassified',
        paise: 7000,
        direction: 'credit',
        kind: 'unclassified',
        batch: 'batch-ok',
      );
      final s = (await service.suggestions()).single;
      expect(s.kind, TransactionKind.income);
      expect(s.candidateEntryIds, ['e-income']);
      expect(s.offeredEntryId, 'e-income');
    });

    test(
      'a SIP-matched debit is offered to the holding of its schedule only',
      () async {
        final recurring = RecurringRepository(f.db, clock: f.clock, ids: f.ids);
        final schedule = await recurring.create(
          name: 'SIP',
          type: ScheduleType.sip,
          dayOfMonth: 10,
          accountId: 'acc-bank',
          startMonth: YearMonth(2026, 1),
          amount: Money(500000),
        );
        await recurring.setHolding(schedule.id, holdA);
        await entry('e-sip');
        await recurring.recordMatch(schedule.id, YearMonth(2026, 3), 'e-sip');
        await txn('t-a', holdA);
        await txn('t-b', holdB);

        final result = await service.suggestions();
        final a = result.singleWhere((s) => s.holdingId == holdA);
        final b = result.singleWhere((s) => s.holdingId == holdB);
        expect(a.candidateEntryIds, ['e-sip']);
        expect(a.offeredEntryId, 'e-sip');
        expect(b.candidateEntryIds, ['e-sip']);
        expect(b.offeredEntryId, isNull);
      },
    );

    test(
      'without a schedule holding the same debit is offered to neither',
      () async {
        await entry('e-sip');
        await txn('t-a', holdA);
        await txn('t-b', holdB);
        final result = await service.suggestions();
        expect(result, hasLength(2));
        expect(result.map((s) => s.offeredEntryId), [null, null]);
      },
    );

    test(
      'another profile\'s SIP schedule gives no preference (LNK-4)',
      () async {
        await f.db.customStatement(
          'INSERT INTO recurring_schedules (id, owner_id, type, name, '
          'day_of_month, account_id, holding_id, start_month, created_at, '
          "updated_at) VALUES ('s-other', 'other', 'sip', 'SIP', 10, "
          "'acc-bank', ?, '2026-01', '$_stamp', '$_stamp')",
          [holdA],
        );
        await f.db.customStatement(
          'INSERT INTO schedule_changes (schedule_id, effective_month, '
          "amount_paise) VALUES ('s-other', '2026-01', 500000)",
        );
        await entry('e-sip');
        await f.db.customStatement(
          'INSERT INTO expected_entries (id, schedule_id, month, status, '
          "ledger_entry_id, created_at) VALUES ('x-other', 's-other', "
          "'2026-03', 'matched', 'e-sip', '$_stamp')",
        );
        await txn('t-a', holdA);
        await txn('t-b', holdB);

        final result = await service.suggestions();
        expect(result, hasLength(2));
        expect(result.map((s) => s.offeredEntryId), [null, null]);
      },
    );

    test('reads one snapshot: an entry added meanwhile is not a candidate '
        '(LNK-4)', () async {
      await txn('t-a', holdA);
      final pending = service.suggestions();
      await entry('e-late');
      final result = await pending;
      expect(
        result.where((s) => s.candidateEntryIds.contains('e-late')),
        isEmpty,
      );
      final again = await service.suggestions();
      expect(again.single.candidateEntryIds, ['e-late']);
    });
  });

  group('confirm', () {
    test(
      'classifies an unclassified import as investment, then links',
      () async {
        await entry('e-imp', kind: 'unclassified', batch: 'batch-ok');
        await txn('t-a', holdA);
        await service.confirm('e-imp', ['t-a']);

        final row = await ledgerRow('e-imp');
        expect(row.kind, 'investment');
        expect(row.reviewed, isTrue);
        expect(row.categoryId, isNull);
        expect(await linkOf('t-a'), 'e-imp');
        final logs = await f.logs();
        expect(logs.map((l) => (l.entityType, l.entityId, l.action)), [
          ('transaction', 'e-imp', 'classify'),
          ('investment_txn', 't-a', 'link'),
        ]);
      },
    );

    test('an investment entry is linked without a classification', () async {
      await txn('t-a', holdA);
      await txn('t-c', holdA, type: 'charge', units: null, paise: 125);
      await entry('e-sum', paise: 500125);
      await service.confirm('e-sum', ['t-a', 't-c']);
      expect(await linkOf('t-a'), 'e-sum');
      expect(await linkOf('t-c'), 'e-sum');
      expect((await f.logs()).map((l) => l.action), ['link', 'link']);
    });

    test('a missing entry is a fixed-text StateError', () async {
      await txn('t-a', holdA);
      await expectLater(
        service.confirm('absent', ['t-a']),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Transaction not found.',
          ),
        ),
      );
    });

    test('a refused link rolls back the classification', () async {
      await entry(
        'e-credit',
        paise: 7000,
        direction: 'credit',
        kind: 'unclassified',
        batch: 'batch-ok',
      );
      await txn(
        't-div',
        holdA,
        type: 'dividend_payout',
        units: null,
        paise: 7000,
      );
      final logs = await logCount();
      await expectLater(
        service.confirm('e-credit', ['t-div']),
        throwsA(
          isA<InvestmentException>()
              .having((e) => e.problem, 'problem', InvestmentProblem.ledgerLink)
              .having((e) => e.link, 'link', LinkProblem.txnType),
        ),
      );
      final row = await ledgerRow('e-credit');
      expect(row.kind, 'unclassified');
      expect(row.reviewed, isFalse);
      expect(await linkOf('t-div'), isNull);
      expect(await logCount(), logs);
    });

    test('a failed link write rolls back everything', () async {
      await entry('e-imp', kind: 'unclassified', batch: 'batch-ok');
      await txn('t-a', holdA);
      await f.db.customStatement(
        'CREATE TRIGGER fail_link BEFORE UPDATE ON investment_txns '
        "BEGIN SELECT RAISE(ABORT, 'test'); END",
      );
      final logs = await logCount();
      await expectLater(
        service.confirm('e-imp', ['t-a']),
        throwsA(isA<SqliteException>()),
      );
      final row = await ledgerRow('e-imp');
      expect(row.kind, 'unclassified');
      expect(row.reviewed, isFalse);
      expect(await linkOf('t-a'), isNull);
      expect(await logCount(), logs);
    });
  });

  group('unlinked lists', () {
    test('unlinkedInvestmentEntries: own unlinked investment entries, '
        'date desc then id desc', () async {
      await entry('e-a');
      await entry('e-b');
      await entry('e-c', date: '2026-03-12');
      await entry('e-early', date: '2026-02-01');
      await entry('e-linked');
      await txn('t-linked', holdA, linkedTo: 'e-linked');
      await entry('e-expense', kind: 'expense');
      await entry('e-unclassified', kind: 'unclassified', batch: 'batch-ok');
      await entry('e-other', owner: 'other');
      final result = await service.unlinkedInvestmentEntries();
      expect(result.map((e) => e.id), ['e-c', 'e-b', 'e-a', 'e-early']);
      expect(result.first.kind, TransactionKind.investment);
      expect(result.first.amount, Money(500000));
    });

    test('unlinkedCashTxns: own unlinked linkable txns with an amount, '
        'date desc then id desc', () async {
      await txn('t-a', holdA);
      await txn('t-b', holdB);
      await txn('t-late', holdA, date: '2026-03-15');
      await txn(
        't-div',
        holdA,
        date: '2026-03-01',
        type: 'dividend_payout',
        units: null,
        paise: 7000,
      );
      await entry('e-linked');
      await txn('t-linked', holdA, linkedTo: 'e-linked');
      await txn('t-open-null', holdA, type: 'opening', paise: null);
      await txn('t-open-amount', holdA, type: 'opening');
      await txn('t-reinvest', holdA, type: 'dividend_reinvest', paise: null);
      await txn('t-switch', holdA, type: 'switch_out');
      await txn('t-other', await otherProfileHolding());
      final result = await service.unlinkedCashTxns();
      expect(result.map((t) => t.id), ['t-late', 't-b', 't-a', 't-div']);
      expect(result.first.type, InvestmentTxnType.sip);
      expect(result.last.amount, Money(7000));
    });
  });

  test('suggestions and the unlinked lists write nothing', () async {
    await entry('e-imp', kind: 'unclassified', batch: 'batch-ok');
    await txn('t-a', holdA);
    final ledgerBefore = await (f.db.select(
      f.db.ledgerEntries,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    await service.suggestions();
    await service.unlinkedCashTxns();
    await service.unlinkedInvestmentEntries();
    expect(
      await (f.db.select(
        f.db.ledgerEntries,
      )..orderBy([(t) => OrderingTerm.asc(t.id)])).get(),
      ledgerBefore,
    );
    expect(await logCount(), 0);
  });
}
