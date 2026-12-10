import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';

final _constraintFailure = isA<SqliteException>().having(
  (error) => error.resultCode,
  'SQLite constraint result code',
  19,
);

void main() {
  late AppDatabase db;

  Future<void> insert(String table, Map<String, Object?> values) =>
      db.customStatement(
        'INSERT INTO $table (${values.keys.join(', ')}) '
        'VALUES (${List.filled(values.length, '?').join(', ')})',
        values.values.toList(),
      );

  Future<void> reject(String table, Map<String, Object?> values) async {
    await expectLater(
      insert(table, values),
      throwsA(_constraintFailure),
      reason: '$table must reject $values',
    );
  }

  Future<List<String>> columnsOf(String table) async =>
      (await db.customSelect('PRAGMA table_info($table)').get())
          .map((r) => r.read<String>('name'))
          .toList();

  Map<String, Object?> template([Map<String, Object?> extra = const {}]) => {
    'category_id': 'food',
    'amount_paise': 100,
    ...extra,
  };

  Map<String, Object?> budget([Map<String, Object?> extra = const {}]) => {
    'month': '2024-02',
    'category_id': 'food',
    'planned_paise': 100,
    ...extra,
  };

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await insert('categories', {'id': 'food', 'name': 'Food'});
    await insert('categories', {'id': 'travel', 'name': 'Travel'});
  });

  test('columns and primary keys are exactly as designed', () async {
    expect(await columnsOf('budget_templates'), [
      'category_id',
      'owner_id',
      'amount_paise',
    ]);
    expect(await columnsOf('budgets'), [
      'owner_id',
      'month',
      'category_id',
      'planned_paise',
    ]);
    final pk = await db.customSelect('PRAGMA table_info(budgets)').get();
    expect(
      [
        for (final r
            in pk..sort((a, b) => a.read<int>('pk') - b.read<int>('pk')))
          if (r.read<int>('pk') > 0) r.read<String>('name'),
      ],
      ['owner_id', 'month', 'category_id'],
    );
  });

  test('owner defaults to the default profile; zero is accepted', () async {
    await insert('budget_templates', template({'amount_paise': 0}));
    await insert('budgets', budget({'planned_paise': 0}));
    final t = await db.select(db.budgetTemplates).getSingle();
    final b = await db.select(db.budgets).getSingle();
    expect(t.ownerId, defaultProfileId);
    expect(t.amountPaise, 0);
    expect(b.ownerId, defaultProfileId);
    expect(b.plannedPaise, 0);
  });

  test('negative and non-integer amounts are rejected', () async {
    for (final bad in <Object>[-1, 1.5, 'abc', '1.5']) {
      await reject('budget_templates', template({'amount_paise': bad}));
      await reject('budgets', budget({'planned_paise': bad}));
    }
  });

  test(
    'integer-looking text is stored as an integer by column affinity',
    () async {
      // SQLite INTEGER affinity converts the text '100' to the integer 100
      // before the CHECK runs, so the stored value is still an integer.
      await insert('budget_templates', template({'amount_paise': '100'}));
      await insert('budgets', budget({'planned_paise': '100'}));
      for (final sql in [
        'SELECT typeof(amount_paise) AS t FROM budget_templates',
        'SELECT typeof(planned_paise) AS t FROM budgets',
      ]) {
        expect(
          (await db.customSelect(sql).getSingle()).read<String>('t'),
          'integer',
        );
      }
    },
  );

  test('bad month text is rejected; boundary months are accepted', () async {
    for (final bad in [
      '2024-13',
      '2024-1',
      '24-01',
      '2024-00',
      '2024-02-01',
      '',
      '0000-01',
      '0000-12',
    ]) {
      await reject('budgets', budget({'month': bad}));
    }
    for (final good in ['0001-01', '9999-12', '2024-12']) {
      await insert('budgets', budget({'month': good}));
    }
  });

  test('duplicate keys are rejected', () async {
    await insert('budget_templates', template());
    await reject('budget_templates', template({'amount_paise': 5}));
    await insert('budgets', budget());
    await reject('budgets', budget({'planned_paise': 5}));
    // Another month or category is a different key.
    await insert('budgets', budget({'month': '2024-03'}));
    await insert('budgets', budget({'category_id': 'travel'}));
  });

  test(
    'unknown categories and owners are rejected by the foreign keys',
    () async {
      await reject('budget_templates', template({'category_id': 'missing'}));
      await reject('budgets', budget({'category_id': 'missing'}));
      await reject('budget_templates', template({'owner_id': 'missing'}));
      await reject('budgets', budget({'owner_id': 'missing'}));
    },
  );

  test('a category with budget rows cannot be deleted', () async {
    await insert('budget_templates', template());
    await insert('budgets', budget({'category_id': 'travel'}));
    for (final id in ['food', 'travel']) {
      await expectLater(
        db.customStatement('DELETE FROM categories WHERE id = ?', [id]),
        throwsA(_constraintFailure),
      );
    }
  });

  test('budgets_category index has the expected ordered columns', () async {
    final info = await db
        .customSelect('PRAGMA index_info(budgets_category)')
        .get();
    expect(info.map((r) => r.read<String>('name')), ['category_id', 'month']);
  });
}
