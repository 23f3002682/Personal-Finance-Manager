import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/tags/data/tag_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../imports/import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;
  late TagRepository repo;

  setUp(() async {
    h = await ImportRepoHarness.create();
    repo = TagRepository(h.db, ids: SequentialIdGenerator(prefix: 'tag'));
  });

  tearDown(() async {
    await h.db.close();
  });

  Matcher stateError(String text) =>
      isA<StateError>().having((e) => e.message, 'message', text);

  Future<String> manualEntry([String narration = 'Synthetic entry']) async {
    final bank = (await h.personal.accounts()).isEmpty
        ? await h.createBankAccount(openingBalance: m(100000))
        : (await h.personal.accounts()).first;
    final entry = await h.personal.addManual(
      accountId: bank.id,
      date: d('2026-04-10'),
      amount: m(1000),
      direction: EntryDirection.debit,
      kind: TransactionKind.unclassified,
      narration: narration,
    );
    return entry.id;
  }

  Future<List<Map<String, Object?>>> rows(String sql) async =>
      (await h.db.customSelect(sql).get()).map((r) => r.data).toList();

  Future<int> count(String table) async =>
      (await h.db
              .customSelect('SELECT COUNT(*) AS n FROM "$table"')
              .getSingle())
          .read<int>('n');

  Future<List<String>> names(String entryId) async =>
      (await repo.tagsForEntry(entryId)).map((t) => t.name).toList();

  Future<void> insertForeignProfileTag() async {
    await h.db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await h.db.customStatement(
      "INSERT INTO tags (id, owner_id, name) VALUES ('foreign', 'other', 'Foreign')",
    );
  }

  group('names and creation', () {
    test('list on a fresh database is empty', () async {
      expect(await repo.list(), isEmpty);
    });

    test('create normalises whitespace and returns the stored tag', () async {
      final tag = await repo.create('  Goa \t trip ');
      expect(tag.name, 'Goa trip');
      expect(tag.archived, isFalse);
      expect(tag.id, 'tag-1');
      expect((await repo.byId(tag.id))!.name, 'Goa trip');
      expect(await repo.byId('missing'), isNull);
    });

    test('create refuses a duplicate in any ASCII case', () async {
      await repo.create('Goa trip');
      await expectLater(
        repo.create('goa TRIP'),
        throwsA(stateError('A tag with this name already exists.')),
      );
      expect(await count('tags'), 1);
    });

    test(
      'non-ASCII case differences are two tags (documented limit)',
      () async {
        await repo.create('Éclair');
        await repo.create('éclair');
        expect(await repo.list(), hasLength(2));
      },
    );

    test(
      'invalid names throw the tag.dart ArgumentError and write nothing',
      () async {
        await expectLater(repo.create('   '), throwsA(isA<ArgumentError>()));
        await expectLater(
          repo.create('a\u0001b'),
          throwsA(isA<ArgumentError>()),
        );
        await expectLater(
          repo.create('x' * 41),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Tag name is too long.',
            ),
          ),
        );
        expect(await count('tags'), 0);
      },
    );

    test('rename keeps archived and stores the normalised name', () async {
      final tag = await repo.create('Old');
      await repo.setArchived(tag.id, true);
      final renamed = await repo.rename(tag.id, '  New   name ');
      expect(renamed.name, 'New name');
      expect(renamed.archived, isTrue);
      expect((await repo.byId(tag.id))!.name, 'New name');
    });

    test(
      'rename to another tag name is refused and keeps the old name',
      () async {
        await repo.create('Alpha');
        final beta = await repo.create('Beta');
        await expectLater(
          repo.rename(beta.id, 'ALPHA'),
          throwsA(stateError('A tag with this name already exists.')),
        );
        expect((await repo.byId(beta.id))!.name, 'Beta');
      },
    );

    test('rename to a different-case spelling of its own name works', () async {
      final tag = await repo.create('goa trip');
      final renamed = await repo.rename(tag.id, 'Goa Trip');
      expect(renamed.name, 'Goa Trip');
      expect((await repo.byId(tag.id))!.name, 'Goa Trip');
    });

    test(
      'rename with an invalid name throws ArgumentError, nothing changes',
      () async {
        final tag = await repo.create('Keep');
        await expectLater(
          repo.rename(tag.id, ' '),
          throwsA(isA<ArgumentError>()),
        );
        expect((await repo.byId(tag.id))!.name, 'Keep');
      },
    );
  });

  group('ordering and archive', () {
    test('list orders by name ignoring ASCII case', () async {
      for (final n in ['beta', 'Alpha', 'alpha2', 'Gamma']) {
        await repo.create(n);
      }
      expect((await repo.list()).map((t) => t.name), [
        'Alpha',
        'alpha2',
        'beta',
        'Gamma',
      ]);
    });

    test('list can hide archived tags', () async {
      final a = await repo.create('A');
      await repo.create('B');
      await repo.setArchived(a.id, true);
      expect((await repo.list()).map((t) => t.name), ['A', 'B']);
      expect((await repo.list(includeArchived: false)).map((t) => t.name), [
        'B',
      ]);
      await repo.setArchived(a.id, false);
      expect(await repo.list(includeArchived: false), hasLength(2));
    });

    test(
      'archiving keeps links and tagsForEntry still returns the tag',
      () async {
        final entry = await manualEntry();
        final tag = await repo.create('Trip');
        await repo.addTag(entry, tag.id);
        await repo.setArchived(tag.id, true);
        final tags = await repo.tagsForEntry(entry);
        expect(tags.single.name, 'Trip');
        expect(tags.single.archived, isTrue);
      },
    );

    test('addTag of an archived tag is refused', () async {
      final entry = await manualEntry();
      final tag = await repo.create('Old');
      await repo.setArchived(tag.id, true);
      await expectLater(
        repo.addTag(entry, tag.id),
        throwsA(stateError('Tag is archived.')),
      );
      expect(await count('entry_tags'), 0);
    });

    test('setEntryTags keeps an already-linked archived tag', () async {
      final entry = await manualEntry();
      final old = await repo.create('Old');
      final fresh = await repo.create('Fresh');
      await repo.addTag(entry, old.id);
      await repo.setArchived(old.id, true);
      await repo.setEntryTags(entry, [old.id, fresh.id]);
      expect(await names(entry), ['Fresh', 'Old']);
    });

    test(
      'setEntryTags adding a new archived tag fails and changes nothing',
      () async {
        final entry = await manualEntry();
        final keep = await repo.create('Keep');
        final old = await repo.create('Old');
        await repo.addTag(entry, keep.id);
        await repo.setArchived(old.id, true);
        await expectLater(
          repo.setEntryTags(entry, [old.id]),
          throwsA(stateError('Tag is archived.')),
        );
        expect(await names(entry), ['Keep']);
      },
    );

    test('an archived tag can always be removed', () async {
      final entry = await manualEntry();
      final tag = await repo.create('Old');
      await repo.addTag(entry, tag.id);
      await repo.setArchived(tag.id, true);
      await repo.removeTag(entry, tag.id);
      expect(await repo.tagsForEntry(entry), isEmpty);
      await repo.addTag(entry, (await repo.create('B')).id);
      await repo.setEntryTags(entry, []);
      expect(await repo.tagsForEntry(entry), isEmpty);
    });
  });

  group('links', () {
    test('untagged entry has no tags; tagsForEntries edge cases', () async {
      final entry = await manualEntry();
      expect(await repo.tagsForEntry(entry), isEmpty);
      expect(await repo.tagsForEntries([]), isEmpty);
      final map = await repo.tagsForEntries([entry, 'unknown']);
      expect(map.keys, containsAll([entry, 'unknown']));
      expect(map[entry], isEmpty);
      expect(map['unknown'], isEmpty);
    });

    test(
      'addTag twice makes one link; removeTag of a missing link is a no-op',
      () async {
        final entry = await manualEntry();
        final a = await repo.create('A');
        final b = await repo.create('B');
        await repo.addTag(entry, a.id);
        await repo.addTag(entry, a.id);
        expect(await count('entry_tags'), 1);
        await repo.removeTag(entry, b.id);
        await repo.removeTag(entry, 'no-such-tag');
        expect(await count('entry_tags'), 1);
      },
    );

    test('setEntryTags replaces the set and ignores duplicates', () async {
      final entry = await manualEntry();
      final a = await repo.create('A');
      final b = await repo.create('B');
      final c = await repo.create('C');
      await repo.setEntryTags(entry, [a.id, a.id, b.id]);
      expect(await names(entry), ['A', 'B']);
      await repo.setEntryTags(entry, [b.id, c.id]);
      expect(await names(entry), ['B', 'C']);
      await repo.setEntryTags(entry, []);
      expect(await count('entry_tags'), 0);
    });

    test('a failing setEntryTags leaves the previous links', () async {
      final entry = await manualEntry();
      final keep = await repo.create('Keep');
      final other = await repo.create('Other');
      await repo.addTag(entry, keep.id);
      await expectLater(
        repo.setEntryTags(entry, [other.id, 'missing']),
        throwsA(stateError('Tag not found.')),
      );
      expect(await names(entry), ['Keep']);
    });

    test('tags of one entry do not tag the other leg of a transfer', () async {
      final bank = await h.createBankAccount(openingBalance: m(100000));
      final cash = await h.createCashAccount();
      final legs = await h.personal.move(
        fromAccountId: bank.id,
        toAccountId: cash.id,
        date: d('2026-04-12'),
        amount: m(5000),
      );
      final tag = await repo.create('Move');
      await repo.addTag(legs.first.id, tag.id);
      expect(await names(legs.first.id), ['Move']);
      expect(await repo.tagsForEntry(legs.last.id), isEmpty);
    });

    test('imported and derived entries can be tagged and untagged', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(100000),
        openingDate: d('2026-03-01'),
      );
      final cash = await h.createCashAccount();
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('tags'),
        sourceName: 'tags.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(85000),
          rows: [
            bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(5000)),
            bankRow(ordinal: 1, date: d('2026-04-06'), debit: m(10000)),
          ],
        ),
      );
      await h.imports.setDecision(
        batchId,
        1,
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            counterAccountId: cash.id,
            kind: TransactionKind.transfer,
          ),
        ),
      );
      await h.imports.commit(batchId);
      final imported = (await h.personal.transactions(accountId: bank.id))
          .where((t) => t.source == 'import')
          .first
          .id;
      final derived = (await h.personal.transactions(accountId: cash.id))
          .single;
      expect(derived.source, 'derived');
      final tag = await repo.create('Any');
      await repo.addTag(imported, tag.id);
      await repo.setEntryTags(derived.id, [tag.id]);
      expect(await repo.usageCount(tag.id), 2);
      await repo.removeTag(imported, tag.id);
      await repo.setEntryTags(derived.id, []);
      expect(await repo.usageCount(tag.id), 0);
    });

    test('a tag of another profile cannot be linked or listed', () async {
      final entry = await manualEntry();
      await insertForeignProfileTag();
      await expectLater(
        repo.addTag(entry, 'foreign'),
        throwsA(stateError('Tag belongs to another profile.')),
      );
      await expectLater(
        repo.setEntryTags(entry, ['foreign']),
        throwsA(stateError('Tag belongs to another profile.')),
      );
      expect(await repo.list(), isEmpty);
      expect((await repo.byId('foreign'))!.name, 'Foreign');
      expect(await count('entry_tags'), 0);
    });

    test('tagsForEntries covers every id across chunks', () async {
      final e1 = await manualEntry('one');
      final e2 = await manualEntry('two');
      final e3 = await manualEntry('three');
      final a = await repo.create('A');
      final b = await repo.create('B');
      await repo.addTag(e1, b.id);
      await repo.addTag(e1, a.id);
      await repo.addTag(e3, a.id);
      final requested = [
        e1,
        for (var i = 0; i < 598; i++) 'unknown-$i',
        e2,
        for (var i = 598; i < 1197; i++) 'unknown-$i',
        e3,
        'unknown-last',
      ];
      expect(requested, hasLength(1201));
      final map = await repo.tagsForEntries(requested);
      expect(map.keys.toSet(), requested.toSet());
      expect(map[e1]!.map((t) => t.name), ['A', 'B']);
      expect(map[e2], isEmpty);
      expect(map[e3]!.map((t) => t.name), ['A']);
      expect(map['unknown-700'], isEmpty);
    });
  });

  group('missing ids', () {
    test('unknown tag ids', () async {
      final entry = await manualEntry();
      final notFound = throwsA(stateError('Tag not found.'));
      await expectLater(repo.rename('x', 'Name'), notFound);
      await expectLater(repo.setArchived('x', true), notFound);
      await expectLater(repo.usageCount('x'), notFound);
      await expectLater(repo.delete('x'), notFound);
      await expectLater(repo.setEntryTags(entry, ['x']), notFound);
      await expectLater(repo.addTag(entry, 'x'), notFound);
    });

    test('unknown entry ids', () async {
      final tag = await repo.create('T');
      final notFound = throwsA(stateError('Entry not found.'));
      await expectLater(repo.tagsForEntry('x'), notFound);
      await expectLater(repo.setEntryTags('x', [tag.id]), notFound);
      await expectLater(repo.addTag('x', tag.id), notFound);
      await expectLater(repo.removeTag('x', tag.id), notFound);
    });
  });

  group('delete', () {
    test('returns the number of links removed and keeps the entries', () async {
      final e1 = await manualEntry('one');
      final e2 = await manualEntry('two');
      final e3 = await manualEntry('three');
      final doomed = await repo.create('Doomed');
      final other = await repo.create('Other');
      final unused = await repo.create('Unused');
      for (final e in [e1, e2, e3]) {
        await repo.addTag(e, doomed.id);
      }
      await repo.addTag(e1, other.id);
      expect(await repo.usageCount(doomed.id), 3);
      expect(await repo.delete(unused.id), 0);
      expect(await repo.delete(doomed.id), 3);
      expect(await repo.byId(doomed.id), isNull);
      expect(await names(e1), ['Other']);
      expect(await repo.tagsForEntry(e2), isEmpty);
      expect(await count('ledger_entries'), 3);
      expect(await repo.usageCount(other.id), 1);
    });
  });

  group('no side effects on entries', () {
    test('tag writes leave ledger_entries and change_logs untouched', () async {
      final entry = await manualEntry();
      final a = await repo.create('A');
      final b = await repo.create('B');
      final entriesBefore = await rows('SELECT * FROM ledger_entries');
      final logsBefore = await rows('SELECT * FROM change_logs');
      h.clock.advance(const Duration(hours: 5));
      await repo.addTag(entry, a.id);
      await repo.setEntryTags(entry, [a.id, b.id]);
      await repo.removeTag(entry, a.id);
      await repo.setArchived(b.id, true);
      await repo.delete(b.id);
      expect(await rows('SELECT * FROM ledger_entries'), entriesBefore);
      expect(await rows('SELECT * FROM change_logs'), logsBefore);
    });
  });

  group('survival across entry edits', () {
    test(
      'editManual keeps tags; deleteManual removes links but keeps the tag',
      () async {
        final bank = await h.createBankAccount(openingBalance: m(100000));
        final entry = await h.personal.addManual(
          accountId: bank.id,
          date: d('2026-04-10'),
          amount: m(1000),
          direction: EntryDirection.debit,
          kind: TransactionKind.unclassified,
          narration: 'Before',
        );
        final tag = await repo.create('Keep');
        await repo.addTag(entry.id, tag.id);
        await h.personal.editManual(
          id: entry.id,
          accountId: bank.id,
          date: d('2026-04-11'),
          amount: m(2000),
          direction: EntryDirection.debit,
          kind: TransactionKind.unclassified,
          narration: 'After',
          merchant: null,
          note: 'edited',
        );
        expect(await names(entry.id), ['Keep']);
        await h.personal.deleteManual(entry.id);
        expect(await count('entry_tags'), 0);
        expect((await repo.byId(tag.id))!.name, 'Keep');
      },
    );

    test('classifyImported keeps tags', () async {
      final bank = await h.createBankAccount(
        openingBalance: m(100000),
        openingDate: d('2026-03-01'),
      );
      final batchId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('classify'),
        sourceName: 'classify.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(100000),
          closingBalance: m(99000),
          rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(1000))],
        ),
      );
      await h.imports.commit(batchId);
      final entryId =
          (await h.db
                  .customSelect(
                    'SELECT id FROM ledger_entries WHERE import_batch_id = ?',
                    variables: [Variable(batchId)],
                  )
                  .getSingle())
              .read<String>('id');
      final tag = await repo.create('Keep');
      await repo.addTag(entryId, tag.id);
      await h.writer.classifyImported(
        entryId,
        kind: TransactionKind.expense,
        categoryId: (await h.categories.categories())
            .firstWhere((c) => c.type == CategoryType.expense)
            .id,
        note: 'classified',
      );
      expect(await names(entryId), ['Keep']);
    });
  });
}
