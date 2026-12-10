import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late RuleRepository repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2026, 4, 1, 10, 30));
    ids = SequentialIdGenerator(prefix: 'rule');
    repo = RuleRepository(db, clock: clock, ids: ids);
    await db
        .into(db.accounts)
        .insert(
          AccountsCompanion.insert(
            id: 'acc-bank',
            name: 'Bank',
            type: 'bank',
            openingDate: '2026-01-01',
          ),
        );
    await db
        .into(db.accounts)
        .insert(
          AccountsCompanion.insert(
            id: 'acc-old',
            name: 'Old',
            type: 'wallet',
            openingDate: '2026-01-01',
            archived: const Value(true),
          ),
        );
    await _category(db, 'cat-food', 'expense');
    await _category(db, 'cat-pay', 'income');
    await _category(db, 'cat-gone', 'expense', archived: true);
    await _incomeSource(db, 'src-job');
    await _incomeSource(db, 'src-gone', archived: true);
  });

  Future<int> ruleRows() async => (await db.select(db.rules).get()).length;

  Future<void> expectRefused(
    Future<Object?> Function() write,
    Matcher matcher,
  ) async {
    final before = await ruleRows();
    await expectLater(write(), throwsA(matcher));
    expect(await ruleRows(), before);
  }

  Future<Rule> manual(
    String text, {
    String name = 'Rule',
    RuleSource source = RuleSource.manual,
    int priority = 0,
    List<RuleCondition>? extra,
    RuleActions? actions,
  }) => repo.create(
    name: name,
    source: source,
    priority: priority,
    conditions: [NarrationContains(text), ...?extra],
    actions: actions ?? RuleActions(merchant: 'Shop'),
  );

  group('create and read', () {
    test('create then read back equals the original', () async {
      final created = await repo.create(
        name: 'Food',
        source: RuleSource.manual,
        priority: 5,
        conditions: [
          PayeeEquals('Swiggy'),
          DirectionIs(EntryDirection.debit),
          AmountBetween(min: Money(100), max: Money(900)),
        ],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'cat-food',
          merchant: 'Swiggy',
        ),
      );
      final read = await repo.byId(created.id);
      expect(read, isNotNull);
      expect(read!.id, created.id);
      expect(read.name, 'Food');
      expect(read.source, RuleSource.manual);
      expect(read.priority, 5);
      expect(read.enabled, isTrue);
      expect(read.conditions, created.conditions);
      expect(read.actions, created.actions);
      expect(read.conditionKey, created.conditionKey);
      final row = await db.select(db.rules).getSingle();
      expect(row.conditionKey, created.conditionKey);
      expect(row.createdAt, '2026-04-01T10:30:00.000Z');
      expect(row.updatedAt, row.createdAt);
      expect(await repo.byId('missing'), isNull);
    });

    test('byConditions finds the rule of that source only', () async {
      final a = await manual('alpha');
      expect(
        (await repo.byConditions(RuleSource.manual, [
          NarrationContains('ALPHA'),
        ]))?.id,
        a.id,
      );
      expect(
        await repo.byConditions(RuleSource.learned, [
          NarrationContains('alpha'),
        ]),
        isNull,
      );
    });

    test('rule constructor errors pass through unchanged', () async {
      await expectRefused(
        () => manual('alpha', priority: 5000),
        isA<ArgumentError>(),
      );
    });
  });

  group('refused writes', () {
    test('1: create with builtin source', () async {
      await expectRefused(
        () => manual('alpha', source: RuleSource.builtin),
        isA<ArgumentError>(),
      );
    });

    test('3: payee condition that normalises to empty', () async {
      await expectRefused(
        () => repo.create(
          name: 'Empty payee',
          source: RuleSource.manual,
          conditions: [PayeeEquals('upi/')],
          actions: RuleActions(merchant: 'Shop'),
        ),
        isA<ArgumentError>(),
      );
      final ok = await manual('alpha');
      await expectRefused(
        () => repo.update(
          ok.id,
          name: 'Empty payee',
          priority: 0,
          conditions: [PayeeEquals('upi/')],
          actions: RuleActions(merchant: 'Shop'),
        ),
        isA<ArgumentError>(),
      );
    });

    test('4: category with no expense or income kind', () async {
      for (final kind in [null, TransactionKind.investment]) {
        await expectRefused(
          () => manual(
            'alpha',
            actions: RuleActions(kind: kind, categoryId: 'cat-food'),
          ),
          isA<ArgumentError>(),
        );
      }
    });

    test('5: category missing, archived or of the wrong type', () async {
      for (final (kind, categoryId) in [
        (TransactionKind.expense, 'cat-missing'),
        (TransactionKind.expense, 'cat-gone'),
        (TransactionKind.income, 'cat-food'),
        (TransactionKind.expense, 'cat-pay'),
      ]) {
        await expectRefused(
          () => manual(
            'alpha',
            actions: RuleActions(kind: kind, categoryId: categoryId),
          ),
          isA<ArgumentError>(),
        );
      }
      final ok = await manual(
        'alpha',
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: 'cat-pay',
        ),
      );
      expect(ok.actions.categoryId, 'cat-pay');
    });

    test('6: income source missing or archived', () async {
      for (final sourceId in ['src-missing', 'src-gone']) {
        await expectRefused(
          () => manual(
            'alpha',
            actions: RuleActions(
              kind: TransactionKind.income,
              incomeSourceId: sourceId,
            ),
          ),
          isA<ArgumentError>(),
        );
      }
      final ok = await manual(
        'alpha',
        actions: RuleActions(
          kind: TransactionKind.income,
          incomeSourceId: 'src-job',
        ),
      );
      expect(ok.actions.incomeSourceId, 'src-job');
    });

    test('7: counter account missing or archived', () async {
      for (final accountId in ['acc-missing', 'acc-old']) {
        await expectRefused(
          () => manual(
            'alpha',
            actions: RuleActions(
              movementHint: MovementHint(
                kind: TransactionKind.transfer,
                counterAccountId: accountId,
              ),
            ),
          ),
          isA<ArgumentError>(),
        );
      }
      final ok = await manual(
        'alpha',
        actions: RuleActions(
          movementHint: MovementHint(
            kind: TransactionKind.transfer,
            counterAccountId: 'acc-bank',
          ),
        ),
      );
      expect(ok.actions.movementHint?.counterAccountId, 'acc-bank');
    });

    test('update refuses archived targets too', () async {
      final rule = await manual('alpha');
      await expectRefused(
        () => repo.update(
          rule.id,
          name: 'Rule',
          priority: 0,
          conditions: [NarrationContains('alpha')],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: 'cat-gone',
          ),
        ),
        isA<ArgumentError>(),
      );
      expect((await repo.byId(rule.id))!.actions.categoryId, isNull);
    });
  });

  group('uniqueness', () {
    test('duplicate condition set in the same source is refused', () async {
      await manual('alpha');
      await expectRefused(
        () => manual('ALPHA', name: 'Other'),
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'A rule with these conditions already exists.',
        ),
      );
    });

    test('same set as learned next to a manual one is accepted', () async {
      await manual('alpha');
      final learned = await manual('alpha', source: RuleSource.learned);
      expect(learned.source, RuleSource.learned);
      expect(await ruleRows(), 2);
    });

    test('condition order does not matter', () async {
      await manual('alpha', extra: [DirectionIs(EntryDirection.debit)]);
      await expectRefused(
        () => repo.create(
          name: 'Reordered',
          source: RuleSource.manual,
          conditions: [
            DirectionIs(EntryDirection.debit),
            NarrationContains('alpha'),
          ],
          actions: RuleActions(merchant: 'Shop'),
        ),
        isA<StateError>(),
      );
    });

    test('update onto another rule key fails and leaves the row', () async {
      await manual('alpha');
      final b = await manual('bravo', name: 'B', priority: 3);
      await expectRefused(
        () => repo.update(
          b.id,
          name: 'Changed',
          priority: 9,
          conditions: [NarrationContains('alpha')],
          actions: RuleActions(merchant: 'Other'),
        ),
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'A rule with these conditions already exists.',
        ),
      );
      final after = (await repo.byId(b.id))!;
      expect(after.name, 'B');
      expect(after.priority, 3);
      expect(after.conditions, [NarrationContains('bravo')]);
      expect(after.actions.merchant, 'Shop');
    });
  });

  group('update, enable, delete', () {
    test('update replaces the editable fields only', () async {
      final rule = await manual('alpha', source: RuleSource.learned);
      clock.advance(const Duration(days: 1));
      final updated = await repo.update(
        rule.id,
        name: 'Renamed',
        priority: 7,
        conditions: [NarrationStartsWith('bravo')],
        actions: RuleActions(merchant: 'Bravo'),
      );
      expect(updated.id, rule.id);
      expect(updated.source, RuleSource.learned);
      final row = await db.select(db.rules).getSingle();
      expect(row.name, 'Renamed');
      expect(row.priority, 7);
      expect(row.createdAt, '2026-04-01T10:30:00.000Z');
      expect(row.updatedAt, '2026-04-02T10:30:00.000Z');
      expect(row.conditionKey, updated.conditionKey);
      expect((await repo.byId(rule.id))!.actions.merchant, 'Bravo');
    });

    test('setEnabled toggles and touches updated_at only', () async {
      final rule = await manual('alpha');
      clock.advance(const Duration(hours: 1));
      await repo.setEnabled(rule.id, false);
      var row = await db.select(db.rules).getSingle();
      expect(row.enabled, isFalse);
      expect(row.createdAt, '2026-04-01T10:30:00.000Z');
      expect(row.updatedAt, '2026-04-01T11:30:00.000Z');
      await repo.setEnabled(rule.id, true);
      row = await db.select(db.rules).getSingle();
      expect(row.enabled, isTrue);
    });

    test('unknown id raises StateError', () async {
      await expectLater(
        repo.update(
          'nope',
          name: 'X',
          priority: 0,
          conditions: [NarrationContains('alpha')],
          actions: RuleActions(merchant: 'Shop'),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Rule nope not found.',
          ),
        ),
      );
      await expectLater(repo.setEnabled('nope', true), throwsStateError);
      await expectLater(repo.delete('nope'), throwsStateError);
    });

    test(
      'builtin rows cannot be updated or deleted but can be disabled',
      () async {
        final builtin = Rule(
          id: 'builtin.test',
          name: 'Built in',
          source: RuleSource.builtin,
          conditions: [NarrationContains('salary')],
          actions: RuleActions(merchant: 'Pay'),
        );
        await _insertRaw(
          db,
          id: builtin.id,
          source: 'builtin',
          conditionsJson: '{"version":1,"all":[{"type":"narrationContains","text":"salary"}]}',
          actionsJson: '{"version":1,"merchant":"Pay"}',
          conditionKey: builtin.conditionKey,
        );
        await expectLater(
          repo.update(
            builtin.id,
            name: 'X',
            priority: 0,
            conditions: [NarrationContains('other')],
            actions: RuleActions(merchant: 'Shop'),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Built-in rules cannot be edited or deleted.',
            ),
          ),
        );
        await expectLater(repo.delete(builtin.id), throwsStateError);
        expect(await ruleRows(), 1);
        await repo.setEnabled(builtin.id, false);
        expect((await repo.byId(builtin.id))!.enabled, isFalse);
      },
    );

    test('delete keeps entries classified and nulls rule_id', () async {
      final rule = await manual(
        'alpha',
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'cat-food',
        ),
      );
      await _batch(db);
      await _entry(db, 'e1', '2026-03-31', rule.id);
      await _entry(db, 'e2', '2026-04-01', rule.id);
      expect((await repo.hits()).containsKey(rule.id), isTrue);

      await repo.delete(rule.id);

      expect(await repo.byId(rule.id), isNull);
      final entries = await db.select(db.ledgerEntries).get();
      expect(entries, hasLength(2));
      for (final entry in entries) {
        expect(entry.kind, 'expense');
        expect(entry.categoryId, 'cat-food');
        expect(entry.ruleId, isNull);
      }
      expect((await repo.hits()).containsKey(rule.id), isFalse);
    });
  });

  group('ordering', () {
    test('all() orders by source, priority, condition count, id', () async {
      final learned = await manual(
        'learned one',
        source: RuleSource.learned,
        priority: 10,
      );
      final manualP0 = await manual('manual zero', priority: 0);
      final manualP5 = await manual('manual five', priority: 5);
      final twoConditions = await manual(
        'manual two',
        extra: [DirectionIs(EntryDirection.debit)],
      );
      final tieA = await manual('tie aaa');
      final tieB = await manual('tie bbb');
      final ordered = (await repo.all()).map((r) => r.id).toList();
      expect(ordered, [
        manualP5.id,
        twoConditions.id,
        manualP0.id,
        tieA.id,
        tieB.id,
        learned.id,
      ]);
    });

    test('manual priority 0 comes before learned priority 10', () async {
      final learned = await manual(
        'learned one',
        source: RuleSource.learned,
        priority: 10,
      );
      final manualRule = await manual('manual zero');
      expect((await repo.all()).map((r) => r.id), [manualRule.id, learned.id]);
    });

    test('enabledInOrder leaves out disabled rules', () async {
      final a = await manual('alpha');
      final b = await manual('bravo');
      await repo.setEnabled(a.id, false);
      expect((await repo.enabledInOrder()).map((r) => r.id), [b.id]);
      expect((await repo.all()).map((r) => r.id), containsAll([a.id, b.id]));
    });
  });

  group('hits', () {
    test('count and last date, rules without entries absent', () async {
      final used = await manual('alpha');
      final unused = await manual('bravo');
      await _batch(db);
      await _entry(db, 'e1', '2026-03-31', used.id);
      await _entry(db, 'e2', '2026-04-01', used.id);
      await _entry(db, 'e3', '2026-04-02', null);
      final hits = await repo.hits();
      expect(hits.keys, [used.id]);
      expect(hits[used.id]!.count, 2);
      expect(hits[used.id]!.lastDate, LocalDate.parse('2026-04-01'));
      expect(hits.containsKey(unused.id), isFalse);
    });
  });

  group('corrupt rows', () {
    test('all() throws StateError with the id and no rule text', () async {
      await _insertRaw(
        db,
        id: 'bad-1',
        source: 'manual',
        conditionsJson:
            '{"version":1,"all":[{"type":"narrationContains",'
            '"text":"SECRETTEXT","extra":1}]}',
        actionsJson: '{"version":1,"merchant":"Pay"}',
        conditionKey: 'narrationContains:secrettext',
      );
      await expectLater(
        repo.all(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Rule bad-1 is unreadable.',
          ),
        ),
      );
    });

    test('non-JSON text is also unreadable', () async {
      await _insertRaw(
        db,
        id: 'bad-2',
        source: 'manual',
        conditionsJson: 'not json',
        actionsJson: '{}',
        conditionKey: 'k',
      );
      await expectLater(repo.byId('bad-2'), throwsStateError);
    });
  });

  group('ruleContext', () {
    test('includes archived categories, sources and accounts', () async {
      final context = await repo.ruleContext();
      expect(context.categories['cat-food'], (
        type: 'expense',
        archived: false,
      ));
      expect(context.categories['cat-pay'], (type: 'income', archived: false));
      expect(context.categories['cat-gone'], (type: 'expense', archived: true));
      expect(context.incomeSourceArchived, {
        'src-job': false,
        'src-gone': true,
      });
      expect(context.accounts['acc-bank'], (
        type: AccountType.bank,
        archived: false,
      ));
      expect(context.accounts['acc-old'], (
        type: AccountType.wallet,
        archived: true,
      ));
    });
  });
}

Future<void> _category(
  AppDatabase db,
  String id,
  String type, {
  bool archived = false,
}) => db
    .into(db.categories)
    .insert(
      CategoriesCompanion.insert(
        id: id,
        name: id,
        type: Value(type),
        archived: Value(archived),
      ),
    );

Future<void> _incomeSource(
  AppDatabase db,
  String id, {
  bool archived = false,
}) => db
    .into(db.incomeSources)
    .insert(
      IncomeSourcesCompanion.insert(
        id: id,
        name: id,
        type: 'salary',
        archived: Value(archived),
      ),
    );

Future<void> _insertRaw(
  AppDatabase db, {
  required String id,
  required String source,
  required String conditionsJson,
  required String actionsJson,
  required String conditionKey,
}) => db
    .into(db.rules)
    .insert(
      RulesCompanion.insert(
        id: id,
        name: 'Raw',
        source: source,
        conditionsJson: conditionsJson,
        actionsJson: actionsJson,
        conditionKey: conditionKey,
        createdAt: '2026-04-01T10:30:00.000Z',
        updatedAt: '2026-04-01T10:30:00.000Z',
      ),
    );

Future<void> _batch(AppDatabase db) => db
    .into(db.importBatches)
    .insert(
      ImportBatchesCompanion.insert(
        id: 'batch-1',
        accountId: 'acc-bank',
        fileHash: 'hash-1',
        status: const Value('committed'),
        reconcileStatus: const Value('reconciled'),
        committedAt: const Value('2026-04-01T00:00:00.000Z'),
        createdAt: '2026-04-01T00:00:00.000Z',
      ),
    );

Future<void> _entry(AppDatabase db, String id, String date, String? ruleId) =>
    db
        .into(db.ledgerEntries)
        .insert(
          LedgerEntriesCompanion.insert(
            id: id,
            accountId: 'acc-bank',
            date: date,
            amountPaise: 500,
            direction: 'debit',
            kind: 'expense',
            categoryId: const Value('cat-food'),
            importBatchId: const Value('batch-1'),
            source: const Value('import'),
            ruleId: Value(ruleId),
            createdAt: '2026-04-01T00:00:00.000Z',
            updatedAt: '2026-04-01T00:00:00.000Z',
          ),
        );
