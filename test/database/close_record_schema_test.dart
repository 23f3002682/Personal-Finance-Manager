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

  Future<void> insert(Map<String, Object?> values) => db.customStatement(
    'INSERT INTO networth_snapshots (${values.keys.join(', ')}) '
    'VALUES (${List.filled(values.length, '?').join(', ')})',
    values.values.toList(),
  );

  Map<String, Object?> row([Map<String, Object?> extra = const {}]) => {
    'month': '2024-02',
    'totals_json': '{"version":1}',
    'closed_at': '2024-03-01T10:00:00.000Z',
    ...extra,
  };

  Future<void> reject(Map<String, Object?> values) => expectLater(
    insert(values),
    throwsA(_constraintFailure),
    reason: 'must reject $values',
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
  });

  test(
    'columns and the (owner_id, month) primary key are as designed',
    () async {
      final info = await db
          .customSelect('PRAGMA table_info(networth_snapshots)')
          .get();
      expect(info.map((r) => r.read<String>('name')), [
        'owner_id',
        'month',
        'totals_json',
        'closed_at',
      ]);
      expect(info.every((r) => r.read<int>('notnull') == 1), isTrue);
      expect(
        [
          for (final r
              in info..sort((a, b) => a.read<int>('pk') - b.read<int>('pk')))
            if (r.read<int>('pk') > 0) r.read<String>('name'),
        ],
        ['owner_id', 'month'],
      );
    },
  );

  test('owner defaults to the default profile', () async {
    await insert(row());
    final stored = await db.select(db.netWorthSnapshots).getSingle();
    expect(stored.ownerId, defaultProfileId);
    expect(stored.month, '2024-02');
  });

  test('months outside YYYY-MM 0001-01..9999-12 are rejected', () async {
    for (final month in ['2024-13', '2024-1', '0000-01', '2024-00', '202402']) {
      await reject(row({'month': month}));
    }
    await insert(row({'month': '0001-01'}));
    await insert(row({'month': '9999-12'}));
    expect(await db.select(db.netWorthSnapshots).get(), hasLength(2));
  });

  test('non-JSON totals and an empty closed_at are rejected', () async {
    await reject(row({'totals_json': 'not json'}));
    await reject(row({'totals_json': '{"version":'}));
    await reject(row({'closed_at': ''}));
  });

  test('a duplicate (owner, month) is rejected', () async {
    await insert(row());
    await reject(row({'closed_at': '2024-03-02T10:00:00.000Z'}));
  });

  test('an unknown owner is rejected by the foreign key', () async {
    await reject(row({'owner_id': 'nobody'}));
    await db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await insert(row({'owner_id': 'other'}));
    await insert(row());
    expect(await db.select(db.netWorthSnapshots).get(), hasLength(2));
  });
}
