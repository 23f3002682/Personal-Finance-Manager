import 'package:drift/native.dart';
import 'package:expense_manager/app/tag_providers.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/tags/data/tag_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late String entryId;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final personal = PersonalRepository(
      database: db,
      clock: FixedClock(DateTime.utc(2026, 4, 30, 12)),
      ids: SequentialIdGenerator(prefix: 'p'),
    );
    final account = await personal.createAccount(
      name: 'Main Bank',
      type: AccountType.bank,
      openingBalance: Money(100000),
      openingDate: LocalDate(2026, 4, 1),
    );
    entryId = (await personal.addManual(
      accountId: account.id,
      date: LocalDate(2026, 4, 10),
      amount: Money(1000),
      direction: EntryDirection.debit,
      kind: TransactionKind.unclassified,
    )).id;
    final repository = TagRepository(
      db,
      ids: SequentialIdGenerator(prefix: 'tag'),
    );
    container = ProviderContainer(
      overrides: [
        tagRepositoryProvider.overrideWith((ref) async => repository),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<List<String>> tagNames() async =>
      (await container.read(tagsProvider.future)).map((t) => t.name).toList();

  Future<List<String>> entryTagNames() async =>
      (await container.read(entryTagsProvider(entryId).future))
          .map((t) => t.name)
          .toList();

  test('create re-reads tagsProvider', () async {
    expect(await tagNames(), isEmpty);
    final tag = await container.read(tagActionsProvider).create('Goa trip');
    expect(tag.name, 'Goa trip');
    expect(await tagNames(), ['Goa trip']);
  });

  test(
    'addTag, setEntryTags and removeTag re-read entryTagsProvider',
    () async {
      final actions = container.read(tagActionsProvider);
      final a = await actions.create('A');
      final b = await actions.create('B');
      expect(await entryTagNames(), isEmpty);
      await actions.addTag(entryId, a.id);
      expect(await entryTagNames(), ['A']);
      await actions.setEntryTags(entryId, [a.id, b.id]);
      expect(await entryTagNames(), ['A', 'B']);
      await actions.removeTag(entryId, a.id);
      expect(await entryTagNames(), ['B']);
    },
  );

  test('rename, archive and delete refresh entry tags too', () async {
    final actions = container.read(tagActionsProvider);
    final tag = await actions.create('Old');
    await actions.addTag(entryId, tag.id);
    expect(await entryTagNames(), ['Old']);
    await actions.rename(tag.id, 'New');
    expect(await entryTagNames(), ['New']);
    expect(await tagNames(), ['New']);
    await actions.setArchived(tag.id, true);
    expect(
      (await container.read(entryTagsProvider(entryId).future)).single.archived,
      isTrue,
    );
    expect((await container.read(tagsProvider.future)).single.archived, isTrue);
    expect(await actions.delete(tag.id), 1);
    expect(await entryTagNames(), isEmpty);
    expect(await tagNames(), isEmpty);
  });

  test('a failing action rethrows and leaves tagsProvider unchanged', () async {
    final actions = container.read(tagActionsProvider);
    await actions.create('Dup');
    final before = await container.read(tagsProvider.future);
    await expectLater(
      actions.create('dup'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'A tag with this name already exists.',
        ),
      ),
    );
    expect(
      identical(await container.read(tagsProvider.future), before),
      isTrue,
    );
  });

  test('a failing entry action does not re-read entryTagsProvider', () async {
    final actions = container.read(tagActionsProvider);
    final before = await container.read(entryTagsProvider(entryId).future);
    await expectLater(
      actions.addTag(entryId, 'missing'),
      throwsA(isA<StateError>()),
    );
    expect(
      identical(
        await container.read(entryTagsProvider(entryId).future),
        before,
      ),
      isTrue,
    );
  });
}
