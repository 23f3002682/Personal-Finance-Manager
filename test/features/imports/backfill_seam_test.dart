// TASK-074 (P2-2, D-058 a–b): a statement whose late-posted rows pulled the
// account opening back no longer blocks backfilling the statement before it.
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/import_gate.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

typedef _Spec = ({
  String tag,
  String start,
  String end,
  int opening,
  int closing,
  List<ParsedRow> rows,
});

ParsedRow _out(int ordinal, String date, int paise, String narration) =>
    bankRow(
      ordinal: ordinal,
      date: d(date),
      debit: m(paise),
      narration: narration,
    );

ParsedRow _in(int ordinal, String date, int paise, String narration) => bankRow(
  ordinal: ordinal,
  date: d(date),
  credit: m(paise),
  narration: narration,
);

/// 16 Apr – 15 May; the 14 Apr fuel row posted late (D-051b early row).
final _later = (
  tag: 'later',
  start: '2026-04-16',
  end: '2026-05-15',
  opening: 50000,
  closing: 47000,
  rows: [
    _out(0, '2026-04-14', 1000, 'POS 4521 FUEL STATION LATE POST'),
    _out(1, '2026-04-20', 2000, 'UPI/GROCERY MART/ORDER 2231'),
  ],
);

/// 16 Mar – 15 Apr, ending the day before [_later] starts.
final _earlier = (
  tag: 'earlier',
  start: '2026-03-16',
  end: '2026-04-15',
  opening: 40000,
  closing: 50000,
  rows: [
    _in(0, '2026-03-20', 12000, 'NEFT CR ACME LTD SALARY MAR'),
    _out(1, '2026-04-05', 2000, 'ATM WDL MG ROAD'),
  ],
);

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  Future<String> stage(
    String accountId,
    _Spec s, {
    StatementType type = StatementType.bank,
  }) => h.imports.stage(
    accountId: accountId,
    fileHash: hashOf('seam-${s.tag}'),
    sourceName: '${s.tag}.csv',
    statementType: type,
    statement: buildStatement(
      statementType: type,
      periodStart: d(s.start),
      periodEnd: d(s.end),
      openingBalance: m(s.opening),
      closingBalance: m(s.closing),
      rows: s.rows,
    ),
  );

  Future<String> commit(
    String accountId,
    _Spec s, {
    StatementType type = StatementType.bank,
    bool setOpeningFromStatement = false,
    bool acceptIncomplete = false,
  }) async {
    final id = await stage(accountId, s, type: type);
    h.clock.advance(const Duration(minutes: 1));
    await h.imports.commit(
      id,
      setOpeningFromStatement: setOpeningFromStatement,
      acceptIncomplete: acceptIncomplete,
    );
    return id;
  }

  Future<Account> accountOf(String id) async =>
      (await h.personal.accounts()).firstWhere((a) => a.id == id);

  Future<List<String>> entrySet(String accountId) async => [
    for (final t in await h.personal.transactions(accountId: accountId))
      '${t.date.toIso()}|${t.amount.paise}|${t.direction.name}',
  ]..sort();

  Future<String?> statusOf(String batchId) async =>
      (await h.imports.draft(batchId)).reconcileStatus;

  List<String> codes(GateOutcome o) => [for (final i in o.issues) i.code];

  Future<Account> newBank() =>
      h.createBankAccount(openingBalance: m(0), openingDate: d('2026-04-01'));

  group('bank, newest first (P2-2)', () {
    test(
      'the earlier statement backfills up to the seam and reconciles',
      () async {
        final bank = await newBank();
        await commit(bank.id, _later, setOpeningFromStatement: true);
        expect((await accountOf(bank.id)).openingDate, d('2026-04-14'));

        final earlier = await stage(bank.id, _earlier);
        expect(
          (await h.imports.snapshot(earlier))!.backfillSeam,
          d('2026-04-16'),
        );
        final outcome = await h.imports.evaluate(earlier);
        expect(outcome.canCommit, isTrue);
        expect(outcome.label, 'reconciled');
        expect(outcome.openingChangeKind, OpeningChangeKind.backfill);
        expect(outcome.ledgerOnlyEntryIds, isEmpty);
        expect(codes(outcome), isNot(contains('ledger_only')));
        expect(codes(outcome), isNot(contains('before_account_opening')));

        h.clock.advance(const Duration(minutes: 1));
        await h.imports.commit(earlier);
        final account = await accountOf(bank.id);
        expect(account.openingDate, d('2026-03-16'));
        expect(account.openingBalance, m(40000));
        expect(await h.personal.transactions(accountId: bank.id), hasLength(4));
        expect(await statusOf(earlier), 'reconciled');
      },
    );

    test('oldest first ends in the same ledger as newest first', () async {
      final bank = await newBank();
      final laterA = await commit(
        bank.id,
        _later,
        setOpeningFromStatement: true,
      );
      final earlierA = await commit(bank.id, _earlier);
      final accountA = await accountOf(bank.id);
      final entriesA = await entrySet(bank.id);
      final statusesA = [await statusOf(earlierA), await statusOf(laterA)];

      await h.db.close();
      h = await ImportRepoHarness.create();
      final bankB = await newBank();
      final earlierB = await commit(
        bankB.id,
        _earlier,
        setOpeningFromStatement: true,
      );
      final laterB = await commit(bankB.id, _later);
      final accountB = await accountOf(bankB.id);

      expect(accountB.openingDate, accountA.openingDate);
      expect(accountB.openingBalance, accountA.openingBalance);
      expect(await entrySet(bankB.id), entriesA);
      expect([await statusOf(earlierB), await statusOf(laterB)], statusesA);
      expect(statusesA, ['reconciled', 'reconciled']);
    });
  });

  test('card, newest first: the backfill reconciles', () async {
    final card = await h.createCardAccount(
      openingBalance: m(0),
      openingDate: d('2026-04-01'),
    );
    const type = StatementType.creditCard;
    final later = (
      tag: 'card-later',
      start: '2026-04-16',
      end: '2026-05-15',
      opening: 10000,
      closing: 13000,
      rows: [
        _out(0, '2026-04-14', 1000, 'AIRLINE TICKET LATE POST'),
        _out(1, '2026-04-20', 2000, 'BOOKSTORE BENGALURU'),
      ],
    );
    final earlier = (
      tag: 'card-earlier',
      start: '2026-03-16',
      end: '2026-04-15',
      opening: 4000,
      closing: 10000,
      rows: [_out(0, '2026-03-20', 6000, 'HOTEL STAY GOA')],
    );
    await commit(card.id, later, type: type, setOpeningFromStatement: true);
    final id = await commit(card.id, earlier, type: type);

    expect(await statusOf(id), 'reconciled');
    final account = await accountOf(card.id);
    expect(account.openingDate, d('2026-03-16'));
    expect(account.openingBalance, m(-4000));
  });

  test('three statements newest first, each with an early row', () async {
    final bank = await newBank();
    final b3 = (
      tag: 'b3',
      start: '2026-05-16',
      end: '2026-06-15',
      opening: 47000,
      closing: 45000,
      rows: [
        _out(0, '2026-05-14', 500, 'POS PHARMACY LATE POST'),
        _out(1, '2026-05-25', 1500, 'UPI/ELECTRICITY BOARD'),
      ],
    );
    final ids = [
      await commit(bank.id, b3, setOpeningFromStatement: true),
      await commit(bank.id, _later),
      await commit(bank.id, _earlier),
    ];
    for (final id in ids) {
      expect(await statusOf(id), 'reconciled');
    }
    final account = await accountOf(bank.id);
    expect(account.openingDate, d('2026-03-16'));
    expect(account.openingBalance, m(40000));
  });

  test('gap fill on the normal path ignores the later early row', () async {
    final bank = await newBank();
    await commit(bank.id, _earlier, setOpeningFromStatement: true);
    final b3 = await commit(bank.id, (
      tag: 'gap-b3',
      start: '2026-05-16',
      end: '2026-06-15',
      opening: 47000,
      closing: 45000,
      rows: [
        _out(0, '2026-05-14', 500, 'POS PHARMACY LATE POST'),
        _out(1, '2026-05-25', 1500, 'UPI/ELECTRICITY BOARD'),
      ],
    ), acceptIncomplete: true);
    expect(await statusOf(b3), 'acceptedIncomplete');
    final b3Entry = (await h.personal.transactions(accountId: bank.id))
        .singleWhere((t) => t.date == d('2026-05-14'));

    final b2 = await stage(bank.id, (
      tag: 'gap-b2',
      start: '2026-04-16',
      end: '2026-05-15',
      opening: 50000,
      closing: 47000,
      rows: [
        _out(0, '2026-04-20', 1000, 'UPI/GROCERY MART/ORDER 2231'),
        _out(1, '2026-05-05', 2000, 'NACH DR MUTUAL FUND SIP'),
      ],
    ));
    final outcome = await h.imports.evaluate(b2);
    expect(outcome.label, 'reconciled');
    expect(outcome.continuityDifference, Money.zero);
    expect(outcome.closingDifference, Money.zero);
    expect(outcome.ledgerOnlyEntryIds, isNot(contains(b3Entry.id)));
    h.clock.advance(const Duration(minutes: 1));
    await h.imports.commit(b2);
    expect(await statusOf(b2), 'reconciled');
  });

  group('seam refused', () {
    Future<void> expectBlocked(String accountId, _Spec spec) async {
      final id = await stage(accountId, spec);
      expect(
        codes(await h.imports.evaluate(id)),
        contains('before_account_opening'),
      );
      final before = await dumpAllTables(h.db);
      await expectLater(
        h.imports.commit(id),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('before_account_opening'),
          ),
        ),
      );
      expect(await dumpAllTables(h.db), before);
    }

    test('a manual entry between the opening and the seam', () async {
      final bank = await newBank();
      await commit(bank.id, _later, setOpeningFromStatement: true);
      await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-04-15'),
        amount: m(300),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Tea stall cash',
      );
      await expectBlocked(bank.id, _earlier);
    });

    test('an opening that is not the batch applied opening', () async {
      final bank = await newBank();
      await commit(bank.id, _later, setOpeningFromStatement: true);
      await h.db.customStatement(
        'UPDATE accounts SET opening_paise = 51000 WHERE id = ?',
        [bank.id],
      );
      await expectBlocked(bank.id, (
        tag: 'earlier-51k',
        start: '2026-03-16',
        end: '2026-04-15',
        opening: 40000,
        closing: 51000,
        rows: [
          _in(0, '2026-03-20', 13000, 'NEFT CR ACME LTD SALARY MAR'),
          _out(1, '2026-04-05', 2000, 'ATM WDL MG ROAD'),
        ],
      ));
    });

    test('the old boundary (opening date - 1) while a seam is set', () async {
      final bank = await newBank();
      await commit(bank.id, _later, setOpeningFromStatement: true);
      await expectBlocked(bank.id, (
        tag: 'earlier-13',
        start: '2026-03-14',
        end: '2026-04-13',
        opening: 40000,
        closing: 50000,
        rows: [
          _in(0, '2026-03-20', 12000, 'NEFT CR ACME LTD SALARY MAR'),
          _out(1, '2026-04-05', 2000, 'ATM WDL MG ROAD'),
        ],
      ));
    });
  });

  test(
    'no early rows: the backfill still ends the day before the opening',
    () async {
      final bank = await newBank();
      await commit(bank.id, (
        tag: 'later-on-time',
        start: '2026-04-16',
        end: '2026-05-15',
        opening: 50000,
        closing: 47000,
        rows: [
          _out(0, '2026-04-20', 2000, 'UPI/GROCERY MART/ORDER 2231'),
          _out(1, '2026-05-02', 1000, 'POS 4521 FUEL STATION'),
        ],
      ), setOpeningFromStatement: true);
      final earlier = await stage(bank.id, _earlier);
      expect((await h.imports.snapshot(earlier))!.backfillSeam, isNull);
      final outcome = await h.imports.evaluate(earlier);
      expect(outcome.label, 'reconciled');
      expect(outcome.openingChangeKind, OpeningChangeKind.backfill);
      h.clock.advance(const Duration(minutes: 1));
      await h.imports.commit(earlier);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-03-16'));
      expect(account.openingBalance, m(40000));
    },
  );

  group('undo', () {
    test(
      'undo the seam backfill restores the later opening; re-import works',
      () async {
        final bank = await newBank();
        final later = await commit(
          bank.id,
          _later,
          setOpeningFromStatement: true,
        );
        final earlier = await commit(bank.id, _earlier);

        h.clock.advance(const Duration(minutes: 1));
        await h.imports.undo(earlier);
        var account = await accountOf(bank.id);
        expect(account.openingDate, d('2026-04-14'));
        expect(account.openingBalance, m(50000));
        expect((await h.imports.draft(later)).status, 'committed');
        expect(await h.personal.transactions(accountId: bank.id), hasLength(2));

        final again = await commit(bank.id, _earlier);
        expect(await statusOf(again), 'reconciled');
        account = await accountOf(bank.id);
        expect(account.openingDate, d('2026-03-16'));
        expect(account.openingBalance, m(40000));
      },
    );

    test('undo the later batch while the backfill stays committed', () async {
      final bank = await newBank();
      final later = await commit(
        bank.id,
        _later,
        setOpeningFromStatement: true,
      );
      final earlier = await commit(bank.id, _earlier);

      h.clock.advance(const Duration(minutes: 1));
      await h.imports.undo(later);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-03-16'));
      expect(account.openingBalance, m(40000));
      expect((await h.imports.draft(earlier)).status, 'committed');
      expect(await h.personal.transactions(accountId: bank.id), hasLength(2));
    });
  });
}
