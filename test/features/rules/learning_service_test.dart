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
import 'package:expense_manager/features/rules/services/learning_service.dart';
import 'package:expense_manager/features/rules/services/rule_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late PersonalRepository repo;
  late ImportedLedgerWriter writer;
  late RuleRepository rules;
  late LearningService learning;

  late Account bank;
  late Account manualCash;
  late Category food;
  late Category travel;
  late Category salary;
  late IncomeSource job;

  final opening = LocalDate(2025, 1, 1);
  final swiggyDebit = [
    PayeeEquals('swiggy'),
    DirectionIs(EntryDirection.debit),
  ];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2025, 3, 1, 9));
    ids = SequentialIdGenerator();
    repo = PersonalRepository(database: db, clock: clock, ids: ids);
    writer = ImportedLedgerWriter(db, clock: clock, ids: ids);
    rules = RuleRepository(db, clock: clock, ids: ids);
    learning = LearningService(db, clock: clock, ids: ids);
    final categories = CategoryRepository(database: db, clock: clock, ids: ids);

    bank = await repo.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    await (db.update(db.accounts)..where((t) => t.id.equals(bank.id))).write(
      const AccountsCompanion(tracking: Value('statement')),
    );
    manualCash = await repo.createAccount(
      name: 'Wallet Cash',
      type: AccountType.cash,
      openingDate: opening,
    );
    food = await categories.createCategory('Food', type: CategoryType.expense);
    travel = await categories.createCategory(
      'Travel',
      type: CategoryType.expense,
    );
    salary = await categories.createCategory(
      'Salary',
      type: CategoryType.income,
    );
    job = await IncomeSourceRepository(
      db,
      ids: ids,
    ).create(name: 'Job', type: IncomeSourceType.salary);
  });

  Future<String> stagedBatch() async {
    final id = ids.newId();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: id,
            accountId: bank.id,
            fileHash: 'hash-$id',
            createdAt: clock.nowUtc().toIso8601String(),
          ),
        );
    return id;
  }

  Future<void> commit(String batchId) =>
      (db.update(db.importBatches)..where((t) => t.id.equals(batchId))).write(
        ImportBatchesCompanion(
          status: const Value('committed'),
          reconcileStatus: const Value('reconciled'),
          committedAt: Value(clock.nowUtc().toIso8601String()),
        ),
      );

  Future<LedgerTransaction> imp(
    String batchId,
    String narration, {
    int day = 10,
    int paise = 15000,
    EntryDirection direction = EntryDirection.debit,
    bool reviewed = false,
    TransactionKind kind = TransactionKind.unclassified,
    String? categoryId,
    String note = '',
  }) => writer.insertImported(
    batchId: batchId,
    accountId: bank.id,
    date: LocalDate(2025, 2, day),
    amount: Money(paise),
    direction: direction,
    narration: narration,
    reviewed: reviewed,
    kind: kind,
    categoryId: categoryId,
    note: note,
  );

  Future<LedgerRow> row(String id) =>
      (db.select(db.ledgerEntries)..where((t) => t.id.equals(id))).getSingle();

  Future<Map<String, Map<String, Object?>>> ledger() async {
    final rows = await db
        .customSelect('SELECT * FROM ledger_entries ORDER BY id')
        .get();
    return {for (final r in rows) r.data['id'] as String: r.data};
  }

  /// Four Swiggy debits: [0] the one the user classifies, [1] and [2] open,
  /// [3] already reviewed.
  Future<List<LedgerTransaction>> swiggyEntries() async {
    final batch = await stagedBatch();
    final entries = [
      await imp(batch, 'UPI/DR/111111/SWIGGY', day: 1),
      await imp(batch, 'UPI/DR/222222/SWIGGY', day: 2),
      await imp(batch, 'UPI/DR/333333/Swiggy', day: 3),
      await imp(batch, 'UPI/DR/444444/SWIGGY', day: 4, reviewed: true),
    ];
    await commit(batch);
    return entries;
  }

  Future<LearningQuestion?> classifySwiggy(
    String id, {
    String? categoryId,
    String? merchant = 'Swiggy',
  }) => learning.classifyEntry(
    id,
    kind: TransactionKind.expense,
    categoryId: categoryId ?? food.id,
    merchant: merchant,
  );

  group('classifyEntry and accept', () {
    test('asks with the number of other open entries, then learns', () async {
      final entries = await swiggyEntries();
      final reviewedBefore = await row(entries[3].id);

      final question = await classifySwiggy(entries[0].id);

      final target = await row(entries[0].id);
      expect(target.kind, TransactionKind.expense.name);
      expect(target.categoryId, food.id);
      expect(target.reviewed, isTrue);
      expect(question, isNotNull);
      expect(question!.wouldChange, 2);
      expect(question.existingRuleId, isNull);
      expect(question.direction, EntryDirection.debit);
      expect(question.proposal.payeeKey, 'swiggy');
      expect(await rules.all(), isEmpty, reason: 'nothing saved before yes');

      expect(await learning.accept(question), 2);

      final saved = await rules.all();
      expect(saved, hasLength(1));
      expect(saved.single.source, RuleSource.learned);
      expect(saved.single.name, 'Swiggy');
      expect(
        saved.single.conditionKey,
        Rule(
          id: 'x',
          name: 'x',
          source: RuleSource.learned,
          conditions: swiggyDebit,
          actions: RuleActions(merchant: 'x'),
        ).conditionKey,
      );
      for (final entry in entries.sublist(1, 3)) {
        final r = await row(entry.id);
        expect(r.ruleId, saved.single.id);
        expect(r.reviewed, isFalse);
        expect(r.kind, TransactionKind.expense.name);
        expect(r.categoryId, food.id);
        expect(r.merchant, 'Swiggy');
      }
      expect(await row(entries[3].id), reviewedBefore);
      expect((await row(entries[0].id)).ruleId, isNull);
    });

    test('errors from classifyImported pass through', () async {
      final manual = await repo.addManual(
        accountId: bank.id,
        date: LocalDate(2025, 2, 5),
        amount: const Money(900),
        direction: EntryDirection.debit,
        kind: TransactionKind.unclassified,
        narration: 'SWIGGY CASH',
      );
      await expectLater(classifySwiggy(manual.id), throwsStateError);
      expect(await rules.all(), isEmpty);
    });

    test('a bare UPI reference gives no question', () async {
      final batch = await stagedBatch();
      final entry = await imp(batch, 'UPI/DR/123456789012');
      await imp(batch, 'UPI/DR/123456789012', day: 11);
      await commit(batch);

      expect(await classifySwiggy(entry.id), isNull);
      expect((await row(entry.id)).reviewed, isTrue);
    });

    test('a manual rule with the same conditions wins: no question', () async {
      final entries = await swiggyEntries();
      await rules.create(
        name: 'Mine',
        source: RuleSource.manual,
        conditions: swiggyDebit,
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );
      expect(await classifySwiggy(entries[0].id), isNull);
    });

    test('the same learned rule with equal actions: no question', () async {
      final entries = await swiggyEntries();
      await rules.create(
        name: 'Swiggy',
        source: RuleSource.learned,
        conditions: swiggyDebit,
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: food.id,
          merchant: 'Swiggy',
        ),
      );
      expect(await classifySwiggy(entries[0].id), isNull);
    });

    test(
      'a disabled learned rule with equal actions asks and is re-enabled',
      () async {
        final entries = await swiggyEntries();
        final old = await rules.create(
          name: 'Swiggy',
          source: RuleSource.learned,
          conditions: swiggyDebit,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: food.id,
            merchant: 'Swiggy',
          ),
        );
        await rules.setEnabled(old.id, false);

        final question = await classifySwiggy(entries[0].id);
        expect(question, isNotNull);
        expect(question!.existingRuleId, old.id);
        expect(question.wouldChange, 2);

        expect(await learning.accept(question), 2);
        final all = await rules.all();
        expect(all, hasLength(1));
        expect(all.single.enabled, isTrue);
        expect((await row(entries[1].id)).ruleId, old.id);
        expect((await row(entries[2].id)).ruleId, old.id);
      },
    );

    test('an existing learned rule with other actions is updated', () async {
      final entries = await swiggyEntries();
      final old = await rules.create(
        name: 'Old swiggy',
        source: RuleSource.learned,
        priority: 5,
        conditions: swiggyDebit,
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );
      final ruleService = RuleService(db, clock: clock, ids: ids);
      expect(
        await ruleService.applyToUnreviewed(
          await ruleService.previewApplyToUnreviewed(onlyRuleId: old.id),
        ),
        3,
      );

      final question = await classifySwiggy(entries[0].id);

      expect(question, isNotNull);
      expect(question!.existingRuleId, old.id);
      expect(question.wouldChange, 2);
      expect(await learning.accept(question), 2);

      final saved = await rules.all();
      expect(saved, hasLength(1));
      expect(saved.single.id, old.id);
      expect(saved.single.name, 'Old swiggy');
      expect(saved.single.priority, 5);
      expect(
        saved.single.actions,
        RuleActions(
          kind: TransactionKind.expense,
          categoryId: food.id,
          merchant: 'Swiggy',
        ),
      );
      for (final entry in entries.sublist(1, 3)) {
        final r = await row(entry.id);
        expect(r.ruleId, old.id);
        expect(r.categoryId, food.id);
        expect(r.reviewed, isFalse);
      }
    });

    test('decline silences the payee and direction only', () async {
      final entries = await swiggyEntries();
      final batch = await stagedBatch();
      final credit = await imp(
        batch,
        'UPI/CR/555555/SWIGGY',
        day: 5,
        direction: EntryDirection.credit,
      );
      await commit(batch);

      final first = await classifySwiggy(entries[0].id);
      expect(first, isNotNull);
      learning.decline(first!);
      final logsBefore = await db.select(db.changeLogs).get();
      expect(await rules.all(), isEmpty);

      expect(await classifySwiggy(entries[1].id), isNull);
      expect(
        (await db.select(db.changeLogs).get()).length,
        logsBefore.length + 1,
        reason: 'only the classification itself is written',
      );

      final other = await learning.classifyEntry(
        credit.id,
        kind: TransactionKind.income,
        categoryId: salary.id,
        incomeSourceId: job.id,
      );
      expect(other, isNotNull);
      expect(other!.direction, EntryDirection.credit);
      expect(other.proposal.payeeKey, 'swiggy');
    });

    test('a blank categoryId is treated as null', () async {
      final entries = await swiggyEntries();

      final question = await classifySwiggy(entries[0].id, categoryId: '');

      expect((await row(entries[0].id)).categoryId, isNull);
      expect(question, isNotNull);
      expect(question!.proposal.actions.categoryId, isNull);
      expect(question.proposal.actions.merchant, 'Swiggy');
      expect(question.wouldChange, 2);
    });
  });

  group('classifyGroup', () {
    test(
      'classifies only the open unclassified entries of the group',
      () async {
        final batch = await stagedBatch();
        final a = await imp(
          batch,
          'UPI/DR/111111/SWIGGY',
          day: 2,
          note: 'keep',
        );
        final b = await imp(batch, 'Swiggy', day: 1);
        final reviewed = await imp(batch, 'SWIGGY', day: 3, reviewed: true);
        final classified = await imp(
          batch,
          'SWIGGY',
          day: 4,
          kind: TransactionKind.expense,
          categoryId: travel.id,
        );
        final credit = await imp(
          batch,
          'SWIGGY',
          day: 5,
          direction: EntryDirection.credit,
        );
        final other = await imp(batch, 'ZOMATO', day: 6);
        await commit(batch);
        final staged = await stagedBatch();
        final notCommitted = await imp(staged, 'SWIGGY', day: 7);
        final before = await ledger();

        final result = await learning.classifyGroup(
          'swiggy',
          EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: food.id,
          merchant: 'Swiggy',
        );

        expect(result.classified, 2);
        for (final entry in [a, b]) {
          final r = await row(entry.id);
          expect(r.kind, TransactionKind.expense.name);
          expect(r.categoryId, food.id);
          expect(r.merchant, 'Swiggy');
          expect(r.reviewed, isTrue);
        }
        expect((await row(a.id)).note, 'keep');
        final after = await ledger();
        for (final untouched in [reviewed, classified, credit, other]) {
          expect(after[untouched.id], before[untouched.id]);
        }
        expect(after[notCommitted.id], before[notCommitted.id]);

        final question = result.question;
        expect(question, isNotNull);
        expect(question!.proposal.payeeKey, 'swiggy');
        expect(question.direction, EntryDirection.debit);
        expect(question.wouldChange, 0);
      },
    );

    test('a fault on the second entry classifies none', () async {
      final batch = await stagedBatch();
      final first = await imp(batch, 'SWIGGY', day: 1);
      final second = await imp(batch, 'SWIGGY', day: 2);
      await commit(batch);
      final before = await ledger();
      final logsBefore = await db.select(db.changeLogs).get();
      await db.customStatement(
        'CREATE TRIGGER fail_second BEFORE UPDATE ON ledger_entries '
        "WHEN NEW.id = '${second.id}' "
        "BEGIN SELECT RAISE(ABORT, 'injected'); END",
      );

      await expectLater(
        learning.classifyGroup(
          'swiggy',
          EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: food.id,
        ),
        throwsA(anything),
      );
      await db.customStatement('DROP TRIGGER fail_second');

      expect(await ledger(), before);
      expect((await row(first.id)).kind, TransactionKind.unclassified.name);
      expect(await db.select(db.changeLogs).get(), logsBefore);
      expect(await rules.all(), isEmpty);
    });

    test('a blank payee key is refused and nothing is classified', () async {
      final batch = await stagedBatch();
      await imp(batch, '123456', day: 1);
      await commit(batch);
      final before = await ledger();

      await expectLater(
        learning.classifyGroup(
          ' ',
          EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: food.id,
        ),
        throwsArgumentError,
      );
      expect(await ledger(), before);
    });

    test('a group that emptied meanwhile classifies nothing', () async {
      final batch = await stagedBatch();
      final only = await imp(batch, 'SWIGGY', day: 1);
      await commit(batch);
      await classifySwiggy(only.id);
      final before = await ledger();

      final result = await learning.classifyGroup(
        'swiggy',
        EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: food.id,
      );

      expect(result.classified, 0);
      expect(result.question, isNull);
      expect(await ledger(), before);
    });

    test('a blank categoryId is treated as null', () async {
      final batch = await stagedBatch();
      final entry = await imp(batch, 'SWIGGY', day: 1);
      await commit(batch);

      final result = await learning.classifyGroup(
        'swiggy',
        EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: '  ',
        merchant: 'Swiggy',
      );

      expect(result.classified, 1);
      expect((await row(entry.id)).categoryId, isNull);
      expect(result.question, isNotNull);
      expect(result.question!.proposal.actions.categoryId, isNull);
    });
  });

  group('unknownPayees', () {
    test('orders by total, count, key, then debit before credit', () async {
      final batch = await stagedBatch();
      await imp(batch, 'ALPHA SHOP', day: 1, paise: 500);
      await imp(batch, 'Alpha  Shop', day: 5, paise: 500);
      await imp(batch, 'BETA SHOP', day: 2, paise: 1000);
      await imp(
        batch,
        'GAMMA SHOP',
        day: 3,
        paise: 1000,
        direction: EntryDirection.credit,
      );
      await imp(batch, 'GAMMA SHOP', day: 3, paise: 1000);
      await imp(batch, 'DELTA SHOP', day: 4, paise: 5000);
      await imp(batch, 'UPI/DR/', day: 6);
      await imp(batch, 'UPI/CR/', day: 7, direction: EntryDirection.credit);
      await commit(batch);

      final result = await learning.unknownPayees();

      expect(
        [for (final g in result.groups) (g.payeeKey, g.direction, g.count)],
        [
          ('delta shop', EntryDirection.debit, 1),
          ('alpha shop', EntryDirection.debit, 2),
          ('beta shop', EntryDirection.debit, 1),
          ('gamma shop', EntryDirection.debit, 1),
          ('gamma shop', EntryDirection.credit, 1),
        ],
      );
      expect(
        [for (final g in result.groups) g.total.paise],
        [5000, 1000, 1000, 1000, 1000],
      );
      expect(result.groups[1].sampleNarration, 'Alpha  Shop');
      expect(result.withoutPayee, 2);
    });

    test(
      'manual, derived, reviewed and classified entries are not listed',
      () async {
        final batch = await stagedBatch();
        await imp(batch, 'OPEN SHOP', day: 1);
        await imp(batch, 'REVIEWED SHOP', day: 2, reviewed: true);
        await imp(
          batch,
          'CLASSIFIED SHOP',
          day: 3,
          kind: TransactionKind.expense,
          categoryId: food.id,
        );
        final atm = await imp(batch, 'ATM CASH SHOP', day: 4);
        await writer.addDerivedCounterLeg(
          importedEntryId: atm.id,
          counterAccountId: manualCash.id,
          kind: TransactionKind.transfer,
        );
        await commit(batch);
        await repo.addManual(
          accountId: bank.id,
          date: LocalDate(2025, 2, 5),
          amount: const Money(900),
          direction: EntryDirection.debit,
          kind: TransactionKind.unclassified,
          narration: 'MANUAL SHOP',
        );

        final result = await learning.unknownPayees();

        expect([for (final g in result.groups) g.payeeKey], ['open shop']);
        expect(result.withoutPayee, 0);
      },
    );
  });
}
