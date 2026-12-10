import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/default_categories.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late CategoryRepository categoryRepo;
  late PersonalRepository personal;
  late Account bank;
  late Category food;
  final day = LocalDate(2024, 2, 29);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedClock(DateTime.utc(2024, 3, 1, 12));
    final ids = SequentialIdGenerator();
    personal = PersonalRepository(database: db, clock: clock, ids: ids);
    categoryRepo = CategoryRepository(database: db, clock: clock, ids: ids);
    bank = await personal.createAccount(
      name: 'Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2024, 1, 1),
    );
    food = await categoryRepo.createCategory('Food');
  });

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

  test('category edit/archive keeps history and seeding is idempotent without resetting edits', () async {
    await categoryRepo.seedCategories();
    final first = (await db.select(db.categories).get())
        .map((r) => r.toJson())
        .toList();
    await categoryRepo.seedCategories();
    expect(
      (await db.select(db.categories).get()).map((r) => r.toJson()).toList(),
      first,
    );
    final custom = await categoryRepo.createCategory('  Custom  ');
    expect(custom.name, 'Custom');
    final before = (await (db.select(
      db.categories,
    )..where((t) => t.id.equals('food'))).getSingle()).toJson();
    await categoryRepo.editCategory(
      id: 'food',
      name: '  Meals  ',
      archived: true,
      parentId: null,
    );
    await categoryRepo.seedCategories();
    final categories = await categoryRepo.categories();
    expect(categories, hasLength(defaultCategories.length + 2));
    expect(categories.singleWhere((c) => c.id == 'food').name, 'Meals');
    expect(categories.singleWhere((c) => c.id == 'food').archived, isTrue);
    expect(
      categories.map((c) => c.name),
      orderedEquals([...categories.map((c) => c.name)]..sort()),
    );
    expect(
      (await categoryRepo.categories(includeArchived: false)).map((c) => c.id),
      isNot(contains('food')),
    );
    expect(categories.map((c) => c.id), contains(custom.id));
    final log = await db.select(db.changeLogs).getSingle();
    expect(log.entityType, 'category');
    expect(log.entityId, 'food');
    expect(log.action, 'edit');
    expect(jsonDecode(log.previousJson), before);
  });

  group('category type and parent', () {
    Future<void> editCat(Category c, {String? parentId, bool? archived}) =>
        categoryRepo.editCategory(
          id: c.id,
          name: c.name,
          archived: archived ?? c.archived,
          parentId: parentId,
        );

    const invalidParent = 'Invalid parent category.';
    Matcher invalid() =>
        isA<ArgumentError>().having((e) => e.message, 'message', invalidParent);

    test(
      'the default list has 52 categories in a valid two-level tree',
      () async {
        expect(defaultCategories, hasLength(52));
        expect(defaultCategories.map((c) => c.id).toSet(), hasLength(52));
        expect(defaultCategories.map((c) => c.name).toSet(), hasLength(52));
        await categoryRepo.seedCategories();
        final all = {for (final c in await categoryRepo.categories()) c.id: c};
        expect(
          all.values.where((c) => c.type == CategoryType.income),
          hasLength(9),
        );
        // 19 expense + 9 income top level, plus setUp's own "Food" category.
        expect(all.values.where((c) => c.parentId == null), hasLength(29));
        expect(all.values.where((c) => c.parentId != null), hasLength(24));
        for (final child in all.values.where((c) => c.parentId != null)) {
          final parent = all[child.parentId]!;
          expect(parent.parentId, isNull, reason: child.id);
          expect(parent.type, child.type, reason: child.id);
        }
        expect(all['food_delivery']!.parentId, 'food');
        expect(all['salary']!.type, CategoryType.income);
      },
    );

    test('the original 11 default ids and names are unchanged', () async {
      await categoryRepo.seedCategories();
      final all = {
        for (final c in await categoryRepo.categories()) c.id: c.name,
      };
      expect({
        for (final id in _originalDefaults.keys) id: all[id],
      }, _originalDefaults);
    });

    test('cash_spending is seeded once as a top-level expense', () async {
      await categoryRepo.seedCategories();
      await categoryRepo.seedCategories();
      final rows = (await categoryRepo.categories())
          .where((c) => c.id == 'cash_spending')
          .toList();
      expect(rows, hasLength(1));
      expect(rows.single.name, 'Cash spending');
      expect(rows.single.type, CategoryType.expense);
      expect(rows.single.parentId, isNull);
      expect(rows.single.archived, isFalse);
      expect(
        (await categoryRepo.categories()).where(
          (c) => c.name == 'Cash spending',
        ),
        hasLength(1),
      );
    });

    test('re-seeding keeps a user rename and does not duplicate', () async {
      await categoryRepo.seedCategories();
      await categoryRepo.editCategory(
        id: 'food_delivery',
        name: 'Takeaway',
        archived: false,
        parentId: 'food',
      );
      await categoryRepo.seedCategories();
      final all = {for (final c in await categoryRepo.categories()) c.id: c};
      expect(all['food_delivery']!.name, 'Takeaway');
      expect(all.length, defaultCategories.length + 1); // plus setUp's Food
    });

    test('createCategory stores type and a top-level parent', () async {
      final parent = await categoryRepo.createCategory('Pets');
      final child = await categoryRepo.createCategory(
        'Vet',
        parentId: parent.id,
      );
      final income = await categoryRepo.createCategory(
        'Tips',
        type: CategoryType.income,
      );
      final read = {for (final c in await categoryRepo.categories()) c.id: c};
      expect(read[child.id]!.parentId, parent.id);
      expect(read[child.id]!.type, CategoryType.expense);
      expect(read[income.id]!.type, CategoryType.income);
      expect(read[parent.id]!.parentId, isNull);
    });

    test(
      'createCategory rejects missing, archived, nested and cross-type parents',
      () async {
        final parent = await categoryRepo.createCategory('Pets');
        final child = await categoryRepo.createCategory(
          'Vet',
          parentId: parent.id,
        );
        final incomeParent = await categoryRepo.createCategory(
          'Tips',
          type: CategoryType.income,
        );
        final archived = await categoryRepo.createCategory('Old');
        await editCat(archived, archived: true);
        for (final parentId in ['missing', archived.id, child.id]) {
          await rejectsUnchanged(
            () => categoryRepo.createCategory('X', parentId: parentId),
            invalid(),
          );
        }
        await rejectsUnchanged(
          () => categoryRepo.createCategory('X', parentId: incomeParent.id),
          invalid(),
        );
        await rejectsUnchanged(
          () => categoryRepo.createCategory(
            'X',
            type: CategoryType.income,
            parentId: parent.id,
          ),
          invalid(),
        );
      },
    );

    test(
      'editCategory sets, validates and clears the parent; type is unchanged',
      () async {
        final parent = await categoryRepo.createCategory('Pets');
        final other = await categoryRepo.createCategory('Home');
        final incomeParent = await categoryRepo.createCategory(
          'Tips',
          type: CategoryType.income,
        );
        final child = await categoryRepo.createCategory('Vet');
        await editCat(child, parentId: parent.id);
        var read = {for (final c in await categoryRepo.categories()) c.id: c};
        expect(read[child.id]!.parentId, parent.id);
        expect(read[child.id]!.type, CategoryType.expense);
        await editCat(child, parentId: other.id);
        await rejectsUnchanged(
          () => editCat(child, parentId: incomeParent.id),
          invalid(),
        );
        await rejectsUnchanged(
          () => editCat(child, parentId: child.id),
          invalid(),
        );
        await rejectsUnchanged(
          () => editCat(child, parentId: 'missing'),
          invalid(),
        );
        await editCat(child, parentId: null);
        read = {for (final c in await categoryRepo.categories()) c.id: c};
        expect(read[child.id]!.parentId, isNull);
      },
    );

    test('editCategory rejects an archived or nested parent, and a parent with children becoming a child', () async {
      final parent = await categoryRepo.createCategory('Pets');
      final child = await categoryRepo.createCategory(
        'Vet',
        parentId: parent.id,
      );
      final loose = await categoryRepo.createCategory('Loose');
      final archived = await categoryRepo.createCategory('Old');
      await editCat(archived, archived: true);
      await rejectsUnchanged(
        () => editCat(loose, parentId: archived.id),
        invalid(),
      );
      await rejectsUnchanged(
        () => editCat(loose, parentId: child.id),
        invalid(),
      );
      await rejectsUnchanged(
        () => editCat(parent, parentId: loose.id),
        invalid(),
      );
    });

    test(
      'archiving a parent leaves its children usable and editable',
      () async {
        final parent = await categoryRepo.createCategory('Pets');
        final child = await categoryRepo.createCategory(
          'Vet',
          parentId: parent.id,
        );
        await editCat(parent, archived: true);
        expect(
          await personal.addManual(
            accountId: bank.id,
            date: day,
            amount: const Money(10000),
            direction: EntryDirection.debit,
            kind: TransactionKind.expense,
            categoryId: child.id,
          ),
          isA<LedgerTransaction>(),
        );
        await categoryRepo.editCategory(
          id: child.id,
          name: 'Vet visits',
          archived: false,
          parentId: parent.id,
        );
        final read = (await categoryRepo.categories()).singleWhere(
          (c) => c.id == child.id,
        );
        expect(read.name, 'Vet visits');
        expect(read.parentId, parent.id);
      },
    );

    test('a category with budgets cannot get a parent (D-065)', () async {
      final [tpl, month, free] = [
        for (final n in ['Pets', 'Fun', 'Free'])
          await categoryRepo.createCategory(n),
      ];
      await db.customStatement(
        'INSERT INTO budget_templates (category_id, amount_paise) VALUES (?, 0)',
        [tpl.id],
      );
      await db.customStatement(
        "INSERT INTO budgets (month, category_id, planned_paise) VALUES ('2024-01', ?, 1)",
        [month.id],
      );
      final hasBudgets = isA<ArgumentError>().having(
        (e) => e.message,
        'message',
        'Category has budgets.',
      );
      for (final c in [tpl, month]) {
        await rejectsUnchanged(() => editCat(c, parentId: food.id), hasBudgets);
        await categoryRepo.editCategory(
          id: c.id,
          name: 'New ${c.name}',
          archived: true,
          parentId: null,
        );
        final read = (await categoryRepo.categories()).singleWhere(
          (r) => r.id == c.id,
        );
        expect(
          (read.name, read.archived, read.parentId),
          ('New ${c.name}', true, null),
        );
      }
      await editCat(free, parentId: food.id);
      expect(
        (await categoryRepo.categories())
            .singleWhere((r) => r.id == free.id)
            .parentId,
        food.id,
      );
    });

    test('Category rejects a blank parent or one equal to its own id', () {
      expect(
        () => Category(id: 'a', name: 'A', parentId: 'a'),
        throwsArgumentError,
      );
      expect(
        () => Category(id: 'a', name: 'A', parentId: ' '),
        throwsArgumentError,
      );
      expect(Category(id: 'a', name: 'A').type, CategoryType.expense);
    });
  });

  test('editCategory writes the same audit row shape as before', () async {
    await categoryRepo.editCategory(
      id: food.id,
      name: 'Meals',
      archived: false,
      parentId: null,
    );
    final log = await db.select(db.changeLogs).getSingle();
    expect(log.entityType, 'category');
    expect(log.action, 'edit');
    expect(log.entityId, food.id);
    expect(log.previousJson, contains('Food'));
  });
}

const _originalDefaults = {
  'food': 'Food & dining',
  'groceries': 'Groceries',
  'transport': 'Transport',
  'housing': 'Housing',
  'utilities': 'Utilities',
  'shopping': 'Shopping',
  'health': 'Health',
  'travel': 'Travel',
  'entertainment': 'Entertainment',
  'education': 'Education',
  'other': 'Other',
};
