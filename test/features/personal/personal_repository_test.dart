import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late PersonalRepository repo;
  late CategoryRepository categoryRepo;
  late FixedClock clock;
  late Account bank;
  late Account cash;
  late Account card;
  late Category food;
  final opening = LocalDate(2024, 1, 1);
  final day = LocalDate(2024, 2, 29);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2024, 3, 1, 12));
    final ids = SequentialIdGenerator();
    repo = PersonalRepository(database: db, clock: clock, ids: ids);
    categoryRepo = CategoryRepository(database: db, clock: clock, ids: ids);
    bank = await repo.createAccount(
      name: 'Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    cash = await repo.createAccount(
      name: 'Cash',
      type: AccountType.cash,
      openingDate: opening,
    );
    card = await repo.createAccount(
      name: 'Card',
      type: AccountType.creditCard,
      openingDate: opening,
      openingBalance: const Money(-12000),
    );
    food = await categoryRepo.createCategory('Food');
  });

  Future<LedgerTransaction> add({
    String? accountId,
    LocalDate? date,
    int amount = 10000,
    TransactionKind kind = TransactionKind.expense,
    EntryDirection? direction,
    String? categoryId,
    String? original,
    String narration = '',
    String? merchant,
    String note = '',
  }) => repo.addManual(
    merchant: merchant,
    note: note,
    accountId: accountId ?? bank.id,
    date: date ?? day,
    amount: Money(amount),
    direction:
        direction ??
        (kind == TransactionKind.expense
            ? EntryDirection.debit
            : EntryDirection.credit),
    kind: kind,
    categoryId: categoryId,
    originalTransactionId: original,
    narration: narration,
  );

  Future<void> edit(
    LedgerTransaction old, {
    String? accountId,
    LocalDate? date,
    int? amount,
    TransactionKind? kind,
    EntryDirection? direction,
    String? categoryId,
    String? original,
    String narration = 'Edited',
    String? merchant,
    String? note,
  }) => repo.editManual(
    id: old.id,
    accountId: accountId ?? old.accountId,
    date: date ?? old.date,
    amount: Money(amount ?? old.amount.paise),
    kind: kind ?? old.kind,
    direction: direction ?? old.direction,
    categoryId: categoryId,
    originalTransactionId: original ?? old.originalTransactionId,
    narration: narration,
    merchant: merchant ?? old.merchant,
    note: note ?? old.note,
  );

  Future<void> archive(Account account, {bool archived = true}) =>
      repo.editAccount(
        id: account.id,
        name: account.name,
        openingDate: account.openingDate,
        openingBalance: account.openingBalance,
        archived: archived,
      );

  Future<String> snapshot() async {
    final result = <String, Object?>{};
    for (final table in [
      'accounts',
      'categories',
      'ledger_entries',
      'movement_links',
      'change_logs',
    ]) {
      result[table] =
          (await db.customSelect('SELECT * FROM $table ORDER BY id').get())
              .map((r) => r.data)
              .toList();
    }
    return jsonEncode(result);
  }

  Future<void> rejectsUnchanged(
    Future<Object?> Function() action,
    Matcher error,
  ) async {
    final before = await snapshot();
    await expectLater(action(), throwsA(error));
    expect(
      await snapshot(),
      before,
      reason: 'Rejected operation must not change records or audit history',
    );
  }

  Future<Map<String, dynamic>> stored(String id) async => (await (db.select(
    db.ledgerEntries,
  )..where((t) => t.id.equals(id))).getSingle()).toJson();

  test('accounts round-trip signed opening balances, types, trim and stable ordering', () async {
    final wallet = await repo.createAccount(
      name: '  Wallet  ',
      type: AccountType.wallet,
      openingDate: LocalDate(2024, 2, 29),
      openingBalance: const Money(12345),
    );
    final read = await repo.account(wallet.id);
    expect(read.name, 'Wallet');
    expect(read.type, AccountType.wallet);
    expect(read.openingDate, LocalDate(2024, 2, 29));
    expect(read.openingBalance.paise, 12345);
    expect(read.archived, isFalse);
    expect((await repo.account(card.id)).openingBalance.paise, -12000);
    final duplicate = await repo.createAccount(
      name: 'Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    final accounts = await repo.accounts();
    final expected = [...accounts]
      ..sort((a, b) {
        final name = a.name.compareTo(b.name);
        return name == 0 ? a.id.compareTo(b.id) : name;
      });
    expect(accounts.map((a) => a.id), expected.map((a) => a.id));
    expect(duplicate.id, isNot(bank.id));
  });

  test(
    'account edit/archive preserves type and records the exact previous row',
    () async {
      final before = (await (db.select(
        db.accounts,
      )..where((t) => t.id.equals(card.id))).getSingle()).toJson();
      await repo.editAccount(
        id: card.id,
        name: '  Old card  ',
        openingDate: LocalDate(2023, 12, 31),
        openingBalance: const Money(-25000),
        archived: true,
      );
      final updated = await repo.account(card.id);
      expect(updated.name, 'Old card');
      expect(updated.type, AccountType.creditCard);
      expect(updated.openingBalance.paise, -25000);
      expect(updated.openingDate, LocalDate(2023, 12, 31));
      expect(updated.archived, isTrue);
      expect((await repo.accounts()).map((a) => a.id), contains(card.id));
      expect(
        (await repo.accounts(includeArchived: false)).map((a) => a.id),
        isNot(contains(card.id)),
      );
      final log = await db.select(db.changeLogs).getSingle();
      expect(log.entityType, 'account');
      expect(log.entityId, card.id);
      expect(log.action, 'edit');
      expect(jsonDecode(log.previousJson), before);
      expect(DateTime.parse(log.createdAt), clock.nowUtc());
    },
  );

  test(
    'blank account/category names and missing entities fail without writes',
    () async {
      await rejectsUnchanged(
        () => repo.createAccount(
          name: ' \t ',
          type: AccountType.bank,
          openingDate: opening,
        ),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => categoryRepo.createCategory(' \t '),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => repo.editAccount(
          id: bank.id,
          name: ' ',
          openingDate: opening,
          openingBalance: Money.zero,
          archived: false,
        ),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => categoryRepo.editCategory(
          id: food.id,
          name: ' ',
          archived: false,
          parentId: null,
        ),
        isA<ArgumentError>(),
      );
      await expectLater(repo.account('missing'), throwsStateError);
      await expectLater(repo.entry('missing'), throwsStateError);
      await rejectsUnchanged(
        () => repo.deleteManual('missing'),
        isA<StateError>(),
      );
    },
  );

  test(
    'manual add/edit/delete round-trips every field and exact audit snapshots',
    () async {
      final added = await add(
        categoryId: food.id,
        narration: 'Original receipt',
      );
      final first = await stored(added.id);
      final read = await repo.entry(added.id);
      expect(read.accountId, bank.id);
      expect(read.date, day);
      expect(read.amount.paise, 10000);
      expect(read.direction, EntryDirection.debit);
      expect(read.kind, TransactionKind.expense);
      expect(read.categoryId, food.id);
      expect(read.narration, 'Original receipt');
      expect(read.source, 'manual');
      expect(read.linkGroupId, isNull);
      expect(read.originalTransactionId, isNull);
      expect(read.importBatchId, isNull);
      expect(read.createdAt, clock.nowUtc());
      expect(read.updatedAt, clock.nowUtc());
      expect(await db.select(db.changeLogs).get(), isEmpty);

      clock.advance(const Duration(hours: 1));
      await edit(
        added,
        accountId: cash.id,
        date: day.addDays(1),
        amount: 20001,
        kind: TransactionKind.income,
        direction: EntryDirection.credit,
        narration: 'Updated income',
      );
      final updated = await repo.entry(added.id);
      expect(updated.accountId, cash.id);
      expect(updated.date, day.addDays(1));
      expect(updated.amount.paise, 20001);
      expect(updated.direction, EntryDirection.credit);
      expect(updated.kind, TransactionKind.income);
      expect(updated.categoryId, isNull);
      expect(updated.narration, 'Updated income');
      expect(updated.createdAt, added.createdAt);
      expect(updated.updatedAt, clock.nowUtc());
      final second = await stored(added.id);
      final editTime = clock.nowUtc();
      clock.advance(const Duration(hours: 1));
      await repo.deleteManual(added.id);
      expect(await repo.transactions(), isEmpty);
      final logs = await db.select(db.changeLogs).get();
      expect(logs, hasLength(2));
      final editLog = logs.singleWhere((l) => l.action == 'edit');
      final deleteLog = logs.singleWhere((l) => l.action == 'delete');
      for (final log in logs) {
        expect(log.entityType, 'transaction');
        expect(log.entityId, added.id);
      }
      expect(jsonDecode(editLog.previousJson), first);
      expect(DateTime.parse(editLog.createdAt), editTime);
      expect(jsonDecode(deleteLog.previousJson), second);
      expect(DateTime.parse(deleteLog.createdAt), clock.nowUtc());
    },
  );

  test(
    'manual amount/direction validation rejects invalid writes with no audit',
    () async {
      final original = await add();
      for (final amount in [0, -1]) {
        await rejectsUnchanged(() => add(amount: amount), isA<ArgumentError>());
        await rejectsUnchanged(
          () => edit(original, amount: amount),
          isA<ArgumentError>(),
        );
      }
      for (final kind in [
        TransactionKind.expense,
        TransactionKind.income,
        TransactionKind.refund,
        TransactionKind.reimbursement,
      ]) {
        final wrong = kind == TransactionKind.expense
            ? EntryDirection.credit
            : EntryDirection.debit;
        await rejectsUnchanged(
          () => add(kind: kind, direction: wrong),
          isA<ArgumentError>(),
        );
        await rejectsUnchanged(
          () => edit(original, kind: kind, direction: wrong),
          isA<ArgumentError>(),
        );
      }
      await rejectsUnchanged(
        () => add(accountId: 'missing'),
        isA<StateError>(),
      );
      await rejectsUnchanged(
        () => add(categoryId: 'missing'),
        isA<StateError>(),
      );
    },
  );

  test('audit insert failure rolls back edits and deletes rather than losing history', () async {
    final original = await add();
    await db.customStatement('''
      CREATE TRIGGER fail_audit BEFORE INSERT ON change_logs
      BEGIN SELECT RAISE(ABORT, 'injected audit failure'); END
    ''');
    await rejectsUnchanged(() => edit(original), isA<SqliteException>());
    await rejectsUnchanged(
      () => repo.deleteManual(original.id),
      isA<SqliteException>(),
    );
  });

  test('filters compose with inclusive dates, account, category, kind and bound text', () async {
    await add(date: day.addDays(-1), categoryId: food.id, narration: 'Coffee');
    final lower = await add(
      date: day,
      categoryId: food.id,
      narration: 'Coffee lower',
    );
    final upper = await add(
      date: day.addDays(1),
      categoryId: food.id,
      narration: 'COFFEE upper',
    );
    await add(date: day.addDays(2), categoryId: food.id, narration: 'Coffee');
    await add(accountId: cash.id, categoryId: food.id, narration: 'Coffee');
    await add(narration: 'Coffee without category');
    final sideIncome = await categoryRepo.createCategory(
      'Side income',
      type: CategoryType.income,
    );
    await add(
      kind: TransactionKind.income,
      categoryId: sideIncome.id,
      narration: 'Coffee income',
    );
    await add(
      kind: TransactionKind.adjustment,
      direction: EntryDirection.credit,
      categoryId: food.id,
      narration: 'Coffee adjustment',
    );
    final filtered = await repo.transactions(
      from: day,
      to: day.addDays(1),
      accountId: bank.id,
      categoryId: food.id,
      kind: TransactionKind.expense,
      search: '  coffee  ',
    );
    expect(filtered.map((t) => t.id), [upper.id, lower.id]);
    expect(
      (await repo.transactions(from: day, to: day)).every((t) => t.date == day),
      isTrue,
    );
    expect((await repo.transactions(accountId: cash.id)), hasLength(1));
    expect(
      (await repo.transactions(kind: TransactionKind.income)),
      hasLength(1),
    );
    final quote = await add(narration: "O'Reilly's receipt");
    expect((await repo.transactions(search: "O'Reilly")).single.id, quote.id);
    expect(await repo.transactions(search: "' OR 1=1 --"), isEmpty);
    expect(
      (await repo.transactions(search: '   ')).length,
      (await repo.transactions()).length,
    );
  });

  test('paging uses deterministic descending date/id with no overlaps or omissions', () async {
    for (var i = 0; i < 12; i++) {
      await add(date: day.addDays(i % 3));
    }
    final all = await repo.transactions(limit: 500);
    final expected = [...all]
      ..sort((a, b) {
        final byDate = b.date.compareTo(a.date);
        return byDate == 0 ? b.id.compareTo(a.id) : byDate;
      });
    expect(all.map((t) => t.id), expected.map((t) => t.id));
    final paged = <String>[];
    for (var offset = 0; offset < 12; offset += 5) {
      paged.addAll(
        (await repo.transactions(limit: 5, offset: offset)).map((t) => t.id),
      );
    }
    expect(paged, all.map((t) => t.id).toList());
    expect(paged.toSet(), hasLength(12));
    expect(await repo.transactions(limit: 5, offset: 12), isEmpty);
    final filtered = await repo.transactions(
      from: day.addDays(2),
      limit: 2,
      offset: 1,
    );
    expect(
      filtered.map((t) => t.id),
      all
          .where((t) => t.date == day.addDays(2))
          .skip(1)
          .take(2)
          .map((t) => t.id),
    );
    for (final limit in [0, -1, 501]) {
      await expectLater(repo.transactions(limit: limit), throwsRangeError);
    }
    await expectLater(repo.transactions(offset: -1), throwsRangeError);
    await expectLater(
      repo.transactions(from: day.addDays(1), to: day),
      throwsArgumentError,
    );
  });

  for (final kind in [TransactionKind.transfer, TransactionKind.cardPayment]) {
    test(
      '${kind.name} creates balanced linked legs and deleting either removes the pair',
      () async {
        final destination = kind == TransactionKind.transfer ? cash : card;
        for (final deleteCredit in [false, true]) {
          final legs = await repo.move(
            fromAccountId: bank.id,
            toAccountId: destination.id,
            date: day,
            amount: const Money(12345),
            kind: kind,
            narration: 'Own funds',
          );
          expect(legs, hasLength(2));
          expect(legs.map((t) => t.accountId), [bank.id, destination.id]);
          expect(legs.map((t) => t.direction), [
            EntryDirection.debit,
            EntryDirection.credit,
          ]);
          expect(legs.map((t) => t.id).toSet(), hasLength(2));
          expect(legs.map((t) => t.linkGroupId).toSet(), hasLength(1));
          expect(legs.first.linkGroupId, isNotNull);
          final snapshots = <String, Map<String, dynamic>>{};
          for (final leg in legs) {
            final read = await repo.entry(leg.id);
            expect(read.amount.paise, 12345);
            expect(read.kind, kind);
            expect(read.date, day);
            expect(read.narration, 'Own funds');
            expect(read.linkGroupId, legs.first.linkGroupId);
            expect(read.createdAt, clock.nowUtc());
            snapshots[leg.id] = await stored(leg.id);
          }
          expect(
            (await db.select(db.movementLinks).getSingle()).kind,
            kind.name,
          );
          final untouched = await add(narration: 'Unrelated expense');
          await repo.deleteManual(deleteCredit ? legs.last.id : legs.first.id);
          expect((await repo.transactions()).map((t) => t.id), [untouched.id]);
          expect(await db.select(db.movementLinks).get(), isEmpty);
          final logs = (await db.select(db.changeLogs).get())
              .where((l) => snapshots.containsKey(l.entityId))
              .toList();
          expect(logs, hasLength(2));
          for (final log in logs) {
            expect(log.entityType, 'transaction');
            expect(log.action, 'delete');
            expect(jsonDecode(log.previousJson), snapshots[log.entityId]);
          }
          await repo.deleteManual(untouched.id);
        }
      },
    );

    test(
      '${kind.name} injected failure after leg one rolls back pair and link',
      () async {
        final survivor = await add();
        final fault = StateError('injected after first leg');
        var reachedHook = false;
        await rejectsUnchanged(
          () => repo.move(
            fromAccountId: bank.id,
            toAccountId: kind == TransactionKind.transfer ? cash.id : card.id,
            date: day,
            amount: const Money(100),
            kind: kind,
            afterFirstLeg: () async {
              reachedHook = true;
              expect(await db.select(db.ledgerEntries).get(), hasLength(2));
              expect(await db.select(db.movementLinks).get(), hasLength(1));
              throw fault;
            },
          ),
          same(fault),
        );
        expect(reachedHook, isTrue);
        expect((await repo.transactions()).single.id, survivor.id);
      },
    );
  }

  test(
    'movement deletion failure on leg two restores both legs, link and audit',
    () async {
      final legs = await repo.move(
        fromAccountId: bank.id,
        toAccountId: cash.id,
        date: day,
        amount: const Money(100),
      );
      await db.customStatement('''
      CREATE TRIGGER fail_credit_delete BEFORE DELETE ON ledger_entries
      WHEN OLD.direction = 'credit'
      BEGIN SELECT RAISE(ABORT, 'injected second leg deletion failure'); END
    ''');
      await rejectsUnchanged(
        () => repo.deleteManual(legs.first.id),
        isA<SqliteException>(),
      );
    },
  );

  test(
    'single-entry APIs cannot create movement legs or edit existing pairs',
    () async {
      final original = await add();
      for (final kind in [
        TransactionKind.transfer,
        TransactionKind.cardPayment,
      ]) {
        await rejectsUnchanged(() => add(kind: kind), isA<ArgumentError>());
        await rejectsUnchanged(
          () => edit(original, kind: kind),
          isA<ArgumentError>(),
        );
      }
      final pair = await repo.move(
        fromAccountId: bank.id,
        toAccountId: cash.id,
        date: day,
        amount: const Money(100),
      );
      for (final leg in pair) {
        await rejectsUnchanged(
          () => edit(
            leg,
            kind: TransactionKind.expense,
            direction: EntryDirection.debit,
          ),
          isA<StateError>(),
        );
      }
    },
  );

  test('movement validation rejects wrong account types, same account, missing IDs and nonpositive amounts', () async {
    for (final invalid in [
      (bank.id, bank.id, TransactionKind.transfer),
      (bank.id, card.id, TransactionKind.transfer),
      (card.id, cash.id, TransactionKind.transfer),
      (cash.id, bank.id, TransactionKind.cardPayment),
      (card.id, bank.id, TransactionKind.cardPayment),
      (card.id, card.id, TransactionKind.cardPayment),
      (bank.id, cash.id, TransactionKind.expense),
    ]) {
      await rejectsUnchanged(
        () => repo.move(
          fromAccountId: invalid.$1,
          toAccountId: invalid.$2,
          date: day,
          amount: const Money(100),
          kind: invalid.$3,
        ),
        isA<ArgumentError>(),
      );
    }
    for (final amount in [0, -1]) {
      await rejectsUnchanged(
        () => repo.move(
          fromAccountId: bank.id,
          toAccountId: cash.id,
          date: day,
          amount: Money(amount),
        ),
        isA<ArgumentError>(),
      );
    }
    await rejectsUnchanged(
      () => repo.move(
        fromAccountId: bank.id,
        toAccountId: 'missing',
        date: day,
        amount: const Money(100),
      ),
      isA<StateError>(),
    );
  });

  test(
    'refund and reimbursement retain original links across accounts and edits',
    () async {
      final original = await add(accountId: card.id, categoryId: food.id);
      for (final kind in [
        TransactionKind.refund,
        TransactionKind.reimbursement,
      ]) {
        final returned = await add(
          accountId: cash.id,
          kind: kind,
          original: original.id,
          date: day.addDays(1),
          amount: 3000,
          narration: 'Return',
        );
        final loaded = await repo.entry(returned.id);
        expect(loaded.originalTransactionId, original.id);
        expect(loaded.direction, EntryDirection.credit);
        expect(loaded.kind, kind);
        expect(loaded.accountId, cash.id);
        await edit(returned, amount: 4000, narration: 'Corrected return');
        expect(
          (await repo.entry(returned.id)).originalTransactionId,
          original.id,
        );
        expect((await repo.entry(returned.id)).amount.paise, 4000);
      }
      expect((await repo.entry(original.id)).amount.paise, 10000);
    },
  );

  test('linked refunds cap the aggregate, exclude the edited row, and free capacity on deletion', () async {
    final original = await add();
    final first = await add(
      kind: TransactionKind.refund,
      original: original.id,
      amount: 6000,
    );
    final second = await add(
      kind: TransactionKind.refund,
      original: original.id,
      amount: 4000,
    );
    await edit(first, amount: 6000);
    await rejectsUnchanged(
      () => add(kind: TransactionKind.refund, original: original.id, amount: 1),
      isA<ArgumentError>(),
    );
    await rejectsUnchanged(
      () => edit(first, amount: 6001),
      isA<ArgumentError>(),
    );
    await repo.deleteManual(second.id);
    await edit(first, amount: 10000);
    expect((await repo.entry(first.id)).amount.paise, 10000);
  });

  test(
    'relinking a refund validates capacity against the new original',
    () async {
      final original = await add();
      final small = await add(amount: 1000);
      final returned = await add(
        kind: TransactionKind.refund,
        original: original.id,
        amount: 2000,
      );
      await rejectsUnchanged(
        () => edit(returned, original: small.id),
        isA<ArgumentError>(),
      );
      await edit(returned, original: small.id, amount: 1000);
      expect((await repo.entry(returned.id)).originalTransactionId, small.id);
      await repo.deleteManual(original.id);
      expect((await repo.entry(returned.id)).originalTransactionId, small.id);
    },
  );

  test('invalid original links, self links and returns predating expenses are rejected', () async {
    final original = await add();
    final income = await add(kind: TransactionKind.income);
    for (final kind in [
      TransactionKind.refund,
      TransactionKind.reimbursement,
    ]) {
      await rejectsUnchanged(
        () => add(kind: kind, original: income.id),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => add(kind: kind, original: 'missing'),
        isA<StateError>(),
      );
      await rejectsUnchanged(
        () => add(kind: kind, original: original.id, date: day.addDays(-1)),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => edit(
          original,
          kind: kind,
          direction: EntryDirection.credit,
          original: original.id,
        ),
        isA<ArgumentError>(),
      );
    }
    await rejectsUnchanged(
      () => add(original: original.id),
      isA<ArgumentError>(),
    );
    await rejectsUnchanged(
      () => add(kind: TransactionKind.income, original: original.id),
      isA<ArgumentError>(),
    );
  });

  test(
    'original expense edits cannot invalidate linked returns or refund totals',
    () async {
      final original = await add();
      await add(
        kind: TransactionKind.refund,
        original: original.id,
        amount: 6000,
        date: day.addDays(1),
      );
      await add(
        kind: TransactionKind.reimbursement,
        original: original.id,
        amount: 500,
        date: day.addDays(2),
      );
      await rejectsUnchanged(
        () => edit(original, amount: 5999),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => edit(original, date: day.addDays(2)),
        isA<StateError>(),
      );
      await rejectsUnchanged(
        () => edit(
          original,
          kind: TransactionKind.income,
          direction: EntryDirection.credit,
        ),
        isA<StateError>(),
      );
      await edit(original, amount: 6000, date: day.addDays(1));
      expect((await repo.entry(original.id)).amount.paise, 6000);
    },
  );

  test(
    'deleting an original is blocked atomically until all returns are deleted',
    () async {
      final original = await add();
      final refund = await add(
        kind: TransactionKind.refund,
        original: original.id,
        amount: 100,
      );
      final reimbursement = await add(
        kind: TransactionKind.reimbursement,
        original: original.id,
        amount: 100,
      );
      await rejectsUnchanged(
        () => repo.deleteManual(original.id),
        isA<SqliteException>(),
      );
      await repo.deleteManual(refund.id);
      await rejectsUnchanged(
        () => repo.deleteManual(original.id),
        isA<SqliteException>(),
      );
      await repo.deleteManual(reimbursement.id);
      await repo.deleteManual(original.id);
      expect(await repo.transactions(), isEmpty);
      expect(
        (await db.select(db.changeLogs).get()).where(
          (l) => l.action == 'delete',
        ),
        hasLength(3),
      );
    },
  );

  test('imported source or batch evidence cannot be edited/deleted as manual entries', () async {
    await db.customStatement(
      'INSERT INTO import_batches (id, account_id, file_hash, created_at) VALUES (?, ?, ?, ?)',
      ['batch', bank.id, 'hash', clock.nowUtc().toIso8601String()],
    );
    for (final source in ['import', 'derived']) {
      final original = await add();
      await db.customStatement(
        'UPDATE ledger_entries SET source = ?, import_batch_id = ? WHERE id = ?',
        [source, 'batch', original.id],
      );
      await rejectsUnchanged(() => edit(original), isA<StateError>());
      await rejectsUnchanged(
        () => repo.deleteManual(original.id),
        isA<StateError>(),
      );
    }
    final manual = await add();
    for (final statement in [
      ("UPDATE ledger_entries SET source = 'import' WHERE id = ?", [manual.id]),
      (
        "UPDATE ledger_entries SET import_batch_id = 'batch' WHERE id = ?",
        [manual.id],
      ),
    ]) {
      await rejectsUnchanged(
        () => db.customStatement(statement.$1, statement.$2),
        isA<SqliteException>().having(
          (e) => e.resultCode,
          'SQLite constraint result code',
          19,
        ),
      );
    }
  });

  test(
    'opening date is inclusive and cannot be advanced past historical entries',
    () async {
      final original = await add(date: opening);
      await rejectsUnchanged(
        () => add(date: opening.addDays(-1)),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => edit(original, date: opening.addDays(-1)),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => repo.editAccount(
          id: bank.id,
          name: 'Bank',
          openingDate: opening.addDays(1),
          openingBalance: Money.zero,
          archived: false,
        ),
        isA<StateError>(),
      );
      await repo.editAccount(
        id: bank.id,
        name: 'Bank',
        openingDate: opening,
        openingBalance: const Money(100),
        archived: false,
      );
      expect((await repo.account(bank.id)).openingBalance.paise, 100);
      final lateAccount = await repo.createAccount(
        name: 'Later',
        type: AccountType.wallet,
        openingDate: day,
      );
      await rejectsUnchanged(
        () => repo.move(
          fromAccountId: bank.id,
          toAccountId: lateAccount.id,
          date: day.addDays(-1),
          amount: const Money(100),
        ),
        isA<ArgumentError>(),
      );
      expect(
        await repo.move(
          fromAccountId: bank.id,
          toAccountId: lateAccount.id,
          date: day,
          amount: const Money(100),
        ),
        hasLength(2),
      );
    },
  );

  test('archived accounts preserve readable history but reject new/edited entries and either movement leg', () async {
    final original = await add();
    await archive(bank);
    expect((await repo.entry(original.id)).accountId, bank.id);
    expect(
      (await repo.transactions(accountId: bank.id)).single.id,
      original.id,
    );
    await rejectsUnchanged(() => add(), isA<StateError>());
    await rejectsUnchanged(() => edit(original), isA<StateError>());
    for (final pair in [(bank.id, cash.id), (cash.id, bank.id)]) {
      await rejectsUnchanged(
        () => repo.move(
          fromAccountId: pair.$1,
          toAccountId: pair.$2,
          date: day,
          amount: const Money(100),
        ),
        isA<StateError>(),
      );
    }
    await archive(card);
    await rejectsUnchanged(
      () => repo.move(
        fromAccountId: cash.id,
        toAccountId: card.id,
        date: day,
        amount: const Money(100),
        kind: TransactionKind.cardPayment,
      ),
      isA<StateError>(),
    );
    await archive(bank, archived: false);
    expect(await add(), isA<LedgerTransaction>());
  });

  test('archived categories keep historical links but cannot categorize new or edited entries', () async {
    final original = await add(categoryId: food.id);
    await categoryRepo.editCategory(
      id: food.id,
      name: 'Old food',
      archived: true,
      parentId: null,
    );
    expect((await repo.entry(original.id)).categoryId, food.id);
    expect(
      (await repo.transactions(categoryId: food.id)).single.id,
      original.id,
    );
    await rejectsUnchanged(() => add(categoryId: food.id), isA<StateError>());
    await rejectsUnchanged(
      () => edit(original, categoryId: food.id),
      isA<StateError>(),
    );
    await edit(original);
    expect((await repo.entry(original.id)).categoryId, isNull);
  });

  group('loans, investments and entry detail fields', () {
    late Account loan;

    setUp(() async {
      loan = await repo.createAccount(
        name: 'Home loan',
        type: AccountType.loan,
        openingDate: opening,
        openingBalance: Money.fromRupees(-100000),
      );
    });

    test('a loan account stores its negative opening balance', () async {
      final read = await repo.account(loan.id);
      expect(read.type, AccountType.loan);
      expect(read.openingBalance, Money.fromRupees(-100000));
    });

    test('transfers work bank to loan and loan to bank', () async {
      final emi = await repo.move(
        fromAccountId: bank.id,
        toAccountId: loan.id,
        date: day,
        amount: Money.fromRupees(10000),
      );
      final disbursement = await repo.move(
        fromAccountId: loan.id,
        toAccountId: bank.id,
        date: day,
        amount: Money.fromRupees(5000),
      );
      expect(emi.map((l) => l.accountId), [bank.id, loan.id]);
      expect(disbursement.map((l) => l.accountId), [loan.id, bank.id]);
      expect(
        await repo.transactions(kind: TransactionKind.transfer),
        hasLength(4),
      );
    });

    test('a card payment cannot come from a loan', () async {
      await rejectsUnchanged(
        () => repo.move(
          fromAccountId: loan.id,
          toAccountId: card.id,
          date: day,
          amount: const Money(100),
          kind: TransactionKind.cardPayment,
        ),
        isA<ArgumentError>(),
      );
      // A loan is still not a valid card-payment target either.
      await rejectsUnchanged(
        () => repo.move(
          fromAccountId: bank.id,
          toAccountId: loan.id,
          date: day,
          amount: const Money(100),
          kind: TransactionKind.cardPayment,
        ),
        isA<ArgumentError>(),
      );
    });

    test('investments work in both directions and are reviewed', () async {
      for (final direction in EntryDirection.values) {
        final value = await add(
          kind: TransactionKind.investment,
          direction: direction,
        );
        final read = await repo.entry(value.id);
        expect(read.kind, TransactionKind.investment);
        expect(read.direction, direction);
        expect(read.categoryId, isNull);
        expect(read.reviewed, isTrue);
      }
      final cashSide = await add(
        accountId: cash.id,
        kind: TransactionKind.investment,
        direction: EntryDirection.debit,
      );
      expect((await repo.entry(cashSide.id)).accountId, cash.id);
    });

    test(
      'investments are rejected on cards, loans and with a category',
      () async {
        for (final account in [card, loan]) {
          await rejectsUnchanged(
            () => add(
              accountId: account.id,
              kind: TransactionKind.investment,
              direction: EntryDirection.debit,
            ),
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Investments move money from a bank, cash or wallet account.',
            ),
          );
        }
        await rejectsUnchanged(
          () => add(
            kind: TransactionKind.investment,
            direction: EntryDirection.debit,
            categoryId: food.id,
          ),
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Investment entries have no category.',
          ),
        );
        final existing = await add(
          kind: TransactionKind.investment,
          direction: EntryDirection.debit,
        );
        await rejectsUnchanged(
          () => edit(existing, categoryId: food.id),
          isA<ArgumentError>(),
        );
        await rejectsUnchanged(
          () => edit(existing, accountId: card.id),
          isA<ArgumentError>(),
        );
      },
    );

    test('addManual trims the merchant and stores blank as null', () async {
      final named = await add(merchant: '  Swiggy  ', note: 'Dinner');
      final read = await repo.entry(named.id);
      expect(read.merchant, 'Swiggy');
      expect(read.note, 'Dinner');
      expect(read.reviewed, isTrue);
      for (final blank in ['', '   ']) {
        final entry = await add(merchant: blank);
        expect((await repo.entry(entry.id)).merchant, isNull);
      }
      expect((await repo.entry((await add()).id)).merchant, isNull);
      expect((await repo.entry((await add()).id)).note, '');
    });

    test(
      'editManual replaces merchant and note with the passed values',
      () async {
        final original = await add(merchant: 'Swiggy', note: 'Dinner');
        await repo.editManual(
          id: original.id,
          accountId: original.accountId,
          date: original.date,
          amount: original.amount,
          direction: original.direction,
          kind: original.kind,
          merchant: '  Zomato ',
          note: 'Lunch',
        );
        var read = await repo.entry(original.id);
        expect(read.merchant, 'Zomato');
        expect(read.note, 'Lunch');
        expect(read.reviewed, isTrue);
        await repo.editManual(
          id: original.id,
          accountId: original.accountId,
          date: original.date,
          amount: original.amount,
          direction: original.direction,
          kind: original.kind,
          merchant: '   ',
          note: '',
        );
        read = await repo.entry(original.id);
        expect(read.merchant, isNull);
        expect(read.note, '');
        expect(read.reviewed, isTrue);
      },
    );

    test('both movement legs are reviewed with no merchant or note', () async {
      for (final legs in [
        await repo.move(
          fromAccountId: bank.id,
          toAccountId: loan.id,
          date: day,
          amount: const Money(100),
        ),
        await repo.move(
          fromAccountId: bank.id,
          toAccountId: card.id,
          date: day,
          amount: const Money(100),
          kind: TransactionKind.cardPayment,
        ),
      ]) {
        for (final leg in legs) {
          final read = await repo.entry(leg.id);
          expect(read.reviewed, isTrue);
          expect(read.merchant, isNull);
          expect(read.note, '');
        }
      }
    });
  });

  group('category type and parent', () {
    test('an entry needs a category of the matching type', () async {
      final income = await categoryRepo.createCategory(
        'Salary',
        type: CategoryType.income,
      );
      const mismatch = 'Category type does not match the transaction kind.';
      Matcher mismatchError() =>
          isA<ArgumentError>().having((e) => e.message, 'message', mismatch);
      await rejectsUnchanged(() => add(categoryId: income.id), mismatchError());
      await rejectsUnchanged(
        () => add(kind: TransactionKind.income, categoryId: food.id),
        mismatchError(),
      );
      await rejectsUnchanged(
        () => add(kind: TransactionKind.refund, categoryId: income.id),
        mismatchError(),
      );
      await rejectsUnchanged(
        () => add(kind: TransactionKind.reimbursement, categoryId: income.id),
        mismatchError(),
      );
      final existing = await add(categoryId: food.id);
      await rejectsUnchanged(
        () => edit(existing, categoryId: income.id),
        mismatchError(),
      );
      final ok = [
        await add(kind: TransactionKind.income, categoryId: income.id),
        await add(kind: TransactionKind.refund, categoryId: food.id),
        await add(kind: TransactionKind.reimbursement, categoryId: food.id),
        await add(categoryId: food.id),
        await add(),
        await add(kind: TransactionKind.income),
        await add(
          kind: TransactionKind.adjustment,
          direction: EntryDirection.debit,
          categoryId: income.id,
        ),
      ];
      expect(ok, hasLength(7));
    });
  });

  group('income sources on manual entries', () {
    late Category salary;

    setUp(() async {
      salary = await categoryRepo.createCategory(
        'Salary',
        type: CategoryType.income,
      );
      await db.customStatement(
        "INSERT INTO income_sources (id, name, type) VALUES ('pay', 'Employer', 'salary')",
      );
      await db.customStatement(
        "INSERT INTO income_sources (id, name, type, archived) VALUES ('old', 'Old employer', 'salary', 1)",
      );
    });

    Future<LedgerTransaction> addIncome({String? incomeSourceId}) =>
        repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(50000),
          direction: EntryDirection.credit,
          kind: TransactionKind.income,
          categoryId: salary.id,
          incomeSourceId: incomeSourceId,
        );

    test('an income entry stores its source; an expense refuses one', () async {
      final income = await addIncome(incomeSourceId: 'pay');
      expect(income.incomeSourceId, 'pay');
      expect((await repo.entry(income.id)).incomeSourceId, 'pay');
      expect((await repo.entry(income.id)).ruleId, isNull);
      expect((await stored(income.id))['incomeSourceId'], 'pay');
      final plain = await addIncome();
      expect((await repo.entry(plain.id)).incomeSourceId, isNull);
      await rejectsUnchanged(
        () => repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(100),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: food.id,
          incomeSourceId: 'pay',
        ),
        isA<ArgumentError>(),
      );
      await rejectsUnchanged(
        () => addIncome(incomeSourceId: 'missing'),
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Income source not found.',
        ),
      );
    });

    test(
      'an archived source is refused on create and on reassignment',
      () async {
        await rejectsUnchanged(
          () => addIncome(incomeSourceId: 'old'),
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Income source is archived.',
          ),
        );
        final income = await addIncome(incomeSourceId: 'pay');
        await db.customStatement(
          "UPDATE income_sources SET archived = 1 WHERE id = 'pay'",
        );
        // The same assignment survives an edit of other fields.
        await repo.editManual(
          id: income.id,
          accountId: income.accountId,
          date: income.date,
          amount: income.amount,
          direction: income.direction,
          kind: income.kind,
          categoryId: salary.id,
          narration: 'Edited',
          merchant: null,
          note: 'note',
          incomeSourceId: 'pay',
        );
        final edited = await repo.entry(income.id);
        expect(edited.note, 'note');
        expect(edited.incomeSourceId, 'pay');
        await rejectsUnchanged(
          () => repo.editManual(
            id: income.id,
            accountId: income.accountId,
            date: income.date,
            amount: income.amount,
            direction: income.direction,
            kind: income.kind,
            categoryId: salary.id,
            merchant: null,
            note: '',
            incomeSourceId: 'old',
          ),
          isA<StateError>(),
        );
        // Switching the kind to expense must drop the source first.
        await rejectsUnchanged(
          () => repo.editManual(
            id: income.id,
            accountId: income.accountId,
            date: income.date,
            amount: income.amount,
            direction: EntryDirection.debit,
            kind: TransactionKind.expense,
            categoryId: food.id,
            merchant: null,
            note: '',
            incomeSourceId: 'pay',
          ),
          isA<ArgumentError>(),
        );
        await repo.editManual(
          id: income.id,
          accountId: income.accountId,
          date: income.date,
          amount: income.amount,
          direction: income.direction,
          kind: income.kind,
          categoryId: salary.id,
          merchant: null,
          note: '',
        );
        expect((await repo.entry(income.id)).incomeSourceId, isNull);
      },
    );
  });

  group('deleteManual and recurring-schedule outcomes', () {
    final matchedError = isA<StateError>().having(
      (e) => e.message,
      'message',
      'This entry is matched to a recurring schedule. Unmatch it first.',
    );

    setUp(() async {
      await db.customStatement(
        'INSERT INTO recurring_schedules '
        '(id, type, name, day_of_month, account_id, start_month, created_at, updated_at) '
        "VALUES ('rent', 'rent', 'Rent', 1, ?, '2024-01', "
        "'2024-01-01T00:00:00.000Z', '2024-01-01T00:00:00.000Z')",
        [bank.id],
      );
    });

    Future<void> outcome(String month, {String? entryId}) => db.customStatement(
      'INSERT INTO expected_entries '
      '(id, schedule_id, month, status, ledger_entry_id, created_at) '
      "VALUES (?, 'rent', ?, ?, ?, '2024-03-01T00:00:00.000Z')",
      [
        'outcome-$month',
        month,
        entryId == null ? 'skipped' : 'matched',
        entryId,
      ],
    );

    Future<int> outcomes() async =>
        (await db.select(db.expectedEntries).get()).length;

    test('a matched single entry is refused with nothing written', () async {
      final paid = await add(categoryId: food.id);
      final other = await add(categoryId: food.id);
      await outcome('2024-02', entryId: paid.id);
      await rejectsUnchanged(() => repo.deleteManual(paid.id), matchedError);
      expect(await outcomes(), 1);
      expect(await db.select(db.changeLogs).get(), isEmpty);
      expect(await repo.transactions(), hasLength(2));
      // An unmatched entry is unaffected by another entry's outcome.
      await repo.deleteManual(other.id);
      expect((await repo.transactions()).map((t) => t.id), [paid.id]);
    });

    for (final matchedLeg in [0, 1]) {
      test(
        'a transfer is refused from either leg when leg $matchedLeg is matched',
        () async {
          final legs = await repo.move(
            fromAccountId: bank.id,
            toAccountId: cash.id,
            date: day,
            amount: const Money(4500),
          );
          await outcome('2024-02', entryId: legs[matchedLeg].id);
          // The leg asked for, and the transfer whose OTHER leg is matched.
          for (final leg in legs) {
            await rejectsUnchanged(
              () => repo.deleteManual(leg.id),
              matchedError,
            );
          }
          expect(await repo.transactions(), hasLength(2));
          expect(await db.select(db.movementLinks).get(), hasLength(1));
          expect(await db.select(db.changeLogs).get(), isEmpty);
          expect(await outcomes(), 1);
        },
      );
    }

    test('unmatching, or a skipped month, lets the delete through', () async {
      final paid = await add(categoryId: food.id);
      await outcome('2024-01');
      await outcome('2024-02', entryId: paid.id);
      await rejectsUnchanged(() => repo.deleteManual(paid.id), matchedError);
      await db.customStatement(
        "DELETE FROM expected_entries WHERE id = 'outcome-2024-02'",
      );
      await repo.deleteManual(paid.id);
      expect(await repo.transactions(), isEmpty);
      expect(await outcomes(), 1);
      expect((await db.select(db.changeLogs).get()).map((l) => l.action), [
        'delete',
      ]);
    });

    final moveError = isA<StateError>().having(
      (e) => e.message,
      'message',
      'Unmatch this entry from its schedule first.',
    );

    test('editManual refuses to move a matched entry to another account or '
        'direction, with nothing written', () async {
      final paid = await add(categoryId: food.id);
      await outcome('2024-02', entryId: paid.id);
      await rejectsUnchanged(
        () => edit(paid, accountId: cash.id, categoryId: food.id),
        moveError,
      );
      await rejectsUnchanged(
        () => edit(
          paid,
          kind: TransactionKind.income,
          direction: EntryDirection.credit,
        ),
        moveError,
      );
      expect(await outcomes(), 1);
    });

    test('editManual lets a matched entry change its amount, date and '
        'note', () async {
      final paid = await add(categoryId: food.id);
      await outcome('2024-02', entryId: paid.id);
      await edit(
        paid,
        amount: 12345,
        date: LocalDate(2024, 2, 28),
        categoryId: food.id,
        note: 'more',
      );
      final edited = await repo.entry(paid.id);
      expect(edited.amount, const Money(12345));
      expect(edited.date, LocalDate(2024, 2, 28));
      expect(edited.note, 'more');
      expect(edited.accountId, bank.id);
      expect(
        (await db.select(db.expectedEntries).getSingle()).ledgerEntryId,
        paid.id,
      );
    });

    test('editManual still moves an unmatched entry', () async {
      final paid = await add(categoryId: food.id);
      await outcome('2024-01');
      await edit(paid, accountId: cash.id, categoryId: food.id);
      expect((await repo.entry(paid.id)).accountId, cash.id);
    });
  });

  group('an entry linked to an investment transaction (TASK-086)', () {
    const linkedMessage =
        'This entry is linked to an investment transaction. Unlink it first.';
    final refusedLinked = throwsA(
      isA<StateError>().having((e) => e.message, 'message', linkedMessage),
    );
    late LedgerTransaction sip;

    // Links one synthetic investment transaction to [entryId] directly; the
    // link rule itself is tested with InvestmentRepository.
    Future<void> linkInvestment(String entryId, int paise) async {
      await db.customStatement(
        'INSERT INTO instrument_categories (id, name, asset_class) '
        "VALUES ('cat-x', 'Synthetic', 'equity')",
      );
      await db.customStatement(
        'INSERT INTO instruments (id, category_id, name, valuation_method) '
        "VALUES ('ins-x', 'cat-x', 'Synthetic fund', 'manual')",
      );
      await db.customStatement(
        'INSERT INTO holdings (id, instrument_id, account_ref, opened_on) '
        "VALUES ('hold-x', 'ins-x', '', '2024-01-01')",
      );
      await db.customStatement(
        'INSERT INTO investment_txns (id, holding_id, date, type, '
        'amount_paise, source, ledger_entry_id, created_at, updated_at) '
        "VALUES ('itx-x', 'hold-x', '2024-02-29', 'buy', $paise, 'manual', "
        "'$entryId', '2024-03-01T00:00:00.000Z', '2024-03-01T00:00:00.000Z')",
      );
    }

    Future<void> unlinkInvestment() =>
        db.customStatement('UPDATE investment_txns SET ledger_entry_id = NULL');

    setUp(() async {
      sip = await add(
        kind: TransactionKind.investment,
        direction: EntryDirection.debit,
        amount: 2500000,
      );
      await linkInvestment(sip.id, 2500000);
    });

    test('editManual changing account, date, amount, direction or kind is '
        'refused and writes nothing', () async {
      final changes = <String, Future<void> Function()>{
        'account': () => edit(sip, accountId: cash.id),
        'date': () => edit(sip, date: LocalDate(2024, 2, 28)),
        'amount': () => edit(sip, amount: 2500001),
        'direction': () => edit(sip, direction: EntryDirection.credit),
        'kind': () => edit(
          sip,
          kind: TransactionKind.expense,
          direction: EntryDirection.debit,
          categoryId: food.id,
        ),
      };
      for (final change in changes.entries) {
        final before = await snapshot();
        await expectLater(change.value, refusedLinked, reason: change.key);
        expect(await snapshot(), before, reason: change.key);
      }
    });

    test(
      'editManual changing note, narration or merchant is allowed',
      () async {
        await edit(
          sip,
          note: 'monthly',
          narration: 'SIP renamed',
          merchant: 'Synthetic AMC',
        );
        final read = await repo.entry(sip.id);
        expect(read.note, 'monthly');
        expect(read.narration, 'SIP renamed');
        expect(read.merchant, 'Synthetic AMC');
        expect(read.amount, const Money(2500000));
      },
    );

    test('deleteManual is refused and writes nothing', () async {
      final before = await snapshot();
      await expectLater(() => repo.deleteManual(sip.id), refusedLinked);
      expect(await snapshot(), before);
    });

    test('after unlink, edit and delete work again', () async {
      await unlinkInvestment();
      await edit(sip, amount: 2400000);
      expect((await repo.entry(sip.id)).amount, const Money(2400000));
      await repo.deleteManual(sip.id);
      expect(
        await db
            .customSelect("SELECT 1 FROM ledger_entries WHERE id = '${sip.id}'")
            .get(),
        isEmpty,
      );
    });
  });
}
