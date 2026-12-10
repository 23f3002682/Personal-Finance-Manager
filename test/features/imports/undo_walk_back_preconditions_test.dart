// P2-1: the D-051a walk-back stops at an undone batch whose own undo could
// not have reverted the opening, so the result does not depend on undo order.
import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  Future<String> commitStatement(
    String accountId,
    String tag, {
    required String start,
    required String end,
    required int opening,
    required int closing,
    required String rowDate,
    bool setOpeningFromStatement = false,
  }) async {
    final id = await h.imports.stage(
      accountId: accountId,
      fileHash: hashOf('p2-1-$tag'),
      sourceName: '$tag.csv',
      statementType: StatementType.bank,
      statement: buildStatement(
        periodStart: d(start),
        periodEnd: d(end),
        openingBalance: m(opening),
        closingBalance: m(closing),
        rows: [
          bankRow(
            ordinal: 0,
            date: d(rowDate),
            credit: closing >= opening ? m(closing - opening) : null,
            debit: closing < opening ? m(opening - closing) : null,
          ),
        ],
      ),
    );
    h.clock.advance(const Duration(minutes: 1));
    await h.imports.commit(
      id,
      setOpeningFromStatement: setOpeningFromStatement,
    );
    return id;
  }

  Future<void> addManual(String accountId, String date, int paise) =>
      h.personal.addManual(
        accountId: accountId,
        date: d(date),
        amount: m(paise),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Synthetic manual entry',
      );

  Future<Account> accountOf(String id) async =>
      (await h.personal.accounts()).firstWhere((a) => a.id == id);

  Future<Money> balanceAt(String accountId, String date) async {
    final account = await accountOf(accountId);
    final row = await h.db
        .customSelect(
          "SELECT COALESCE(SUM(CASE WHEN e.direction = 'credit' "
          'THEN e.amount_paise ELSE -e.amount_paise END), 0) AS net '
          'FROM ledger_entries e '
          'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
          'WHERE e.account_id = ? AND e.date <= ? '
          "AND (e.import_batch_id IS NULL OR b.status = 'committed')",
          variables: [Variable(accountId), Variable(d(date).toIso())],
        )
        .getSingle();
    return account.openingBalance + Money(row.read<int>('net'));
  }

  Future<Account> bankWithMayEntry() async {
    final bank = await h.createBankAccount(
      openingBalance: m(50000),
      openingDate: d('2026-05-01'),
    );
    await addManual(bank.id, '2026-05-10', 1000);
    return bank;
  }

  group('scenario 1: May first, then April backfill', () {
    /// Placeholder (1 May, ₹0); May `first`; [between] adds what remains on
    /// the account; then the April backfill. Returns (bank, may, april).
    Future<(Account, String, String)> setUpScenario(
      Future<void> Function(String bankId) between,
    ) async {
      final bank = await h.createBankAccount(
        openingBalance: m(0),
        openingDate: d('2026-05-01'),
      );
      final may = await commitStatement(
        bank.id,
        'may',
        start: '2026-05-01',
        end: '2026-05-31',
        opening: 50000,
        closing: 49000,
        rowDate: '2026-05-10',
        setOpeningFromStatement: true,
      );
      await between(bank.id);
      final april = await commitStatement(
        bank.id,
        'april',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));
      return (bank, may, april);
    }

    Future<void> manualOnMay20(String bankId) =>
        addManual(bankId, '2026-05-20', 500);

    Future<void> juneStatement(String bankId) async {
      await commitStatement(
        bankId,
        'june',
        start: '2026-06-01',
        end: '2026-06-30',
        opening: 49000,
        closing: 48000,
        rowDate: '2026-06-10',
      );
    }

    for (final (label, between) in [
      ('a manual entry on 2026-05-20', manualOnMay20),
      ('a June statement', juneStatement),
    ]) {
      test('with $label: undo May then April gives (1 May, ₹500.00), the '
          'same as April then May', () async {
        final (bank, may, april) = await setUpScenario(between);
        await h.imports.undo(may);
        await h.imports.undo(april);
        final account = await accountOf(bank.id);
        expect(account.openingDate, d('2026-05-01'));
        expect(account.openingBalance, m(50000));
        final mayThenApril = await balanceAt(bank.id, '2026-05-31');

        await h.db.close();
        h = await ImportRepoHarness.create();
        final (bank2, may2, april2) = await setUpScenario(between);
        await h.imports.undo(april2);
        await h.imports.undo(may2);
        final reversed = await accountOf(bank2.id);
        expect(reversed.openingDate, d('2026-05-01'));
        expect(reversed.openingBalance, m(50000));
        expect(mayThenApril, await balanceAt(bank2.id, '2026-05-31'));
      });
    }
  });

  group('scenario 2: April and March backfills, manual entry on 15 Apr', () {
    Future<(Account, String, String)> setUpScenario() async {
      final bank = await bankWithMayEntry();
      final apr = await commitStatement(
        bank.id,
        'apr',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final mar = await commitStatement(
        bank.id,
        'mar',
        start: '2026-03-01',
        end: '2026-03-31',
        opening: 35000,
        closing: 40000,
        rowDate: '2026-03-12',
      );
      await addManual(bank.id, '2026-04-15', 500);
      return (bank, apr, mar);
    }

    test('undo April then March gives (1 Apr, ₹400.00)', () async {
      final (bank, apr, mar) = await setUpScenario();
      await h.imports.undo(apr);
      await h.imports.undo(mar);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));
    });

    test('undo March then April gives (1 Apr, ₹400.00)', () async {
      final (bank, apr, mar) = await setUpScenario();
      await h.imports.undo(mar);
      await h.imports.undo(apr);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-04-01'));
      expect(account.openingBalance, m(40000));
    });
  });

  group('three chained backfills with an entry on 10 Mar', () {
    Future<(Account, String, String, String)> setUpChain() async {
      final bank = await bankWithMayEntry();
      final apr = await commitStatement(
        bank.id,
        'chain-apr',
        start: '2026-04-01',
        end: '2026-04-30',
        opening: 40000,
        closing: 50000,
        rowDate: '2026-04-12',
      );
      final mar = await commitStatement(
        bank.id,
        'chain-mar',
        start: '2026-03-01',
        end: '2026-03-31',
        opening: 35000,
        closing: 40000,
        rowDate: '2026-03-12',
      );
      final feb = await commitStatement(
        bank.id,
        'chain-feb',
        start: '2026-02-01',
        end: '2026-02-28',
        opening: 30000,
        closing: 35000,
        rowDate: '2026-02-12',
      );
      await addManual(bank.id, '2026-03-10', 500);
      return (bank, apr, mar, feb);
    }

    test('undo Apr, Mar, then Feb stops the walk at the Mar batch', () async {
      final (bank, apr, mar, feb) = await setUpChain();
      await h.imports.undo(apr);
      await h.imports.undo(mar);
      await h.imports.undo(feb);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-03-01'));
      expect(account.openingBalance, m(35000));
    });

    test('undo Feb, Mar, then Apr gives the same opening', () async {
      final (bank, apr, mar, feb) = await setUpChain();
      await h.imports.undo(feb);
      await h.imports.undo(mar);
      await h.imports.undo(apr);
      final account = await accountOf(bank.id);
      expect(account.openingDate, d('2026-03-01'));
      expect(account.openingBalance, m(35000));
    });
  });

  test('CD-6: the walk stops at a committed re-import that applied the same '
      'opening', () async {
    final bank = await h.createBankAccount(
      openingBalance: m(0),
      openingDate: d('2026-05-01'),
    );
    // An April statement with no transactions (opening == closing).
    Future<String> commitEmptyApril() async {
      final id = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('cd6-apr'),
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(50000),
        ),
      );
      h.clock.advance(const Duration(minutes: 1));
      await h.imports.commit(id, setOpeningFromStatement: true);
      return id;
    }

    final apr1 = await commitEmptyApril();
    h.clock.advance(const Duration(minutes: 1));
    await h.imports.undo(apr1);
    expect((await accountOf(bank.id)).openingDate, d('2026-05-01'));

    await commitEmptyApril();
    expect((await accountOf(bank.id)).openingDate, d('2026-04-01'));
    final mar = await commitStatement(
      bank.id,
      'cd6-mar',
      start: '2026-03-01',
      end: '2026-03-31',
      opening: 40000,
      closing: 50000,
      rowDate: '2026-03-12',
    );
    expect((await accountOf(bank.id)).openingDate, d('2026-03-01'));

    h.clock.advance(const Duration(minutes: 1));
    await h.imports.undo(mar);
    final account = await accountOf(bank.id);
    expect(account.openingDate, d('2026-04-01'));
    expect(account.openingBalance, m(50000));
  });

  test('CDA-4: equal committedAt where undone batch id sorts after committed '
      'batch still stops walk-back at target', () async {
    final bank = await h.createBankAccount(
      openingBalance: m(0),
      openingDate: d('2026-05-01'),
    );
    final importsZ = ImportRepository(
      h.db,
      clock: h.clock,
      ids: SequentialIdGenerator(prefix: 'z'),
    );
    final importsA = ImportRepository(
      h.db,
      clock: h.clock,
      ids: SequentialIdGenerator(prefix: 'a'),
    );
    Future<String> stageEmptyApril(ImportRepository repo, String tag) =>
        repo.stage(
          accountId: bank.id,
          fileHash: hashOf(tag),
          sourceName: '$tag.csv',
          statementType: StatementType.bank,
          statement: buildStatement(
            periodStart: d('2026-04-01'),
            periodEnd: d('2026-04-30'),
            openingBalance: m(50000),
            closingBalance: m(50000),
          ),
        );

    // Commit and undo the higher-id batch, then commit the lower-id batch at
    // the exact same committedAt timestamp (no clock advance).
    h.clock.advance(const Duration(minutes: 1));
    final undoneApr = await stageEmptyApril(importsZ, 'cda4-apr-undone');
    await importsZ.commit(undoneApr, setOpeningFromStatement: true);
    await importsZ.undo(undoneApr);
    expect((await accountOf(bank.id)).openingDate, d('2026-05-01'));

    final committedApr = await stageEmptyApril(importsA, 'cda4-apr-committed');
    expect(undoneApr.compareTo(committedApr), greaterThan(0));
    await importsA.commit(committedApr, setOpeningFromStatement: true);
    expect((await accountOf(bank.id)).openingDate, d('2026-04-01'));

    final mar = await commitStatement(
      bank.id,
      'cda4-mar',
      start: '2026-03-01',
      end: '2026-03-31',
      opening: 40000,
      closing: 50000,
      rowDate: '2026-03-12',
    );
    expect((await accountOf(bank.id)).openingDate, d('2026-03-01'));

    h.clock.advance(const Duration(minutes: 1));
    await h.imports.undo(mar);
    final account = await accountOf(bank.id);
    expect(account.openingDate, d('2026-04-01'));
    expect(account.openingBalance, m(50000));
  });

  test('nothing left on the account: the walk still reaches the oldest '
      'opening', () async {
    final bank = await h.createBankAccount(
      openingBalance: m(0),
      openingDate: d('2026-05-01'),
    );
    final may = await commitStatement(
      bank.id,
      'empty-may',
      start: '2026-05-01',
      end: '2026-05-31',
      opening: 50000,
      closing: 49000,
      rowDate: '2026-05-10',
      setOpeningFromStatement: true,
    );
    final april = await commitStatement(
      bank.id,
      'empty-april',
      start: '2026-04-01',
      end: '2026-04-30',
      opening: 40000,
      closing: 50000,
      rowDate: '2026-04-12',
    );
    await h.imports.undo(may);
    await h.imports.undo(april);
    final account = await accountOf(bank.id);
    expect(account.openingDate, d('2026-05-01'));
    expect(account.openingBalance, m(0));
    expect(await h.personal.transactions(accountId: bank.id), isEmpty);
  });
}
