import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/data/budget_repository.dart';
import 'package:expense_manager/features/budgets/domain/budget.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late BudgetRepository repo;
  final feb = YearMonth(2024, 2);
  final mar = YearMonth(2024, 3);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await CategoryRepository(
      database: db,
      clock: FixedClock(DateTime.utc(2024, 3, 1)),
      ids: SequentialIdGenerator(),
    ).seedCategories();
    await db.customStatement(
      "INSERT INTO categories (id, name, archived) VALUES ('old', 'Old', 1)",
    );
    repo = BudgetRepository(db);
  });

  Future<String> snapshot() async => jsonEncode([
    for (final table in ['budget_templates', 'budgets'])
      (await db
              .customSelect('SELECT * FROM $table ORDER BY category_id, rowid')
              .get())
          .map((r) => r.data)
          .toList(),
  ]);

  Matcher problem(BudgetProblem p) => isA<BudgetException>()
      .having((e) => e.problem, 'problem', p)
      .having((e) => e.toString(), 'toString', 'BudgetException(${p.name})');

  Future<void> refused(Future<void> Function() write, BudgetProblem p) async {
    final before = await snapshot();
    await expectLater(write(), throwsA(problem(p)));
    expect(await snapshot(), before);
  }

  BudgetTemplate t(String id, int paise) =>
      BudgetTemplate(categoryId: id, amount: Money(paise));
  Budget b(YearMonth m, String id, int paise) =>
      Budget(month: m, categoryId: id, planned: Money(paise));

  /// A second profile with its own category, template and month rows.
  Future<void> otherOwner() async {
    for (final sql in [
      "INSERT INTO profiles (id, name) VALUES ('p2', 'Other')",
      "INSERT INTO categories (id, name, owner_id) VALUES ('p2-food', 'Food', 'p2')",
      "INSERT INTO budget_templates (category_id, owner_id, amount_paise) VALUES ('p2-food', 'p2', 700)",
      "INSERT INTO budgets (owner_id, month, category_id, planned_paise) VALUES ('p2', '2024-02', 'p2-food', 700)",
    ]) {
      await db.customStatement(sql);
    }
  }

  group('checks', () {
    test('refuse in the decided order with only a code', () async {
      for (final write in [
        (String id, Money m) => repo.setTemplate(id, m),
        (String id, Money m) => repo.setPlanned(feb, id, m),
      ]) {
        await refused(
          () => write('food_delivery', const Money(1)),
          BudgetProblem.notTopLevelExpense,
        );
        await refused(
          () => write('salary', const Money(1)),
          BudgetProblem.notTopLevelExpense,
        );
        await refused(
          () => write('missing', const Money(1)),
          BudgetProblem.categoryNotFound,
        );
        await refused(
          () => write('old', const Money(1)),
          BudgetProblem.archivedCategory,
        );
        await refused(
          () => write('food', const Money(-1)),
          BudgetProblem.negativeAmount,
        );
        // A negative amount wins over every category problem.
        await refused(
          () => write('missing', const Money(-1)),
          BudgetProblem.negativeAmount,
        );
      }
    });

    test('another owner\'s category is not found', () async {
      await otherOwner();
      await refused(
        () => repo.setTemplate('p2-food', const Money(1)),
        BudgetProblem.categoryNotFound,
      );
      await refused(
        () => repo.setPlanned(feb, 'p2-food', const Money(1)),
        BudgetProblem.categoryNotFound,
      );
    });
  });

  group('templates', () {
    test('setTemplate inserts, upserts and lists by category id', () async {
      expect(await repo.templates(), isEmpty);
      await repo.setTemplate('transport', const Money(500));
      await repo.setTemplate('food', const Money(100));
      await repo.setTemplate('food', const Money(250));
      await repo.setTemplate('other', Money.zero);
      expect(await repo.templates(), [
        t('food', 250),
        t('other', 0),
        t('transport', 500),
      ]);
    });

    test('removeTemplate leaves months alone; absent is a no-op', () async {
      await repo.setTemplate('food', const Money(100));
      await repo.copyTemplateInto(feb);
      await repo.removeTemplate('food');
      await repo.removeTemplate('food');
      await repo.removeTemplate('missing');
      expect(await repo.templates(), isEmpty);
      expect(await repo.month(feb), [b(feb, 'food', 100)]);
    });

    test('another owner\'s rows are never returned or removed', () async {
      await otherOwner();
      expect(await repo.templates(), isEmpty);
      expect(await repo.month(feb), isEmpty);
      await repo.removeTemplate('p2-food');
      final left = await db
          .customSelect('SELECT 1 FROM budget_templates')
          .get();
      expect(left, hasLength(1));
    });
  });

  group('months', () {
    test(
      'setPlanned stores zero, upserts, and other months stay empty',
      () async {
        await repo.setPlanned(feb, 'food', Money.zero);
        expect(await repo.month(feb), [b(feb, 'food', 0)]);
        await repo.setPlanned(feb, 'food', const Money(900));
        await repo.setPlanned(feb, 'groceries', const Money(5));
        expect(await repo.month(feb), [
          b(feb, 'food', 900),
          b(feb, 'groceries', 5),
        ]);
        expect(await repo.month(mar), isEmpty);
      },
    );

    test('copyTemplateInto with an empty template inserts nothing', () async {
      expect(await repo.copyTemplateInto(feb), 0);
      expect(await repo.month(feb), isEmpty);
    });

    test(
      'copy is insert-or-ignore: hand edits survive, reruns do nothing',
      () async {
        await repo.setTemplate('food', const Money(100));
        await repo.setTemplate('groceries', const Money(200));
        await repo.setTemplate('transport', const Money(300));
        await repo.setPlanned(feb, 'groceries', const Money(999)); // before
        expect(await repo.copyTemplateInto(feb), 2);
        await repo.setPlanned(feb, 'transport', const Money(1)); // after
        final before = await snapshot();
        expect(await repo.copyTemplateInto(feb), 0);
        expect(await snapshot(), before);
        expect(await repo.month(feb), [
          b(feb, 'food', 100),
          b(feb, 'groceries', 999),
          b(feb, 'transport', 1),
        ]);
        // A template added later is copied by the next call.
        await repo.setTemplate('other', Money.zero);
        expect(await repo.copyTemplateInto(feb), 1);
        expect(await repo.month(feb), hasLength(4));
        // Template changes never reach an existing month row.
        await repo.setTemplate('food', const Money(5));
        expect(await repo.copyTemplateInto(feb), 0);
        expect((await repo.month(feb)).first, b(feb, 'food', 100));
      },
    );

    test('templates of archived categories are skipped', () async {
      await repo.setTemplate('food', const Money(100));
      await repo.setTemplate('travel', const Money(200));
      await db.customStatement(
        "UPDATE categories SET archived = 1 WHERE id = 'travel'",
      );
      expect(await repo.copyTemplateInto(feb), 1);
      expect(await repo.month(feb), [b(feb, 'food', 100)]);
    });

    test('another owner\'s templates are never copied', () async {
      await otherOwner();
      await repo.setTemplate('food', const Money(100));
      expect(await repo.copyTemplateInto(feb), 1);
      expect(await repo.copyTemplateInto(mar), 1);
      expect(await repo.month(mar), [b(mar, 'food', 100)]);
      final p2 = await db
          .customSelect("SELECT month FROM budgets WHERE owner_id = 'p2'")
          .get();
      expect(p2.map((r) => r.read<String>('month')), ['2024-02']);
    });

    test('boundary months work', () async {
      await repo.setTemplate('food', const Money(100));
      for (final m in [YearMonth(1, 1), YearMonth(9999, 12)]) {
        expect(await repo.copyTemplateInto(m), 1);
        await repo.setPlanned(m, 'groceries', const Money(7));
        expect(await repo.month(m), [b(m, 'food', 100), b(m, 'groceries', 7)]);
      }
    });
  });

  test('value types compare by all fields', () {
    expect(t('a', 1), t('a', 1));
    expect(t('a', 1).hashCode, t('a', 1).hashCode);
    expect(t('a', 1), isNot(t('a', 2)));
    expect(t('a', 1), isNot(t('b', 1)));
    expect(b(feb, 'a', 1), b(YearMonth(2024, 2), 'a', 1));
    expect(b(feb, 'a', 1).hashCode, b(feb, 'a', 1).hashCode);
    expect(b(feb, 'a', 1), isNot(b(mar, 'a', 1)));
    expect(b(feb, 'a', 1), isNot(b(feb, 'b', 1)));
    expect(b(feb, 'a', 1), isNot(b(feb, 'a', 2)));
  });
}
