import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/category_suggestion.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/services/ai_category_suggestion_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';

// All narrations, names and amounts below are synthetic.

const _rahulUpi = 'UPI/DR/412345678901/RAHUL KUMAR/SBIN/rahulk@okaxis/Payment';
const _priyaUpi =
    'UPI-PRIYA SHARMA-priya.s@okhdfcbank-HDFC0001234-512345678901-UPI';

/// Records the exact prompt and payload objects, then delegates.
final class _SpyClient implements AiClient {
  _SpyClient(this.inner);

  final FakeAiClient inner;
  final List<(AiPrompt, AiPayload)> received = [];

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) {
    received.add((prompt, payload));
    return inner.generateJson(prompt: prompt, payload: payload);
  }

  @override
  Future<List<String>> listModels() => inner.listModels();
}

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late PersonalRepository repo;
  late ImportedLedgerWriter writer;
  late RuleRepository rules;
  late CategoryRepository categories;
  late AiCategorySuggestionService service;

  late Account bank;
  late Account card;
  late Category food;
  late Category travel;

  final opening = LocalDate(2025, 1, 1);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2025, 3, 1, 9));
    ids = SequentialIdGenerator();
    repo = PersonalRepository(database: db, clock: clock, ids: ids);
    writer = ImportedLedgerWriter(db, clock: clock, ids: ids);
    rules = RuleRepository(db, clock: clock, ids: ids);
    categories = CategoryRepository(database: db, clock: clock, ids: ids);
    service = AiCategorySuggestionService(db, clock: clock, ids: ids);

    bank = await repo.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    card = await repo.createAccount(
      name: 'Rewards Card',
      type: AccountType.creditCard,
      openingDate: opening,
    );
    travel = await categories.createCategory(
      'Travel',
      type: CategoryType.expense,
    );
    food = await categories.createCategory('Food', type: CategoryType.expense);
  });

  Future<String> stagedBatch({Account? account}) async {
    final id = ids.newId();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: id,
            accountId: (account ?? bank).id,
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
    Account? account,
    int paise = 15000,
    EntryDirection direction = EntryDirection.debit,
    bool reviewed = false,
    TransactionKind kind = TransactionKind.unclassified,
    String? categoryId,
  }) => writer.insertImported(
    batchId: batchId,
    accountId: (account ?? bank).id,
    date: LocalDate(2025, 2, 10),
    amount: Money(paise),
    direction: direction,
    narration: narration,
    reviewed: reviewed,
    kind: kind,
    categoryId: categoryId,
  );

  /// One committed bank batch with the given debit narrations.
  Future<String> committedBatch(List<String> narrations) async {
    final batch = await stagedBatch();
    for (final narration in narrations) {
      await imp(batch, narration);
    }
    await commit(batch);
    return batch;
  }

  Future<List<String>> keysOf(String batchId) async {
    final request = await service.prepare(batchId);
    return [for (final keys in request!.payeeKeysByMerchantId.values) ...keys];
  }

  Future<LedgerRow> row(String id) =>
      (db.select(db.ledgerEntries)..where((t) => t.id.equals(id))).getSingle();

  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .get();
    return {
      for (final t in tables)
        t.data['name'] as String: [
          for (final r
              in await db
                  .customSelect('SELECT * FROM "${t.data['name']}" ORDER BY 1')
                  .get())
            r.data,
        ],
    };
  }

  group('recentBatches', () {
    test('committed only, newest first, then id; never undone', () async {
      final older = await committedBatch(['ALPHA STORES']);
      clock.advance(const Duration(days: 1));
      final b1 = await committedBatch(['ALPHA STORES']);
      final b2 = await committedBatch(['ALPHA STORES']);
      await stagedBatch(account: card);
      final undone = await committedBatch(['ALPHA STORES']);
      await (db.update(
        db.importBatches,
      )..where((t) => t.id.equals(undone))).write(
        ImportBatchesCompanion(
          status: const Value('undone'),
          undoneAt: Value(clock.nowUtc().toIso8601String()),
        ),
      );

      final batches = await service.recentBatches();

      final sameTime = [b1, b2]..sort();
      expect([for (final b in batches) b.id], [...sameTime, older]);
      expect(batches.first.accountName, 'Primary Bank');
      expect(batches.first.committedAt, '2025-03-02T09:00:00.000Z');
      expect(batches.first.periodStart, isNull);
    });

    test('at most 20', () async {
      for (var i = 0; i < 21; i++) {
        await committedBatch(['ALPHA STORES']);
      }
      expect(await service.recentBatches(), hasLength(20));
    });
  });

  group('prepare', () {
    test('unknown, staged and undone batches are errors', () async {
      await expectLater(
        service.prepare('missing'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Import not found.',
          ),
        ),
      );
      final staged = await stagedBatch(account: card);
      await imp(staged, 'ALPHA STORES', account: card);
      await expectLater(
        service.prepare(staged),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Import is not committed.',
          ),
        ),
      );
      final undone = await committedBatch(['ALPHA STORES']);
      await (db.update(
        db.importBatches,
      )..where((t) => t.id.equals(undone))).write(
        ImportBatchesCompanion(
          status: const Value('undone'),
          undoneAt: Value(clock.nowUtc().toIso8601String()),
        ),
      );
      await expectLater(
        service.prepare(undone),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Import is not committed.',
          ),
        ),
      );
    });

    test(
      'only that batch: another batch\'s unknown payee is not a candidate',
      () async {
        final mine = await committedBatch(['ALPHA STORES']);
        await committedBatch(['BETA STORES']);
        expect(await keysOf(mine), ['alpha stores']);
      },
    );

    test(
      'excludes reviewed, classified, linked, credit and manual entries',
      () async {
        final batch = await stagedBatch();
        await imp(batch, 'OPEN STORES');
        await imp(batch, 'REVIEWED STORES', reviewed: true);
        await imp(
          batch,
          'CLASSIFIED STORES',
          kind: TransactionKind.expense,
          categoryId: food.id,
        );
        final cash = await repo.createAccount(
          name: 'Wallet Cash',
          type: AccountType.cash,
          openingDate: opening,
        );
        final linked = await imp(batch, 'LINKED STORES');
        await writer.addDerivedCounterLeg(
          importedEntryId: linked.id,
          counterAccountId: cash.id,
          kind: TransactionKind.transfer,
        );
        await imp(batch, 'CREDIT STORES', direction: EntryDirection.credit);
        await commit(batch);
        await repo.addManual(
          accountId: bank.id,
          date: LocalDate(2025, 2, 5),
          amount: const Money(900),
          direction: EntryDirection.debit,
          kind: TransactionKind.unclassified,
          narration: 'MANUAL STORES',
        );

        expect(await keysOf(batch), ['open stores']);
      },
    );

    test('entries on an archived account are excluded', () async {
      final batch = await committedBatch(['ALPHA STORES']);
      await (db.update(db.accounts)..where((t) => t.id.equals(bank.id))).write(
        const AccountsCompanion(archived: Value(true)),
      );
      expect(await service.prepare(batch), isNull);
    });

    test('empty-key narrations are skipped', () async {
      final batch = await committedBatch(['UPI/', 'ALPHA STORES']);
      final request = await service.prepare(batch);
      expect(request!.skippedPayees, 0);
      expect(request.payeeKeysByMerchantId.values.expand((k) => k), [
        'alpha stores',
      ]);
    });

    test('ordered by total desc, then count desc, then key asc', () async {
      final batch = await stagedBatch();
      // total 600 x1
      await imp(batch, 'ZETA STORES', paise: 600);
      // total 400 x2
      await imp(batch, 'YOTA STORES', paise: 200);
      await imp(batch, 'YOTA STORES', paise: 200);
      // total 400 x1, tie on total and count, broken by key
      await imp(batch, 'GAMMA STORES', paise: 400);
      await imp(batch, 'BETA STORES', paise: 400);
      await commit(batch);

      expect(await keysOf(batch), [
        'zeta stores',
        'yota stores',
        'beta stores',
        'gamma stores',
      ]);
    });

    test(
      'card spend sends names without a marker word; bank does not',
      () async {
        final cardBatch = await stagedBatch(account: card);
        await imp(cardBatch, 'ZOMATO ORDER', account: card);
        await commit(cardBatch);
        final bankBatch = await committedBatch(['ZOMATO ORDER']);

        expect(await keysOf(cardBatch), ['zomato order']);
        expect(await service.prepare(bankBatch), isNull);
      },
    );

    test('archived and income categories are not offered', () async {
      final old = await categories.createCategory(
        'Old stuff',
        type: CategoryType.expense,
      );
      await (db.update(db.categories)..where((t) => t.id.equals(old.id))).write(
        const CategoriesCompanion(archived: Value(true)),
      );
      await categories.createCategory('Salary', type: CategoryType.income);
      final batch = await committedBatch(['ALPHA STORES']);

      final request = await service.prepare(batch);

      // Ordered by name: Food, Travel.
      expect(request!.categoryIdByLocalId, {'c1': food.id, 'c2': travel.id});
      expect(request.payload.body, isNot(contains('Old stuff')));
      expect(request.payload.body, isNot(contains('Salary')));
      expect(await service.expenseCategoryNames(), {
        food.id: 'Food',
        travel.id: 'Travel',
      });
    });

    test('only person-to-person UPI payees gives null', () async {
      final batch = await committedBatch([_rahulUpi, _priyaUpi]);
      expect(await service.prepare(batch), isNull);
    });
  });

  group('send', () {
    test(
      'one call with the request prompt and the identical payload',
      () async {
        final batch = await committedBatch(['ALPHA STORES']);
        final request = (await service.prepare(batch))!;
        final fake = FakeAiClient(
          jsonResults: [
            {
              'suggestions': [
                {'merchantId': 'm1', 'categoryId': 'c1'},
              ],
            },
          ],
        );
        final spy = _SpyClient(fake);
        final before = await snapshot();

        final result = await service.send(request, spy);

        expect(fake.calls.length, 1);
        expect(spy.received.single.$1, request.prompt);
        expect(identical(spy.received.single.$2, request.payload), isTrue);
        expect(result, isA<CategorySuggestionsAccepted>());
        expect((result as CategorySuggestionsAccepted).suggestions, [
          CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
        ]);
        expect(await snapshot(), before);
      },
    );

    test('a rejected answer leaves the database unchanged', () async {
      final batch = await committedBatch(['ALPHA STORES']);
      final request = (await service.prepare(batch))!;
      final fake = FakeAiClient(
        jsonResults: [
          {
            'suggestions': [
              {'merchantId': 'm9', 'categoryId': 'c1'},
            ],
          },
        ],
      );
      final before = await snapshot();

      final result = await service.send(request, fake);

      expect(fake.calls.length, 1);
      expect(result, isA<CategorySuggestionsRejected>());
      expect(await snapshot(), before);
    });

    test('an AiException passes through and nothing is stored', () async {
      final batch = await committedBatch(['ALPHA STORES']);
      final request = (await service.prepare(batch))!;
      final fake = FakeAiClient(
        jsonResults: [const AiException(AiErrorCode.quota)],
      );
      final before = await snapshot();

      await expectLater(
        service.send(request, fake),
        throwsA(
          isA<AiException>().having((e) => e.code, 'code', AiErrorCode.quota),
        ),
      );
      expect(fake.calls.length, 1);
      expect(await snapshot(), before);
    });
  });

  group('accept', () {
    final conditions = [
      PayeeEquals('alpha stores'),
      DirectionIs(EntryDirection.debit),
    ];

    test(
      'creates a learned rule and applies it to that payee\'s debits only',
      () async {
        final batch = await stagedBatch();
        final a1 = await imp(batch, 'ALPHA STORES');
        final a2 = await imp(batch, 'Alpha  Stores');
        final credit = await imp(
          batch,
          'ALPHA STORES',
          direction: EntryDirection.credit,
        );
        final other = await imp(batch, 'BETA STORES');
        await commit(batch);

        final changed = await service.accept(
          CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
        );

        expect(changed, 2);
        final saved = await rules.all();
        expect(saved, hasLength(1));
        expect(saved.single.source, RuleSource.learned);
        expect(saved.single.enabled, isTrue);
        expect(saved.single.name, 'alpha stores');
        expect(
          saved.single.actions,
          RuleActions(kind: TransactionKind.expense, categoryId: food.id),
        );
        for (final entry in [a1, a2]) {
          final r = await row(entry.id);
          expect(r.kind, TransactionKind.expense.name);
          expect(r.categoryId, food.id);
          expect(r.ruleId, saved.single.id);
        }
        for (final entry in [credit, other]) {
          final r = await row(entry.id);
          expect(r.kind, TransactionKind.unclassified.name);
          expect(r.categoryId, isNull);
          expect(r.ruleId, isNull);
        }
      },
    );

    test('updates and re-enables a disabled learned rule', () async {
      await committedBatch(['ALPHA STORES']);
      final existing = await rules.create(
        name: 'Alpha',
        source: RuleSource.learned,
        conditions: conditions,
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );
      await rules.setEnabled(existing.id, false);

      final changed = await service.accept(
        CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
      );

      expect(changed, 1);
      final saved = await rules.all();
      expect(saved, hasLength(1));
      expect(saved.single.id, existing.id);
      expect(saved.single.enabled, isTrue);
      expect(saved.single.actions.categoryId, food.id);
    });

    test(
      'a manual rule with these conditions: StateError, nothing saved',
      () async {
        await committedBatch(['ALPHA STORES']);
        await rules.create(
          name: 'Mine',
          source: RuleSource.manual,
          conditions: conditions,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: travel.id,
          ),
        );
        final before = await snapshot();

        await expectLater(
          service.accept(
            CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'A rule of your own already covers this payee.',
            ),
          ),
        );
        expect(await snapshot(), before);
      },
    );

    test('an archived category: ArgumentError, no rule written', () async {
      await committedBatch(['ALPHA STORES']);
      await (db.update(db.categories)..where((t) => t.id.equals(food.id)))
          .write(const CategoriesCompanion(archived: Value(true)));
      final before = await snapshot();

      await expectLater(
        service.accept(
          CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
        ),
        throwsArgumentError,
      );
      expect(await rules.all(), isEmpty);
      expect(await snapshot(), before);
    });

    // CD-5 pinning tests: accept runs its checks and writes in one transaction.
    test('CD-5: an enabled learned rule is updated, not duplicated', () async {
      final batch = await stagedBatch();
      final a1 = await imp(batch, 'ALPHA STORES');
      final a2 = await imp(batch, 'ALPHA STORES');
      await commit(batch);
      final existing = await rules.create(
        name: 'Alpha',
        source: RuleSource.learned,
        conditions: conditions,
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: travel.id,
        ),
      );

      final changed = await service.accept(
        CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
      );

      expect(changed, 2);
      final saved = await rules.all();
      expect(saved.map((r) => r.id), [existing.id]);
      expect(saved.single.actions.categoryId, food.id);
      for (final entry in [a1, a2]) {
        final r = await row(entry.id);
        expect(r.kind, TransactionKind.expense.name);
        expect(r.categoryId, food.id);
        expect(r.ruleId, existing.id);
      }
    });

    test(
      'CD-5: a manual rule blocks with no learned rule and no entry change',
      () async {
        final batch = await stagedBatch();
        final entry = await imp(batch, 'ALPHA STORES');
        await commit(batch);
        final manual = await rules.create(
          name: 'Mine',
          source: RuleSource.manual,
          conditions: conditions,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: travel.id,
          ),
        );

        await expectLater(
          service.accept(
            CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'A rule of your own already covers this payee.',
            ),
          ),
        );
        expect((await rules.all()).map((r) => r.id), [manual.id]);
        final r = await row(entry.id);
        expect(r.kind, TransactionKind.unclassified.name);
        expect(r.categoryId, isNull);
        expect(r.ruleId, isNull);
      },
    );

    test(
      'CD-5: a category archived after suggesting rolls back everything',
      () async {
        final batch = await stagedBatch();
        final entry = await imp(batch, 'ALPHA STORES');
        await commit(batch);
        final existing = await rules.create(
          name: 'Alpha',
          source: RuleSource.learned,
          conditions: conditions,
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: travel.id,
          ),
        );
        await (db.update(db.categories)..where((t) => t.id.equals(food.id)))
            .write(const CategoriesCompanion(archived: Value(true)));
        final before = await snapshot();

        await expectLater(
          service.accept(
            CategorySuggestion(payeeKey: 'alpha stores', categoryId: food.id),
          ),
          throwsArgumentError,
        );
        expect(await snapshot(), before);
        final saved = await rules.all();
        expect(saved.single.id, existing.id);
        expect(saved.single.actions.categoryId, travel.id);
        expect((await row(entry.id)).kind, TransactionKind.unclassified.name);
      },
    );
  });
}
