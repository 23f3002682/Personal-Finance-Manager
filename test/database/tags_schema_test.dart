import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';

final _constraintFailure = isA<SqliteException>().having(
  (error) => error.resultCode,
  'SQLite constraint result code',
  19,
);

const _stamp = '2024-02-29T10:00:00.000Z';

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

  Future<void> insertEntry(String id) => insert('ledger_entries', {
    'id': id,
    'account_id': 'bank',
    'date': '2024-02-29',
    'amount_paise': 50000,
    'direction': 'debit',
    'kind': 'unclassified',
    'created_at': _stamp,
    'updated_at': _stamp,
  });

  Future<int> count(String table) async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle())
          .read<int>('n');

  Future<List<String>> columnsOf(String table) async =>
      (await db.customSelect('PRAGMA table_info($table)').get())
          .map((r) => r.read<String>('name'))
          .toList();

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await insert('accounts', {
      'id': 'bank',
      'name': 'Bank',
      'type': 'bank',
      'opening_date': '2024-01-01',
    });
    await insertEntry('e1');
    await insertEntry('e2');
  });

  group('tags', () {
    test('columns are exactly id, owner_id, name, archived', () async {
      expect(await columnsOf('tags'), ['id', 'owner_id', 'name', 'archived']);
    });

    test('defaults: own profile, not archived', () async {
      await insert('tags', {'id': 't1', 'name': 'Goa trip'});
      final tag = await db.select(db.tags).getSingle();
      expect(tag.ownerId, defaultProfileId);
      expect(tag.archived, isFalse);
      expect(tag.name, 'Goa trip');
    });

    test('blank and untrimmed names are refused', () async {
      // SQLite trim() strips spaces only; other whitespace is refused by
      // normalizeTagName (repository, restore rule).
      for (final bad in ['', '   ', ' Goa', 'Goa ']) {
        await reject('tags', {'id': 'bad', 'name': bad});
      }
      expect(await count('tags'), 0);
    });

    test('40 characters are accepted, 41 refused', () async {
      await insert('tags', {'id': 't40', 'name': 'a' * 40});
      await reject('tags', {'id': 't41', 'name': 'b' * 41});
      // SQLite length() counts characters: 40 two-unit emoji fit.
      await insert('tags', {'id': 'emoji', 'name': '\u{1F334}' * 40});
    });

    test('names differing only in ASCII case are the same tag', () async {
      await insert('tags', {'id': 't1', 'name': 'Goa trip'});
      await reject('tags', {'id': 't2', 'name': 'goa TRIP'});
      await reject('tags', {'id': 't3', 'name': 'Goa trip'});
    });

    test('names differing only in non-ASCII case are different tags', () async {
      await insert('tags', {'id': 't1', 'name': 'Éclair'});
      await insert('tags', {'id': 't2', 'name': 'éclair'});
      expect(await count('tags'), 2);
    });

    test('the same name on another profile is allowed', () async {
      await insert('profiles', {'id': 'other', 'name': 'Other'});
      await insert('tags', {'id': 't1', 'name': 'Goa trip'});
      await insert('tags', {
        'id': 't2',
        'name': 'Goa trip',
        'owner_id': 'other',
      });
      expect(await count('tags'), 2);
    });

    test('a missing or null owner is refused', () async {
      await reject('tags', {'id': 't1', 'name': 'Goa', 'owner_id': 'nobody'});
      await reject('tags', {'id': 't2', 'name': 'Goa', 'owner_id': null});
    });
  });

  group('entry_tags', () {
    setUp(() async {
      await insert('tags', {'id': 'goa', 'name': 'Goa trip'});
      await insert('tags', {'id': 'tax', 'name': 'Tax deductible'});
    });

    test('columns are exactly entry_id and tag_id', () async {
      expect(await columnsOf('entry_tags'), ['entry_id', 'tag_id']);
    });

    test('one link per pair; an entry may carry several tags', () async {
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'goa'});
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'tax'});
      await insert('entry_tags', {'entry_id': 'e2', 'tag_id': 'goa'});
      await reject('entry_tags', {'entry_id': 'e1', 'tag_id': 'goa'});
      expect(await count('entry_tags'), 3);
    });

    test('dangling entry or tag ids are refused', () async {
      await reject('entry_tags', {'entry_id': 'missing', 'tag_id': 'goa'});
      await reject('entry_tags', {'entry_id': 'e1', 'tag_id': 'missing'});
      expect(await count('entry_tags'), 0);
    });

    test('an archived tag keeps its links', () async {
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'goa'});
      await db.customStatement("UPDATE tags SET archived = 1 WHERE id = 'goa'");
      expect(await count('entry_tags'), 1);
    });

    test('deleting a tag removes its links and no entry', () async {
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'goa'});
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'tax'});
      await insert('entry_tags', {'entry_id': 'e2', 'tag_id': 'goa'});
      await db.customStatement("DELETE FROM tags WHERE id = 'goa'");
      final links = await db.select(db.entryTags).get();
      expect(links.map((l) => (l.entryId, l.tagId)), [('e1', 'tax')]);
      expect(await count('ledger_entries'), 2);
    });

    test('deleting a ledger entry removes its links and no tag', () async {
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'goa'});
      await insert('entry_tags', {'entry_id': 'e1', 'tag_id': 'tax'});
      await insert('entry_tags', {'entry_id': 'e2', 'tag_id': 'goa'});
      await db.customStatement("DELETE FROM ledger_entries WHERE id = 'e1'");
      final links = await db.select(db.entryTags).get();
      expect(links.map((l) => (l.entryId, l.tagId)), [('e2', 'goa')]);
      expect(await count('tags'), 2);
    });

    test('entry_tags_tag indexes tag_id then entry_id', () async {
      final columns = await db
          .customSelect("PRAGMA index_info('entry_tags_tag')")
          .get();
      expect(columns.map((r) => r.read<String>('name')), [
        'tag_id',
        'entry_id',
      ]);
    });
  });
}
