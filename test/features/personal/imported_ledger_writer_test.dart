import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/income/data/income_source_repository.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late PersonalRepository repo;
  late CategoryRepository categories;
  late ImportedLedgerWriter writer;
  late FixedClock clock;
  late SequentialIdGenerator ids;

  final opening = LocalDate(2025, 1, 1);
  final day = LocalDate(2025, 2, 10);

  late Account bank;
  late Account bank2;
  late Account manualCash;
  late Account statementCash;
  late Account card;
  late Account manualCard;
  late Category food;
  late Category salary;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2025, 2, 15, 9));
    ids = SequentialIdGenerator();
    repo = PersonalRepository(database: db, clock: clock, ids: ids);
    categories = CategoryRepository(database: db, clock: clock, ids: ids);
    writer = ImportedLedgerWriter(db, clock: clock, ids: ids);

    Future<void> markStatement(String id) =>
        (db.update(db.accounts)..where((t) => t.id.equals(id))).write(
          const AccountsCompanion(tracking: Value('statement')),
        );

    bank = await repo.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    await markStatement(bank.id);

    bank2 = await repo.createAccount(
      name: 'Savings Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    await markStatement(bank2.id);

    manualCash = await repo.createAccount(
      name: 'Wallet Cash',
      type: AccountType.cash,
      openingDate: opening,
    );

    statementCash = await repo.createAccount(
      name: 'Statement Cash',
      type: AccountType.cash,
      openingDate: opening,
    );
    await markStatement(statementCash.id);

    card = await repo.createAccount(
      name: 'Travel Card',
      type: AccountType.creditCard,
      openingDate: opening,
    );
    await markStatement(card.id);

    manualCard = await repo.createAccount(
      name: 'Manual Card',
      type: AccountType.creditCard,
      openingDate: opening,
    );

    food = await categories.createCategory('Food', type: CategoryType.expense);
    salary = await categories.createCategory(
      'Salary',
      type: CategoryType.income,
    );
  });

  Future<String> createBatch({
    String? accountId,
    String status = 'staged',
  }) async {
    final batchId = ids.newId();
    final nowIso = clock.nowUtc().toIso8601String();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: batchId,
            accountId: accountId ?? bank.id,
            fileHash: 'hash-$batchId',
            status: Value(status),
            reconcileStatus: Value(
              status == 'staged' ? 'pending' : 'reconciled',
            ),
            committedAt: Value(status == 'staged' ? null : nowIso),
            undoneAt: Value(status == 'undone' ? nowIso : null),
            createdAt: nowIso,
          ),
        );
    return batchId;
  }

  Future<Map<String, List<Map<String, dynamic>>>> snapshot() async {
    Future<List<Map<String, dynamic>>> dump(String table) async {
      final rows = await db
          .customSelect('SELECT * FROM $table ORDER BY id')
          .get();
      return [for (final r in rows) r.data];
    }

    return {
      'accounts': await dump('accounts'),
      'categories': await dump('categories'),
      'import_batches': await dump('import_batches'),
      'import_rows': await dump('import_rows'),
      'ledger_entries': await dump('ledger_entries'),
      'movement_links': await dump('movement_links'),
      'attachments': await dump('attachments'),
      'attachment_links': await dump('attachment_links'),
      'change_logs': await dump('change_logs'),
    };
  }

  Future<void> rejectsUnchanged(
    Future<Object?> Function() action,
    Matcher errorMatcher,
  ) async {
    final before = await snapshot();
    await expectLater(action, throwsA(errorMatcher));
    expect(await snapshot(), before);
  }

  Future<LedgerRow> rawEntry(String id) =>
      (db.select(db.ledgerEntries)..where((t) => t.id.equals(id))).getSingle();

  Future<List<ChangeLog>> auditsFor(String entityId) =>
      (db.select(db.changeLogs)
            ..where((t) => t.entityId.equals(entityId))
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  group('insertImported', () {
    test(
      'inserts imported entry with verbatim narration and no audit',
      () async {
        final batchId = await createBatch();
        const rawNarration = '  ATM WDL\tREF-100  ';

        final inserted = await writer.insertImported(
          batchId: batchId,
          accountId: bank.id,
          date: day,
          amount: const Money(25000),
          direction: EntryDirection.debit,
          narration: rawNarration,
          merchant: '  Corner Cafe  ',
          note: 'bill paid',
        );

        expect(inserted.source, 'import');
        expect(inserted.importBatchId, batchId);
        expect(inserted.kind, TransactionKind.unclassified);
        expect(inserted.reviewed, isFalse);
        expect(inserted.narration, rawNarration);
        expect(inserted.merchant, 'Corner Cafe');
        expect(await auditsFor(inserted.id), isEmpty);

        final blankMerchant = await writer.insertImported(
          batchId: batchId,
          accountId: bank.id,
          date: day,
          amount: const Money(1000),
          direction: EntryDirection.credit,
          narration: 'INTEREST',
          merchant: '   \t ',
          reviewed: true,
        );
        expect(blankMerchant.merchant, isNull);
        expect(blankMerchant.reviewed, isTrue);
      },
    );

    test(
      'rejects wrong account, batch state, kind, amount, archived & date',
      () async {
        final stagedId = await createBatch();
        final committedId = await createBatch(
          accountId: bank2.id,
          status: 'committed',
        );
        final undoneId = await createBatch(
          accountId: bank2.id,
          status: 'undone',
        );

        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: 'missing',
            accountId: bank.id,
            date: day,
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isStateError,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: stagedId,
            accountId: bank2.id,
            date: day,
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isStateError,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: committedId,
            accountId: bank2.id,
            date: day,
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isStateError,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: undoneId,
            accountId: bank2.id,
            date: day,
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isStateError,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: stagedId,
            accountId: bank.id,
            date: day,
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
            kind: TransactionKind.transfer,
          ),
          isArgumentError,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: stagedId,
            accountId: bank.id,
            date: day,
            amount: Money.zero,
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isArgumentError,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: stagedId,
            accountId: bank.id,
            date: opening.addDays(-1),
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isArgumentError,
        );

        await repo.editAccount(
          id: bank.id,
          name: bank.name,
          openingDate: bank.openingDate,
          openingBalance: bank.openingBalance,
          archived: true,
        );
        await rejectsUnchanged(
          () => writer.insertImported(
            batchId: stagedId,
            accountId: bank.id,
            date: day,
            amount: const Money(1000),
            direction: EntryDirection.debit,
            narration: 'x',
          ),
          isStateError,
        );
      },
    );

    test('writes ruleId and incomeSourceId; the validator checks both '
        '(TASK-049)', () async {
      final batchId = await createBatch();
      final rules = RuleRepository(db, clock: clock, ids: ids);
      final sources = IncomeSourceRepository(db, ids: ids);
      final job = await sources.create(
        name: 'Job',
        type: IncomeSourceType.salary,
      );
      final oldJob = await sources.create(
        name: 'Old job',
        type: IncomeSourceType.salary,
      );
      await sources.setArchived(oldJob.id, true);
      final rule = await rules.create(
        name: 'Payroll',
        source: RuleSource.manual,
        conditions: [NarrationContains('payroll')],
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: salary.id,
          incomeSourceId: job.id,
        ),
      );

      final inserted = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(500000),
        direction: EntryDirection.credit,
        narration: 'PAYROLL FEB',
        kind: TransactionKind.income,
        categoryId: salary.id,
        ruleId: rule.id,
        incomeSourceId: job.id,
      );
      expect(inserted.ruleId, rule.id);
      expect(inserted.incomeSourceId, job.id);
      expect(inserted.reviewed, isFalse);
      final raw = await rawEntry(inserted.id);
      expect(raw.ruleId, rule.id);
      expect(raw.incomeSourceId, job.id);

      Future<Object?> insert({
        String? ruleId,
        String? incomeSourceId,
        TransactionKind kind = TransactionKind.income,
      }) => writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(1000),
        direction: EntryDirection.credit,
        narration: 'x',
        kind: kind,
        ruleId: ruleId,
        incomeSourceId: incomeSourceId,
      );
      await rejectsUnchanged(
        () => insert(ruleId: 'missing-rule'),
        isStateError,
      );
      await rejectsUnchanged(
        () => insert(incomeSourceId: 'missing-source'),
        isStateError,
      );
      await rejectsUnchanged(
        () => insert(incomeSourceId: oldJob.id),
        isStateError,
      );
      await rejectsUnchanged(
        () =>
            insert(incomeSourceId: job.id, kind: TransactionKind.unclassified),
        isArgumentError,
      );
    });
  });

  group('addDerivedCounterLeg', () {
    test('creates ATM cash derived credit leg and links both legs', () async {
      final batchId = await createBatch();
      final debit = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(300000),
        direction: EntryDirection.debit,
        narration: 'ATM WDL',
        reviewed: true,
      );

      clock.advance(const Duration(minutes: 5));
      final legs = await writer.addDerivedCounterLeg(
        importedEntryId: debit.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.transfer,
      );

      expect(legs, hasLength(2));
      expect(legs[0].id, debit.id);
      expect(legs[0].direction, EntryDirection.debit);
      expect(legs[0].source, 'import');
      expect(legs[0].kind, TransactionKind.transfer);

      final derived = legs[1];
      expect(derived.accountId, manualCash.id);
      expect(derived.direction, EntryDirection.credit);
      expect(derived.source, 'derived');
      expect(derived.kind, TransactionKind.transfer);
      expect(derived.date, day);
      expect(derived.amount, const Money(300000));
      expect(derived.narration, 'ATM WDL');
      expect(derived.importBatchId, batchId);
      expect(derived.reviewed, isTrue);
      expect(derived.linkGroupId, isNotNull);
      expect(derived.linkGroupId, legs[0].linkGroupId);

      final link = await (db.select(
        db.movementLinks,
      )..where((t) => t.id.equals(derived.linkGroupId!))).getSingle();
      expect(link.kind, 'transfer');

      final logs = await auditsFor(debit.id);
      expect(logs, hasLength(1));
      expect(logs.single.action, 'link');
      expect(await auditsFor(derived.id), isEmpty);
    });

    test('creates cardPayment derived debit leg on manual cash and orders debit first', () async {
      final batchId = await createBatch(accountId: card.id);
      final cardCredit = await writer.insertImported(
        batchId: batchId,
        accountId: card.id,
        date: day,
        amount: const Money(150000),
        direction: EntryDirection.credit,
        narration: 'CASH DEPOSIT CARD BILL',
      );

      final legs = await writer.addDerivedCounterLeg(
        importedEntryId: cardCredit.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.cardPayment,
      );

      expect(legs[0].accountId, manualCash.id);
      expect(legs[0].direction, EntryDirection.debit);
      expect(legs[0].source, 'derived');
      expect(legs[1].id, cardCredit.id);
      expect(legs[1].direction, EntryDirection.credit);
      expect(legs[1].source, 'import');
      expect(legs[0].linkGroupId, legs[1].linkGroupId);
    });

    test('rejects statement counter, invalid account types, non-staged, pre-opening, etc.', () async {
      final batchId = await createBatch();
      final imp = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: opening,
        amount: const Money(10000),
        direction: EntryDirection.debit,
        narration: 'ATM',
      );
      final classified = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(2000),
        direction: EntryDirection.debit,
        narration: 'CAFE',
        kind: TransactionKind.expense,
        categoryId: food.id,
      );
      final manual = await repo.addManual(
        accountId: bank.id,
        date: day,
        amount: const Money(5000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: food.id,
      );
      final laterCash = await repo.createAccount(
        name: 'New Cash',
        type: AccountType.cash,
        openingDate: LocalDate(2025, 2, 1),
      );

      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp.id,
          counterAccountId: statementCash.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp.id,
          counterAccountId: manualCard.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp.id,
          counterAccountId: bank.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp.id,
          counterAccountId: laterCash.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp.id,
          counterAccountId: manualCash.id,
          kind: TransactionKind.expense,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: classified.id,
          counterAccountId: manualCash.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: manual.id,
          counterAccountId: manualCash.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );

      // Archived counter rejected
      final deadCash = await repo.createAccount(
        name: 'Old Cash',
        type: AccountType.cash,
        openingDate: opening,
      );
      await repo.editAccount(
        id: deadCash.id,
        name: deadCash.name,
        openingDate: deadCash.openingDate,
        openingBalance: deadCash.openingBalance,
        archived: true,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp.id,
          counterAccountId: deadCash.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );

      // Already linked & derived entry rejected
      final legs = await writer.addDerivedCounterLeg(
        importedEntryId: imp.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.transfer,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: legs[0].id,
          counterAccountId: bank2.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: legs[1].id,
          counterAccountId: bank2.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );

      // Committed batch rejected
      final batch2 = await createBatch(accountId: bank2.id);
      final imp2 = await writer.insertImported(
        batchId: batch2,
        accountId: bank2.id,
        date: day,
        amount: const Money(1000),
        direction: EntryDirection.debit,
        narration: 'x',
      );
      await (db.update(
        db.importBatches,
      )..where((t) => t.id.equals(batch2))).write(
        ImportBatchesCompanion(
          status: const Value('committed'),
          reconcileStatus: const Value('reconciled'),
          committedAt: Value(clock.nowUtc().toIso8601String()),
        ),
      );
      await rejectsUnchanged(
        () => writer.addDerivedCounterLeg(
          importedEntryId: imp2.id,
          counterAccountId: manualCash.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );
    });
  });

  group('classifyImported', () {
    test('updates classification, preserves immutable evidence, and audits previous JSON', () async {
      final batchId = await createBatch();
      final imp = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(42000),
        direction: EntryDirection.debit,
        narration: 'POS CAFE 9912',
        note: 'initial',
      );
      final beforeRow = await rawEntry(imp.id);

      clock.advance(const Duration(hours: 1));
      await writer.classifyImported(
        imp.id,
        kind: TransactionKind.expense,
        categoryId: food.id,
        merchant: '  Corner Cafe ',
        note: 'lunch',
      );

      final afterRow = await rawEntry(imp.id);
      expect(afterRow.kind, 'expense');
      expect(afterRow.categoryId, food.id);
      expect(afterRow.merchant, 'Corner Cafe');
      expect(afterRow.note, 'lunch');
      expect(afterRow.reviewed, isTrue);
      expect(afterRow.updatedAt, clock.nowUtc().toIso8601String());

      // All immutable statement columns stayed identical.
      expect(afterRow.accountId, beforeRow.accountId);
      expect(afterRow.date, beforeRow.date);
      expect(afterRow.amountPaise, beforeRow.amountPaise);
      expect(afterRow.direction, beforeRow.direction);
      expect(afterRow.narration, beforeRow.narration);
      expect(afterRow.source, beforeRow.source);
      expect(afterRow.importBatchId, beforeRow.importBatchId);
      expect(afterRow.createdAt, beforeRow.createdAt);

      final logs = await auditsFor(imp.id);
      expect(logs, hasLength(1));
      expect(logs.single.action, 'classify');
      expect(jsonDecode(logs.single.previousJson), beforeRow.toJson());

      // Blank merchant collapses to null and reviewed can be set false.
      await writer.classifyImported(
        imp.id,
        kind: TransactionKind.unclassified,
        merchant: '   ',
        note: '',
        reviewed: false,
      );
      final resetRow = await rawEntry(imp.id);
      expect(resetRow.merchant, isNull);
      expect(resetRow.categoryId, isNull);
      expect(resetRow.reviewed, isFalse);
    });

    test('rejects category mismatch, linked/derived/manual entries, movements, and expense with return', () async {
      final batchId = await createBatch();
      final imp = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(10000),
        direction: EntryDirection.debit,
        narration: 'UPI SHOP',
      );
      final linkTarget = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(5000),
        direction: EntryDirection.debit,
        narration: 'ATM',
      );
      final legs = await writer.addDerivedCounterLeg(
        importedEntryId: linkTarget.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.transfer,
      );
      final manual = await repo.addManual(
        accountId: bank.id,
        date: day,
        amount: const Money(5000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: food.id,
      );

      await rejectsUnchanged(
        () => writer.classifyImported(
          imp.id,
          kind: TransactionKind.expense,
          categoryId: salary.id,
          note: '',
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.classifyImported(
          imp.id,
          kind: TransactionKind.transfer,
          note: '',
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.classifyImported(
          legs[0].id,
          kind: TransactionKind.expense,
          categoryId: food.id,
          note: '',
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.classifyImported(
          legs[1].id,
          kind: TransactionKind.expense,
          categoryId: food.id,
          note: '',
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.classifyImported(
          manual.id,
          kind: TransactionKind.expense,
          categoryId: food.id,
          note: '',
        ),
        isStateError,
      );

      // Expense with linked return cannot leave expense, but can update note.
      await writer.classifyImported(
        imp.id,
        kind: TransactionKind.expense,
        categoryId: food.id,
        note: 'orig',
      );
      await repo.addManual(
        accountId: bank.id,
        date: day,
        amount: const Money(2000),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        originalTransactionId: imp.id,
      );
      await rejectsUnchanged(
        () => writer.classifyImported(
          imp.id,
          kind: TransactionKind.unclassified,
          note: 'changed',
        ),
        isStateError,
      );
      await writer.classifyImported(
        imp.id,
        kind: TransactionKind.expense,
        categoryId: food.id,
        merchant: 'Updated Store',
        note: 'kept expense',
      );
      expect((await rawEntry(imp.id)).note, 'kept expense');
    });
  });

  group('linkPair and unlinkPair', () {
    test(
      'links bank debit and card credit up to +/-7 days and unlinks cleanly',
      () async {
        final b1 = await createBatch(accountId: bank.id);
        final b2 = await createBatch(accountId: card.id);

        final bankDebit = await writer.insertImported(
          batchId: b1,
          accountId: bank.id,
          date: LocalDate(2025, 2, 1),
          amount: const Money(50000),
          direction: EntryDirection.debit,
          narration: 'CARD BILL PAY',
        );
        final cardCredit = await writer.insertImported(
          batchId: b2,
          accountId: card.id,
          date: LocalDate(2025, 2, 8), // +7 days inclusive
          amount: const Money(50000),
          direction: EntryDirection.credit,
          narration: 'PAYMENT RECEIVED',
        );

        final debitBefore = await rawEntry(bankDebit.id);
        final creditBefore = await rawEntry(cardCredit.id);

        final linkId = await writer.linkPair(
          debitEntryId: bankDebit.id,
          creditEntryId: cardCredit.id,
          kind: TransactionKind.cardPayment,
        );

        final dAfter = await rawEntry(bankDebit.id);
        final cAfter = await rawEntry(cardCredit.id);
        expect(dAfter.kind, 'cardPayment');
        expect(dAfter.linkGroupId, linkId);
        expect(cAfter.kind, 'cardPayment');
        expect(cAfter.linkGroupId, linkId);

        final debitLogs = await auditsFor(bankDebit.id);
        final creditLogs = await auditsFor(cardCredit.id);
        expect(debitLogs.single.action, 'link');
        expect(creditLogs.single.action, 'link');
        expect(jsonDecode(debitLogs.single.previousJson), debitBefore.toJson());
        expect(
          jsonDecode(creditLogs.single.previousJson),
          creditBefore.toJson(),
        );

        clock.advance(const Duration(minutes: 10));
        await writer.unlinkPair(linkId);

        final dUnlinked = await rawEntry(bankDebit.id);
        final cUnlinked = await rawEntry(cardCredit.id);
        expect(dUnlinked.kind, 'unclassified');
        expect(dUnlinked.linkGroupId, isNull);
        expect(cUnlinked.kind, 'unclassified');
        expect(cUnlinked.linkGroupId, isNull);
        expect(
          await (db.select(
            db.movementLinks,
          )..where((t) => t.id.equals(linkId))).getSingleOrNull(),
          isNull,
        );

        final dLogs2 = await auditsFor(bankDebit.id);
        final cLogs2 = await auditsFor(cardCredit.id);
        expect(dLogs2.map((l) => l.action).toList(), ['link', 'unlink']);
        expect(cLogs2.map((l) => l.action).toList(), ['link', 'unlink']);
        expect(jsonDecode(dLogs2[1].previousJson), dAfter.toJson());
        expect(jsonDecode(cLogs2[1].previousJson), cAfter.toJson());

        // Also allows debit 7 days AFTER credit (-7 days).
        final lateDebit = await writer.insertImported(
          batchId: b1,
          accountId: bank.id,
          date: LocalDate(2025, 2, 15),
          amount: const Money(50000),
          direction: EntryDirection.debit,
          narration: 'LATE SETTLE',
        );
        final link2 = await writer.linkPair(
          debitEntryId: lateDebit.id,
          creditEntryId: cardCredit.id,
          kind: TransactionKind.cardPayment,
        );
        expect(link2, isNotEmpty);
      },
    );

    test('rejects invalid linkPair combinations and derived/manual/missing unlinkPair', () async {
      final b1 = await createBatch(accountId: bank.id);
      final b2 = await createBatch(accountId: bank2.id);
      final bCard = await createBatch(accountId: card.id);
      final bUndone = await createBatch(accountId: card.id, status: 'undone');

      final b1Debit = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: LocalDate(2025, 2, 1),
        amount: const Money(10000),
        direction: EntryDirection.debit,
        narration: 'OUT',
      );
      final b1CreditSameAcc = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: LocalDate(2025, 2, 1),
        amount: const Money(10000),
        direction: EntryDirection.credit,
        narration: 'IN',
      );
      final b2CreditDay9 = await writer.insertImported(
        batchId: b2,
        accountId: bank2.id,
        date: LocalDate(2025, 2, 9), // 8 days apart
        amount: const Money(10000),
        direction: EntryDirection.credit,
        narration: 'LATE',
      );
      final b2CreditDiffAmt = await writer.insertImported(
        batchId: b2,
        accountId: bank2.id,
        date: LocalDate(2025, 2, 2),
        amount: const Money(9999),
        direction: EntryDirection.credit,
        narration: 'DIFF AMT',
      );
      final b2Debit = await writer.insertImported(
        batchId: b2,
        accountId: bank2.id,
        date: LocalDate(2025, 2, 2),
        amount: const Money(10000),
        direction: EntryDirection.debit,
        narration: 'WRONG DIR',
      );
      final b2Expense = await writer.insertImported(
        batchId: b2,
        accountId: bank2.id,
        date: LocalDate(2025, 2, 2),
        amount: const Money(10000),
        direction: EntryDirection.debit,
        narration: 'EXP',
        kind: TransactionKind.expense,
        categoryId: food.id,
      );
      final cardCredit = await writer.insertImported(
        batchId: bCard,
        accountId: card.id,
        date: LocalDate(2025, 2, 2),
        amount: const Money(10000),
        direction: EntryDirection.credit,
        narration: 'CARD CR',
      );
      final undoneCredit = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: LocalDate(2025, 2, 2),
        amount: const Money(10000),
        direction: EntryDirection.credit,
        narration: 'UNDONE TARGET',
      );
      await db
          .into(db.ledgerEntries)
          .insert(
            LedgerEntriesCompanion.insert(
              id: 'imp-undone-leg',
              accountId: card.id,
              date: '2025-02-02',
              amountPaise: 10000,
              direction: 'credit',
              kind: 'unclassified',
              importBatchId: Value(bUndone),
              source: const Value('import'),
              createdAt: clock.nowUtc().toIso8601String(),
              updatedAt: clock.nowUtc().toIso8601String(),
            ),
          );
      final manualPair = await repo.move(
        fromAccountId: bank.id,
        toAccountId: bank2.id,
        date: day,
        amount: const Money(5000),
        kind: TransactionKind.transfer,
      );
      final derivedTarget = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: day,
        amount: const Money(7000),
        direction: EntryDirection.debit,
        narration: 'ATM',
      );
      final derivedPair = await writer.addDerivedCounterLeg(
        importedEntryId: derivedTarget.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.transfer,
      );

      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: b2CreditDay9.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: b2CreditDiffAmt.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: b1CreditSameAcc.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: b1Debit.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: b2Debit.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: cardCredit.id,
          kind: TransactionKind.transfer,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: b2CreditDiffAmt.id,
          kind: TransactionKind.expense,
        ),
        isArgumentError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b2Expense.id,
          creditEntryId: undoneCredit.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: b1Debit.id,
          creditEntryId: 'imp-undone-leg',
          kind: TransactionKind.cardPayment,
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: manualPair[0].id,
          creditEntryId: undoneCredit.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.linkPair(
          debitEntryId: derivedPair[0].id,
          creditEntryId: undoneCredit.id,
          kind: TransactionKind.transfer,
        ),
        isStateError,
      );

      // Unlink refusals
      await rejectsUnchanged(
        () => writer.unlinkPair(derivedPair[0].linkGroupId!),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.unlinkPair(manualPair[0].linkGroupId!),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.unlinkPair('missing-link'),
        isStateError,
      );
    });
  });

  group('deleteImportedByBatch', () {
    test('deletes entries, derived legs, same-batch links, attachments links, intra-batch returns, and unlinks external partner', () async {
      final b1 = await createBatch(accountId: bank.id);
      final b2 = await createBatch(accountId: card.id);

      // 1. Cross-batch pair (bank debit in b1 <-> card credit in b2)
      final b1CardPay = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: day,
        amount: const Money(80000),
        direction: EntryDirection.debit,
        narration: 'CARD PAY',
      );
      final b2CardRec = await writer.insertImported(
        batchId: b2,
        accountId: card.id,
        date: day,
        amount: const Money(80000),
        direction: EntryDirection.credit,
        narration: 'CARD REC',
      );
      final crossLinkId = await writer.linkPair(
        debitEntryId: b1CardPay.id,
        creditEntryId: b2CardRec.id,
        kind: TransactionKind.cardPayment,
      );

      // 2. Derived counter-leg in b1 (ATM withdrawal -> manualCash)
      final b1Atm = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: day,
        amount: const Money(20000),
        direction: EntryDirection.debit,
        narration: 'ATM',
      );
      final atmLegs = await writer.addDerivedCounterLeg(
        importedEntryId: b1Atm.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.transfer,
      );

      // 3. Intra-batch expense + intra-batch refund + attachment link
      final b1Exp = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: day,
        amount: const Money(10000),
        direction: EntryDirection.debit,
        narration: 'ORDER 1',
        kind: TransactionKind.expense,
        categoryId: food.id,
      );
      final nowIso = clock.nowUtc().toIso8601String();
      await db
          .into(db.ledgerEntries)
          .insert(
            LedgerEntriesCompanion.insert(
              id: 'b1-refund',
              accountId: bank.id,
              date: day.toIso(),
              amountPaise: 5000,
              direction: 'credit',
              kind: 'refund',
              categoryId: Value(food.id),
              originalTransactionId: Value(b1Exp.id),
              importBatchId: Value(b1),
              narration: const Value('REFUND ORDER 1'),
              source: const Value('import'),
              createdAt: nowIso,
              updatedAt: nowIso,
            ),
          );
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-1',
              fileId: 'file-1',
              sha256: 'sha-1',
              displayName: 'receipt.pdf',
              mediaType: 'application/pdf',
              sizeBytes: 123,
              createdAt: nowIso,
            ),
          );
      await db
          .into(db.attachmentLinks)
          .insert(
            AttachmentLinksCompanion.insert(
              id: 'attl-1',
              attachmentId: 'att-1',
              ledgerEntryId: b1Exp.id,
            ),
          );

      // 4. Import rows in b1 (one created entry, one matched entry on manual row)
      final manualExisting = await repo.addManual(
        accountId: bank.id,
        date: day,
        amount: const Money(3333),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: food.id,
      );
      await db
          .into(db.importRows)
          .insert(
            ImportRowsCompanion.insert(
              id: 'ir-created',
              batchId: b1,
              ordinal: 0,
              evidenceJson: '{}',
              ledgerEntryId: Value(b1Exp.id),
            ),
          );
      await db
          .into(db.importRows)
          .insert(
            ImportRowsCompanion.insert(
              id: 'ir-matched',
              batchId: b1,
              ordinal: 1,
              evidenceJson: '{}',
              matchedEntryId: Value(manualExisting.id),
            ),
          );

      final deletedCount = await writer.deleteImportedByBatch(b1);
      // Deleted: b1CardPay, b1Atm, atmLegs[1] (derived), b1Exp, b1-refund = 5
      expect(deletedCount, 5);

      // External partner b2CardRec unlinked + audited; crossLinkId removed
      final partner = await rawEntry(b2CardRec.id);
      expect(partner.kind, 'unclassified');
      expect(partner.linkGroupId, isNull);
      final partnerLogs = await auditsFor(b2CardRec.id);
      expect(partnerLogs.map((l) => l.action).toList(), ['link', 'unlink']);
      expect(
        await (db.select(
          db.movementLinks,
        )..where((t) => t.id.equals(crossLinkId))).getSingleOrNull(),
        isNull,
      );
      expect(
        await (db.select(db.movementLinks)
              ..where((t) => t.id.equals(atmLegs[0].linkGroupId!)))
            .getSingleOrNull(),
        isNull,
      );

      // Attachment row preserved, attachment_link cascaded
      expect(await db.select(db.attachments).get(), hasLength(1));
      expect(await db.select(db.attachmentLinks).get(), isEmpty);

      // Batch row untouched; ir-created ledgerEntryId cleared, ir-matched kept
      final irCreated = await (db.select(
        db.importRows,
      )..where((t) => t.id.equals('ir-created'))).getSingle();
      final irMatched = await (db.select(
        db.importRows,
      )..where((t) => t.id.equals('ir-matched'))).getSingle();
      expect(irCreated.ledgerEntryId, isNull);
      expect(irMatched.matchedEntryId, manualExisting.id);
      final batchAfter = await (db.select(
        db.importBatches,
      )..where((t) => t.id.equals(b1))).getSingle();
      expect(batchAfter.status, 'staged');
    });

    test('refuses deletion without changes if later match or external/manual return exists', () async {
      final b1 = await createBatch(accountId: bank.id);
      final b2 = await createBatch(accountId: bank2.id);

      final b1Exp = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: day,
        amount: const Money(15000),
        direction: EntryDirection.debit,
        narration: 'ORDER',
        kind: TransactionKind.expense,
        categoryId: food.id,
      );

      // Case 1: manual refund pointing to b1Exp
      final manualRefund = await repo.addManual(
        accountId: bank.id,
        date: day,
        amount: const Money(5000),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        originalTransactionId: b1Exp.id,
      );
      await rejectsUnchanged(
        () => writer.deleteImportedByBatch(b1),
        isStateError,
      );
      await repo.deleteManual(manualRefund.id);

      // Case 2: b2 imported refund pointing to b1Exp
      final nowIso = clock.nowUtc().toIso8601String();
      await db
          .into(db.ledgerEntries)
          .insert(
            LedgerEntriesCompanion.insert(
              id: 'b2-refund',
              accountId: bank.id,
              date: day.toIso(),
              amountPaise: 5000,
              direction: 'credit',
              kind: 'refund',
              categoryId: Value(food.id),
              originalTransactionId: Value(b1Exp.id),
              importBatchId: Value(b2),
              narration: const Value('EXT REFUND'),
              source: const Value('import'),
              createdAt: nowIso,
              updatedAt: nowIso,
            ),
          );
      await rejectsUnchanged(
        () => writer.deleteImportedByBatch(b1),
        isStateError,
      );
      await (db.delete(
        db.ledgerEntries,
      )..where((t) => t.id.equals('b2-refund'))).go();

      // Case 3: later batch import_rows.matched_entry_id pointing to b1Exp
      await db
          .into(db.importRows)
          .insert(
            ImportRowsCompanion.insert(
              id: 'later-match',
              batchId: b2,
              ordinal: 0,
              evidenceJson: '{}',
              matchedEntryId: Value(b1Exp.id),
            ),
          );
      await rejectsUnchanged(
        () => writer.deleteImportedByBatch(b1),
        isStateError,
      );
      await rejectsUnchanged(
        () => writer.deleteImportedByBatch('missing-batch'),
        isStateError,
      );
    });
  });

  group('atomicity and manual boundary', () {
    test(
      'linkPair rolls back movement_links, first update and audit on failure',
      () async {
        final b1 = await createBatch(accountId: bank.id);
        final b2 = await createBatch(accountId: card.id);
        final debit = await writer.insertImported(
          batchId: b1,
          accountId: bank.id,
          date: day,
          amount: const Money(40000),
          direction: EntryDirection.debit,
          narration: 'BILL',
        );
        final credit = await writer.insertImported(
          batchId: b2,
          accountId: card.id,
          date: day,
          amount: const Money(40000),
          direction: EntryDirection.credit,
          narration: 'PAY',
        );

        final before = await snapshot();
        await db.customStatement(
          'CREATE TRIGGER fail_second_leg BEFORE UPDATE ON ledger_entries '
          "WHEN NEW.id = '${credit.id}' "
          "BEGIN SELECT RAISE(ABORT, 'injected'); END",
        );
        await expectLater(
          () => writer.linkPair(
            debitEntryId: debit.id,
            creditEntryId: credit.id,
            kind: TransactionKind.cardPayment,
          ),
          throwsA(anything),
        );
        await db.customStatement('DROP TRIGGER fail_second_leg');
        expect(await snapshot(), before);
      },
    );

    test('deleteImportedByBatch rolls back external partner unlink on delete failure', () async {
      final b1 = await createBatch(accountId: bank.id);
      final b2 = await createBatch(accountId: card.id);
      final d = await writer.insertImported(
        batchId: b1,
        accountId: bank.id,
        date: day,
        amount: const Money(12000),
        direction: EntryDirection.debit,
        narration: 'CARD PAY',
      );
      final c = await writer.insertImported(
        batchId: b2,
        accountId: card.id,
        date: day,
        amount: const Money(12000),
        direction: EntryDirection.credit,
        narration: 'CARD REC',
      );
      await writer.linkPair(
        debitEntryId: d.id,
        creditEntryId: c.id,
        kind: TransactionKind.cardPayment,
      );

      final before = await snapshot();
      await db.customStatement(
        'CREATE TRIGGER fail_batch_delete BEFORE DELETE ON ledger_entries '
        "WHEN OLD.id = '${d.id}' "
        "BEGIN SELECT RAISE(ABORT, 'injected'); END",
      );
      await expectLater(
        () => writer.deleteImportedByBatch(b1),
        throwsA(anything),
      );
      await db.customStatement('DROP TRIGGER fail_batch_delete');
      expect(await snapshot(), before);
    });

    test('PersonalRepository.editManual and deleteManual refuse imported and derived entries', () async {
      final batchId = await createBatch();
      final imp = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(5000),
        direction: EntryDirection.debit,
        narration: 'ATM',
      );
      final legs = await writer.addDerivedCounterLeg(
        importedEntryId: imp.id,
        counterAccountId: manualCash.id,
        kind: TransactionKind.transfer,
      );
      final impUnlinked = await writer.insertImported(
        batchId: batchId,
        accountId: bank.id,
        date: day,
        amount: const Money(2500),
        direction: EntryDirection.debit,
        narration: 'SHOP',
        kind: TransactionKind.expense,
        categoryId: food.id,
      );

      for (final target in [impUnlinked.id, legs[0].id, legs[1].id]) {
        await rejectsUnchanged(() => repo.deleteManual(target), isStateError);
        await rejectsUnchanged(
          () => repo.editManual(
            id: target,
            accountId: bank.id,
            date: day,
            amount: const Money(2500),
            direction: EntryDirection.debit,
            kind: TransactionKind.expense,
            categoryId: food.id,
            merchant: null,
            note: '',
          ),
          isStateError,
        );
      }
    });
  });

  group('rule authority (TASK-047)', () {
    late RuleRepository rules;
    late Rule cafeRule;
    late Category travel;
    late IncomeSource job;
    late IncomeSource oldJob;

    setUp(() async {
      rules = RuleRepository(db, clock: clock, ids: ids);
      travel = await categories.createCategory(
        'Travel',
        type: CategoryType.expense,
      );
      final sources = IncomeSourceRepository(db, ids: ids);
      job = await sources.create(name: 'Job', type: IncomeSourceType.salary);
      oldJob = await sources.create(
        name: 'Old job',
        type: IncomeSourceType.salary,
      );
      await sources.setArchived(oldJob.id, true);
      cafeRule = await rules.create(
        name: 'Cafe',
        source: RuleSource.manual,
        conditions: [NarrationContains('cafe')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: food.id,
          merchant: 'Cafe',
        ),
      );
    });

    Future<void> commit(String batchId) =>
        (db.update(db.importBatches)..where((t) => t.id.equals(batchId))).write(
          ImportBatchesCompanion(
            status: const Value('committed'),
            reconcileStatus: const Value('reconciled'),
            committedAt: Value(clock.nowUtc().toIso8601String()),
          ),
        );

    /// Inserts committed imported entries, one per narration, on [accountId].
    Future<List<LedgerTransaction>> committedEntries(
      List<String> narrations, {
      String? accountId,
      EntryDirection direction = EntryDirection.debit,
      bool reviewed = false,
    }) async {
      final account = accountId ?? bank.id;
      final batchId = await createBatch(accountId: account);
      final entries = [
        for (final narration in narrations)
          await writer.insertImported(
            batchId: batchId,
            accountId: account,
            date: day,
            amount: const Money(12000),
            direction: direction,
            narration: narration,
            reviewed: reviewed,
          ),
      ];
      await commit(batchId);
      return entries;
    }

    Future<void> applyCafe(String id) => writer.applyRuleClassification(
      id,
      ruleId: cafeRule.id,
      kind: TransactionKind.expense,
      categoryId: food.id,
      merchant: 'Cafe',
    );

    group('classifyImported', () {
      test('changing the category clears rule_id', () async {
        final entry = (await committedEntries(['POS CAFE 1'])).single;
        await applyCafe(entry.id);
        expect((await rawEntry(entry.id)).ruleId, cafeRule.id);

        await writer.classifyImported(
          entry.id,
          kind: TransactionKind.expense,
          categoryId: travel.id,
          merchant: 'Cafe',
          note: '',
        );
        final row = await rawEntry(entry.id);
        expect(row.ruleId, isNull);
        expect(row.categoryId, travel.id);
        expect(row.reviewed, isTrue);
      });

      test('same result with only a note change keeps rule_id', () async {
        final entry = (await committedEntries(['POS CAFE 2'])).single;
        await applyCafe(entry.id);

        await writer.classifyImported(
          entry.id,
          kind: TransactionKind.expense,
          categoryId: food.id,
          merchant: '  Cafe ',
          note: 'with friends',
        );
        final row = await rawEntry(entry.id);
        expect(row.ruleId, cafeRule.id);
        expect(row.note, 'with friends');
        expect(row.reviewed, isTrue);
      });

      test('changing kind, merchant or source each clears rule_id', () async {
        final entries = await committedEntries(['CAFE A', 'CAFE B']);
        for (final e in entries) {
          await applyCafe(e.id);
        }
        await writer.classifyImported(
          entries[0].id,
          kind: TransactionKind.expense,
          categoryId: food.id,
          merchant: 'Other Cafe',
          note: '',
        );
        await writer.classifyImported(
          entries[1].id,
          kind: TransactionKind.unclassified,
          merchant: 'Cafe',
          note: '',
        );
        expect((await rawEntry(entries[0].id)).ruleId, isNull);
        expect((await rawEntry(entries[1].id)).ruleId, isNull);
      });

      // A credit entry cannot become an expense (the model requires a debit),
      // so the "reclassify away from income" case uses `unclassified`.
      test(
        'income with a source writes it; leaving income clears it',
        () async {
          final entry = (await committedEntries([
            'NEFT PAYROLL',
          ], direction: EntryDirection.credit)).single;

          await writer.classifyImported(
            entry.id,
            kind: TransactionKind.income,
            categoryId: salary.id,
            incomeSourceId: job.id,
            note: '',
          );
          var row = await rawEntry(entry.id);
          expect(row.kind, 'income');
          expect(row.incomeSourceId, job.id);

          await writer.classifyImported(
            entry.id,
            kind: TransactionKind.unclassified,
            note: '',
          );
          row = await rawEntry(entry.id);
          expect(row.kind, 'unclassified');
          expect(row.incomeSourceId, isNull);
        },
      );

      test('an archived source as a new assignment is refused', () async {
        final entry = (await committedEntries([
          'NEFT OLD PAYROLL',
        ], direction: EntryDirection.credit)).single;
        await rejectsUnchanged(
          () => writer.classifyImported(
            entry.id,
            kind: TransactionKind.income,
            categoryId: salary.id,
            incomeSourceId: oldJob.id,
            note: '',
          ),
          isStateError,
        );
      });
    });

    group('applyRuleClassification', () {
      test(
        'writes the result, keeps note and reviewed, audits as rule',
        () async {
          final entry = (await committedEntries(['POS CAFE 3'])).single;
          await writer.classifyImported(
            entry.id,
            kind: TransactionKind.unclassified,
            note: 'keep me',
            reviewed: false,
          );
          final before = await rawEntry(entry.id);

          clock.advance(const Duration(minutes: 3));
          await writer.applyRuleClassification(
            entry.id,
            ruleId: cafeRule.id,
            kind: TransactionKind.expense,
            categoryId: food.id,
            merchant: '  Cafe  ',
          );

          final row = await rawEntry(entry.id);
          expect(row.kind, 'expense');
          expect(row.categoryId, food.id);
          expect(row.merchant, 'Cafe');
          expect(row.ruleId, cafeRule.id);
          expect(row.incomeSourceId, isNull);
          expect(row.reviewed, isFalse);
          expect(row.note, 'keep me');
          expect(row.updatedAt, clock.nowUtc().toIso8601String());

          final logs = await auditsFor(entry.id);
          expect(logs.map((l) => l.action), ['classify', 'rule']);
          expect(jsonDecode(logs.last.previousJson), before.toJson());
        },
      );

      test('writes an income source on an income result', () async {
        final payroll = await rules.create(
          name: 'Payroll',
          source: RuleSource.manual,
          conditions: [NarrationContains('payroll')],
          actions: RuleActions(
            kind: TransactionKind.income,
            categoryId: salary.id,
            incomeSourceId: job.id,
          ),
        );
        final entry = (await committedEntries([
          'NEFT PAYROLL',
        ], direction: EntryDirection.credit)).single;
        await writer.applyRuleClassification(
          entry.id,
          ruleId: payroll.id,
          kind: TransactionKind.income,
          categoryId: salary.id,
          incomeSourceId: job.id,
        );
        final row = await rawEntry(entry.id);
        expect(row.incomeSourceId, job.id);
        expect(row.ruleId, payroll.id);
      });

      test('refuses entries that are not open to rules', () async {
        final reviewed = (await committedEntries([
          'CAFE REVIEWED',
        ], reviewed: true)).single;
        final userOwned = (await committedEntries(['CAFE MINE'])).single;
        await writer.classifyImported(
          userOwned.id,
          kind: TransactionKind.expense,
          categoryId: travel.id,
          note: '',
          reviewed: false,
        );
        final manual = await repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(5000),
          direction: EntryDirection.debit,
          kind: TransactionKind.unclassified,
        );
        final debit = (await committedEntries(['CAFE OUT'])).single;
        final credit = (await committedEntries(
          ['CAFE IN'],
          accountId: bank2.id,
          direction: EntryDirection.credit,
        )).single;
        await writer.linkPair(
          debitEntryId: debit.id,
          creditEntryId: credit.id,
          kind: TransactionKind.transfer,
        );
        final stagedBatch = await createBatch();
        final staged = await writer.insertImported(
          batchId: stagedBatch,
          accountId: bank.id,
          date: day,
          amount: const Money(100),
          direction: EntryDirection.debit,
          narration: 'CAFE STAGED',
        );
        final archived = (await committedEntries([
          'CAFE ARCHIVED',
        ], accountId: statementCash.id)).single;
        await repo.editAccount(
          id: statementCash.id,
          name: statementCash.name,
          openingDate: statementCash.openingDate,
          openingBalance: statementCash.openingBalance,
          archived: true,
        );

        for (final id in [
          reviewed.id,
          userOwned.id,
          manual.id,
          debit.id,
          staged.id,
          archived.id,
        ]) {
          await rejectsUnchanged(
            () => applyCafe(id),
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Entry is not open to rules.',
            ),
          );
        }
      });

      test(
        'refuses movement kinds and a non-expense on linked returns',
        () async {
          final entry = (await committedEntries(['CAFE RETURNED'])).single;
          await rejectsUnchanged(
            () => writer.applyRuleClassification(
              entry.id,
              ruleId: cafeRule.id,
              kind: TransactionKind.transfer,
            ),
            isArgumentError,
          );

          await applyCafe(entry.id);
          await repo.addManual(
            accountId: bank.id,
            date: day,
            amount: const Money(2000),
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            originalTransactionId: entry.id,
          );
          await rejectsUnchanged(
            () => writer.applyRuleClassification(
              entry.id,
              ruleId: cafeRule.id,
              kind: TransactionKind.unclassified,
            ),
            isStateError,
          );
        },
      );
    });

    group('an entry linked to an investment transaction (TASK-086)', () {
      final refusedLinked = isA<StateError>().having(
        (e) => e.message,
        'message',
        'This entry is linked to an investment transaction. Unlink it first.',
      );

      // Links one synthetic investment transaction to [entryId] directly; the
      // link rule itself is tested with InvestmentRepository.
      Future<void> linkInvestment(String entryId) async {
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
          "VALUES ('hold-x', 'ins-x', '', '2025-01-01')",
        );
        await db.customStatement(
          'INSERT INTO investment_txns (id, holding_id, date, type, '
          'amount_paise, source, ledger_entry_id, created_at, updated_at) '
          "VALUES ('itx-x', 'hold-x', '2025-02-10', 'buy', 12000, 'manual', "
          "'$entryId', '2025-02-15T00:00:00.000Z', '2025-02-15T00:00:00.000Z')",
        );
      }

      test('classifyImported to another kind is refused; the same kind with '
          'a new note is allowed', () async {
        final entry = (await committedEntries(['SIP DEBIT'])).single;
        await writer.classifyImported(
          entry.id,
          kind: TransactionKind.investment,
          note: '',
        );
        await linkInvestment(entry.id);

        await rejectsUnchanged(
          () => writer.classifyImported(
            entry.id,
            kind: TransactionKind.expense,
            categoryId: food.id,
            note: '',
          ),
          refusedLinked,
        );
        await rejectsUnchanged(
          () => writer.classifyImported(
            entry.id,
            kind: TransactionKind.unclassified,
            note: '',
          ),
          refusedLinked,
        );

        await writer.classifyImported(
          entry.id,
          kind: TransactionKind.investment,
          merchant: 'Synthetic AMC',
          note: 'monthly SIP',
        );
        final row = await rawEntry(entry.id);
        expect(row.kind, 'investment');
        expect(row.note, 'monthly SIP');
        expect(row.merchant, 'Synthetic AMC');
      });

      test('a rule never touches a linked unreviewed imported investment '
          'entry', () async {
        final entry = (await committedEntries(['SIP DEBIT'])).single;
        await writer.applyRuleClassification(
          entry.id,
          ruleId: cafeRule.id,
          kind: TransactionKind.investment,
        );
        expect((await rawEntry(entry.id)).reviewed, isFalse);
        await linkInvestment(entry.id);

        for (final kind in [
          TransactionKind.expense,
          TransactionKind.investment,
          TransactionKind.unclassified,
        ]) {
          await rejectsUnchanged(
            () => writer.applyRuleClassification(
              entry.id,
              ruleId: cafeRule.id,
              kind: kind,
              categoryId: kind == TransactionKind.expense ? food.id : null,
            ),
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Entry is not open to rules.',
            ),
          );
        }
      });

      test('linkPair refuses a linked investment entry', () async {
        final debit = (await committedEntries(['SIP DEBIT'])).single;
        await writer.classifyImported(
          debit.id,
          kind: TransactionKind.investment,
          note: '',
        );
        await linkInvestment(debit.id);
        final credit = (await committedEntries(
          ['TRANSFER IN'],
          accountId: bank2.id,
          direction: EntryDirection.credit,
        )).single;
        await rejectsUnchanged(
          () => writer.linkPair(
            debitEntryId: debit.id,
            creditEntryId: credit.id,
            kind: TransactionKind.transfer,
          ),
          isStateError,
        );
      });

      test('deleteImportedByBatch refuses a batch with a linked entry '
          '(LNK-2)', () async {
        final linked = (await committedEntries(['SIP DEBIT'])).single;
        await writer.classifyImported(
          linked.id,
          kind: TransactionKind.investment,
          note: '',
        );
        await linkInvestment(linked.id);

        await rejectsUnchanged(
          () => writer.deleteImportedByBatch(linked.importBatchId!),
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'An investment transaction is linked to an entry of this import. '
                'Unlink it first.',
          ),
        );
        expect(
          (await db.select(db.investmentTxns).get()).single.ledgerEntryId,
          linked.id,
        );
      });

      test('deleteImportedByBatch still deletes an unlinked batch (LNK-2 '
          'control)', () async {
        final linked = (await committedEntries(['SIP DEBIT'])).single;
        await writer.classifyImported(
          linked.id,
          kind: TransactionKind.investment,
          note: '',
        );
        await linkInvestment(linked.id);
        final linkedRow = await rawEntry(linked.id);
        final txnBefore = await db.select(db.investmentTxns).get();
        final second = await committedEntries(['CAFE 1', 'CAFE 2']);

        expect(
          await writer.deleteImportedByBatch(second.first.importBatchId!),
          2,
        );
        for (final entry in second) {
          expect(
            await (db.select(
              db.ledgerEntries,
            )..where((t) => t.id.equals(entry.id))).getSingleOrNull(),
            isNull,
          );
        }
        expect(await rawEntry(linked.id), linkedRow);
        expect(await db.select(db.investmentTxns).get(), txnBefore);
      });
    });
  });
}
