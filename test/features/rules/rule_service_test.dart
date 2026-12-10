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
import 'package:expense_manager/features/rules/services/rule_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late PersonalRepository repo;
  late ImportedLedgerWriter writer;
  late RuleRepository rules;
  late RuleService service;

  late Account bank;
  late Account bank2;
  late Account manualCash;
  late Category food;
  late Category travel;
  late Category salary;
  late IncomeSource job;
  late Rule foodRule;
  late Rule payrollRule;

  final opening = LocalDate(2025, 1, 1);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2025, 3, 1, 9));
    ids = SequentialIdGenerator();
    repo = PersonalRepository(database: db, clock: clock, ids: ids);
    writer = ImportedLedgerWriter(db, clock: clock, ids: ids);
    rules = RuleRepository(db, clock: clock, ids: ids);
    service = RuleService(db, clock: clock, ids: ids);
    final categories = CategoryRepository(database: db, clock: clock, ids: ids);

    Future<Account> statementAccount(String name, AccountType type) async {
      final account = await repo.createAccount(
        name: name,
        type: type,
        openingDate: opening,
      );
      await (db.update(db.accounts)..where((t) => t.id.equals(account.id)))
          .write(const AccountsCompanion(tracking: Value('statement')));
      return account;
    }

    bank = await statementAccount('Primary Bank', AccountType.bank);
    bank2 = await statementAccount('Savings Bank', AccountType.bank);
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

    foodRule = await rules.create(
      name: 'Swiggy',
      source: RuleSource.manual,
      conditions: [NarrationContains('swiggy')],
      actions: RuleActions(
        kind: TransactionKind.expense,
        categoryId: food.id,
        merchant: 'Swiggy',
      ),
    );
    payrollRule = await rules.create(
      name: 'Payroll',
      source: RuleSource.manual,
      conditions: [NarrationContains('payroll')],
      actions: RuleActions(
        kind: TransactionKind.income,
        categoryId: salary.id,
        incomeSourceId: job.id,
      ),
    );
  });

  Future<String> stagedBatch(String accountId) async {
    final id = ids.newId();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: id,
            accountId: accountId,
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
    String? accountId,
    int day = 10,
    EntryDirection direction = EntryDirection.debit,
    bool reviewed = false,
  }) => writer.insertImported(
    batchId: batchId,
    accountId: accountId ?? bank.id,
    date: LocalDate(2025, 2, day),
    amount: const Money(15000),
    direction: direction,
    narration: narration,
    reviewed: reviewed,
  );

  /// Committed unreviewed debit entries on [bank], one per narration.
  Future<List<LedgerTransaction>> committed(List<String> narrations) async {
    final batchId = await stagedBatch(bank.id);
    final entries = [
      for (final (i, n) in narrations.indexed)
        await imp(batchId, n, day: 1 + i),
    ];
    await commit(batchId);
    return entries;
  }

  Future<Map<String, Map<String, Object?>>> ledger() async {
    final rows = await db
        .customSelect('SELECT * FROM ledger_entries ORDER BY id')
        .get();
    return {for (final r in rows) r.data['id'] as String: r.data};
  }

  Future<int> changedRows(Map<String, Map<String, Object?>> before) async {
    final after = await ledger();
    expect(after.keys, before.keys);
    return after.entries
        .where((e) => !_mapEquals(e.value, before[e.key]!))
        .length;
  }

  Future<LedgerRow> row(String id) =>
      (db.select(db.ledgerEntries)..where((t) => t.id.equals(id))).getSingle();

  Future<void> applyFood(String id) => writer.applyRuleClassification(
    id,
    ruleId: foodRule.id,
    kind: TransactionKind.expense,
    categoryId: food.id,
    merchant: 'Swiggy',
  );

  test('preview and apply cover every kind of entry', () async {
    await rules.create(
      name: 'Returned',
      source: RuleSource.manual,
      priority: 20,
      conditions: [NarrationContains('returned')],
      actions: RuleActions(kind: TransactionKind.investment),
    );
    final merchantRule = await rules.create(
      name: 'Amazon',
      source: RuleSource.manual,
      conditions: [NarrationContains('amazon')],
      actions: RuleActions(merchant: 'Amazon'),
    );
    await rules.create(
      name: 'Sweep',
      source: RuleSource.manual,
      conditions: [NarrationContains('sweep')],
      actions: RuleActions(
        movementHint: MovementHint(kind: TransactionKind.transfer),
      ),
    );
    final gymRule = await rules.create(
      name: 'Gym',
      source: RuleSource.manual,
      conditions: [NarrationContains('gym')],
      actions: RuleActions(kind: TransactionKind.expense, categoryId: food.id),
    );

    final b1 = await stagedBatch(bank.id);
    final unclassified = await imp(b1, 'UPI SWIGGY 1', day: 1);
    final payroll = await imp(
      b1,
      'NEFT PAYROLL',
      day: 2,
      direction: EntryDirection.credit,
    );
    final amazon = await imp(b1, 'AMAZON ORDER', day: 3);
    final sweep = await imp(b1, 'AUTO SWEEP', day: 4);
    final returned = await imp(b1, 'SWIGGY RETURNED', day: 5);
    final reviewed = await imp(b1, 'SWIGGY REVIEWED', day: 6, reviewed: true);
    final mine = await imp(b1, 'SWIGGY MINE', day: 7);
    final atm = await imp(b1, 'ATM SWIGGY', day: 8);
    final derived = await writer.addDerivedCounterLeg(
      importedEntryId: atm.id,
      counterAccountId: manualCash.id,
      kind: TransactionKind.transfer,
    );
    await commit(b1);
    final b2 = await stagedBatch(bank2.id);
    final gym = await imp(b2, 'GYM FEES', accountId: bank2.id, day: 9);
    final instamart = await imp(
      b2,
      'SWIGGY INSTAMART',
      accountId: bank2.id,
      day: 11,
    );
    await commit(b2);
    final manual = await repo.addManual(
      accountId: bank.id,
      date: LocalDate(2025, 2, 12),
      amount: const Money(900),
      direction: EntryDirection.debit,
      kind: TransactionKind.unclassified,
      narration: 'SWIGGY CASH',
    );

    // Rule-classified entries, then the rules change underneath them.
    await applyFood(returned.id);
    await repo.addManual(
      accountId: bank.id,
      date: LocalDate(2025, 2, 13),
      amount: const Money(1000),
      direction: EntryDirection.credit,
      kind: TransactionKind.refund,
      originalTransactionId: returned.id,
    );
    await writer.applyRuleClassification(
      gym.id,
      ruleId: gymRule.id,
      kind: TransactionKind.expense,
      categoryId: food.id,
    );
    await rules.update(
      gymRule.id,
      name: 'Gym',
      priority: 0,
      conditions: [NarrationContains('yoga')],
      actions: RuleActions(kind: TransactionKind.expense, categoryId: food.id),
    );
    await applyFood(instamart.id);
    final instamartRule = await rules.create(
      name: 'Instamart',
      source: RuleSource.manual,
      priority: 5,
      conditions: [
        NarrationHasWords(['swiggy', 'instamart']),
      ],
      actions: RuleActions(
        kind: TransactionKind.expense,
        categoryId: travel.id,
      ),
    );
    await writer.classifyImported(
      mine.id,
      kind: TransactionKind.expense,
      categoryId: travel.id,
      note: '',
      reviewed: false,
    );

    final preview = await service.previewApplyToUnreviewed();
    expect(preview.onlyRuleId, isNull);
    expect(preview.usedUnsavedRule, isFalse);
    expect(preview.movementHints, 1);
    expect(preview.blocked, 1);
    expect(preview.changes, [
      RuleChange(
        entryId: unclassified.id,
        ruleId: foodRule.id,
        fromKind: TransactionKind.unclassified,
        toKind: TransactionKind.expense,
        toCategoryId: food.id,
        toMerchant: 'Swiggy',
      ),
      RuleChange(
        entryId: payroll.id,
        ruleId: payrollRule.id,
        fromKind: TransactionKind.unclassified,
        toKind: TransactionKind.income,
        toCategoryId: salary.id,
        toIncomeSourceId: job.id,
      ),
      RuleChange(
        entryId: amazon.id,
        ruleId: merchantRule.id,
        fromKind: TransactionKind.unclassified,
        toKind: TransactionKind.unclassified,
        toMerchant: 'Amazon',
      ),
      RuleChange(
        entryId: instamart.id,
        ruleId: instamartRule.id,
        fromKind: TransactionKind.expense,
        toKind: TransactionKind.expense,
        fromCategoryId: food.id,
        toCategoryId: travel.id,
        fromMerchant: 'Swiggy',
        toMerchant: 'Swiggy',
      ),
    ]);

    final before = await ledger();
    final written = await service.applyToUnreviewed(preview);
    expect(written, preview.changes.length);
    expect(await changedRows(before), written);

    final unclassifiedRow = await row(unclassified.id);
    expect(unclassifiedRow.kind, 'expense');
    expect(unclassifiedRow.categoryId, food.id);
    expect(unclassifiedRow.ruleId, foodRule.id);
    expect(unclassifiedRow.reviewed, isFalse);
    final payrollRow = await row(payroll.id);
    expect(payrollRow.kind, 'income');
    expect(payrollRow.incomeSourceId, job.id);
    final amazonRow = await row(amazon.id);
    expect(amazonRow.kind, 'unclassified');
    expect(amazonRow.merchant, 'Amazon');
    expect(amazonRow.ruleId, merchantRule.id);
    final instamartRow = await row(instamart.id);
    expect(instamartRow.ruleId, instamartRule.id);
    expect(instamartRow.categoryId, travel.id);

    // Only the four previewed rows changed (checked above), so these were
    // left alone: no longer matching, blocked, hint, user-owned, manual,
    // derived and reviewed entries.
    final untouched = [
      gym.id,
      returned.id,
      sweep.id,
      mine.id,
      manual.id,
      reviewed.id,
      derived[0].id,
      derived[1].id,
    ];
    final after = await ledger();
    for (final id in untouched) {
      expect(_mapEquals(after[id]!, before[id]!), isTrue, reason: id);
    }
    expect((await row(gym.id)).ruleId, gymRule.id);
    expect((await row(returned.id)).kind, 'expense');
    expect((await row(sweep.id)).ruleId, isNull);

    final again = await service.previewApplyToUnreviewed();
    expect(again.changes, isEmpty);
  });

  test('changes are ordered by date, then id', () async {
    final batchId = await stagedBatch(bank.id);
    final last = await imp(batchId, 'SWIGGY LATE', day: 20);
    final a = await imp(batchId, 'SWIGGY A', day: 5);
    final b = await imp(batchId, 'SWIGGY B', day: 5);
    final early = await imp(batchId, 'SWIGGY EARLY', day: 1);
    await commit(batchId);

    final sameDay = [a.id, b.id]..sort();
    final preview = await service.previewApplyToUnreviewed();
    expect(preview.changes.map((c) => c.entryId), [
      early.id,
      ...sameDay,
      last.id,
    ]);
  });

  group('stale check', () {
    test('a hand reclassification after the preview refuses apply', () async {
      final entries = await committed(['SWIGGY 1', 'SWIGGY 2', 'SWIGGY 3']);
      final preview = await service.previewApplyToUnreviewed();
      expect(preview.changes, hasLength(3));

      await writer.classifyImported(
        entries[1].id,
        kind: TransactionKind.expense,
        categoryId: travel.id,
        note: '',
      );
      final before = await ledger();
      await expectLater(
        () => service.applyToUnreviewed(preview),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Entries changed since the preview; preview again.',
          ),
        ),
      );
      expect(await changedRows(before), 0);
    });

    test('a new rule after the preview refuses apply', () async {
      await committed(['SWIGGY 1', 'SWIGGY 2']);
      final preview = await service.previewApplyToUnreviewed();
      await rules.create(
        name: 'Travel',
        source: RuleSource.manual,
        priority: 9,
        conditions: [NarrationStartsWith('swiggy')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );
      final before = await ledger();
      await expectLater(
        () => service.applyToUnreviewed(preview),
        throwsStateError,
      );
      expect(await changedRows(before), 0);
    });
  });

  test('a failure on the third entry writes nothing', () async {
    final entries = await committed(['SWIGGY 1', 'SWIGGY 2', 'SWIGGY 3']);
    final preview = await service.previewApplyToUnreviewed();
    expect(preview.changes, hasLength(3));

    final before = await ledger();
    final logsBefore = await db.select(db.changeLogs).get();
    await db.customStatement(
      'CREATE TRIGGER fail_third BEFORE UPDATE ON ledger_entries '
      "WHEN NEW.id = '${entries[2].id}' "
      "BEGIN SELECT RAISE(ABORT, 'injected'); END",
    );
    await expectLater(
      () => service.applyToUnreviewed(preview),
      throwsA(anything),
    );
    await db.customStatement('DROP TRIGGER fail_third');
    expect(await changedRows(before), 0);
    expect(await db.select(db.changeLogs).get(), logsBefore);
  });

  group('withRule and onlyRuleId', () {
    test('an unsaved rule shows as the target and cannot be applied', () async {
      final entry = (await committed(['SWIGGY 1'])).single;
      final unsaved = Rule(
        id: 'unsaved',
        name: 'Travel',
        source: RuleSource.learned,
        priority: 0,
        conditions: [
          NarrationContains('swiggy'),
          DirectionIs(EntryDirection.debit),
        ],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );
      final before = await ledger();

      final withManual = await service.previewApplyToUnreviewed(
        withRule: unsaved,
      );
      // The stored manual rule still outranks a learned one.
      expect(withManual.changes.single.ruleId, foodRule.id);

      final higher = Rule(
        id: 'unsaved',
        name: 'Travel',
        source: RuleSource.manual,
        priority: 50,
        conditions: [NarrationContains('swiggy')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );
      final preview = await service.previewApplyToUnreviewed(withRule: higher);
      expect(preview.usedUnsavedRule, isTrue);
      expect(preview.changes.single.entryId, entry.id);
      expect(preview.changes.single.ruleId, 'unsaved');
      expect(preview.changes.single.toCategoryId, travel.id);
      expect(() => service.applyToUnreviewed(preview), throwsArgumentError);
      expect(await changedRows(before), 0);
    });

    test('withRule replaces a stored rule with the same id', () async {
      await committed(['SWIGGY 1']);
      final replaced = Rule(
        id: foodRule.id,
        name: 'Swiggy',
        source: RuleSource.manual,
        conditions: [NarrationContains('zomato')],
        actions: RuleActions(kind: TransactionKind.expense),
      );
      final preview = await service.previewApplyToUnreviewed(
        withRule: replaced,
      );
      expect(preview.changes, isEmpty);
    });

    test('onlyRuleId keeps, counts and applies only that rule', () async {
      final sweepRule = await rules.create(
        name: 'Sweep',
        source: RuleSource.manual,
        conditions: [NarrationContains('sweep')],
        actions: RuleActions(
          movementHint: MovementHint(kind: TransactionKind.transfer),
        ),
      );
      final entries = await committed(['SWIGGY 1', 'AUTO SWEEP']);
      final payrollBatch = await stagedBatch(bank.id);
      final credits = [
        for (final day in [15, 20])
          await imp(
            payrollBatch,
            'NEFT PAYROLL $day',
            day: day,
            direction: EntryDirection.credit,
          ),
      ];
      await commit(payrollBatch);

      final preview = await service.previewApplyToUnreviewed(
        onlyRuleId: payrollRule.id,
      );
      expect(preview.onlyRuleId, payrollRule.id);
      expect(preview.movementHints, 0);
      expect(preview.changes.map((c) => c.entryId), [
        credits[0].id,
        credits[1].id,
      ]);
      final onlySweep = await service.previewApplyToUnreviewed(
        onlyRuleId: sweepRule.id,
      );
      expect(onlySweep.changes, isEmpty);
      expect(onlySweep.movementHints, 1);

      // A change outside the filter does not make the preview stale.
      await writer.classifyImported(
        entries[0].id,
        kind: TransactionKind.expense,
        categoryId: travel.id,
        note: '',
      );
      final before = await ledger();
      expect(await service.applyToUnreviewed(preview), 2);
      expect(await changedRows(before), 2);
      expect((await row(credits[0].id)).ruleId, payrollRule.id);
      expect((await row(credits[1].id)).incomeSourceId, job.id);
      expect((await row(entries[0].id)).ruleId, isNull);
      expect((await row(entries[1].id)).ruleId, isNull);
    });
  });

  group('investment-linked entries (LNK-1)', () {
    late Rule sipRule;
    late LedgerTransaction sip;
    late LedgerTransaction swiggy;

    setUp(() async {
      sipRule = await rules.create(
        name: 'SIP',
        source: RuleSource.manual,
        conditions: [NarrationContains('sip')],
        actions: RuleActions(
          kind: TransactionKind.investment,
          merchant: 'Synthetic AMC',
        ),
      );
      final entries = await committed(['SIP DEBIT', 'SWIGGY 1']);
      sip = entries[0];
      swiggy = entries[1];
      await writer.applyRuleClassification(
        sip.id,
        ruleId: sipRule.id,
        kind: TransactionKind.investment,
      );
      // Links one synthetic investment transaction to the SIP entry directly;
      // the link rule itself is tested with InvestmentRepository.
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
        "VALUES ('itx-x', 'hold-x', '2025-02-01', 'buy', 15000, 'manual', "
        "'${sip.id}', '2025-02-15T00:00:00.000Z', "
        "'2025-02-15T00:00:00.000Z')",
      );
    });

    test('the preview skips the linked entry', () async {
      final preview = await service.previewApplyToUnreviewed();
      expect(preview.changes, hasLength(1));
      expect(preview.changes.single.entryId, swiggy.id);
      expect(preview.changes.single.ruleId, foodRule.id);
      expect(preview.changes.map((c) => c.entryId), isNot(contains(sip.id)));
      expect(preview.blocked, 0);
      expect(preview.movementHints, 0);
    });

    test(
      'apply writes the others and leaves the linked entry untouched',
      () async {
        Future<List<ChangeLog>> sipLogs() => (db.select(
          db.changeLogs,
        )..where((t) => t.entityId.equals(sip.id))).get();
        final preview = await service.previewApplyToUnreviewed();
        final before = await ledger();
        // The setUp's rule classification wrote one audit row; apply adds none.
        final logsBefore = await sipLogs();

        expect(await service.applyToUnreviewed(preview), 1);
        final applied = await row(swiggy.id);
        expect(applied.kind, TransactionKind.expense.name);
        expect(applied.categoryId, food.id);
        expect(applied.merchant, 'Swiggy');
        expect(_mapEquals((await ledger())[sip.id]!, before[sip.id]!), isTrue);
        expect(await sipLogs(), logsBefore);
      },
    );

    test('onlyRuleId of the linked entry\'s rule finds nothing', () async {
      final preview = await service.previewApplyToUnreviewed(
        onlyRuleId: sipRule.id,
      );
      expect(preview.changes, isEmpty);
      expect(preview.blocked, 0);
      expect(preview.movementHints, 0);
    });

    test('unlinking reopens the entry', () async {
      await db.customStatement(
        'UPDATE investment_txns SET ledger_entry_id = NULL',
      );
      final preview = await service.previewApplyToUnreviewed();
      final change = preview.changes.singleWhere((c) => c.entryId == sip.id);
      expect(change.ruleId, sipRule.id);
      expect(change.fromMerchant, isNull);
      expect(change.toMerchant, 'Synthetic AMC');
    });
  });
}

bool _mapEquals(Map<String, Object?> a, Map<String, Object?> b) {
  if (a.length != b.length) return false;
  for (final key in a.keys) {
    if (a[key] != b[key]) return false;
  }
  return true;
}
