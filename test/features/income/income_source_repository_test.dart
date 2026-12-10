import 'package:drift/native.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/features/income/data/income_source_repository.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late SequentialIdGenerator ids;
  late IncomeSourceRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ids = SequentialIdGenerator(prefix: 'src');
    repo = IncomeSourceRepository(db, ids: ids);
  });

  Matcher stateError(String message) =>
      isA<StateError>().having((e) => e.message, 'message', message);

  test('create trims the name and reads back', () async {
    final created = await repo.create(
      name: '  Salary  ',
      type: IncomeSourceType.salary,
    );
    expect(created.id, 'src-1');
    expect(created.name, 'Salary');
    expect(created.archived, isFalse);
    final read = await repo.byId('src-1');
    expect(read!.name, 'Salary');
    expect(read.type, IncomeSourceType.salary);
    expect(await repo.byId('missing'), isNull);
  });

  test('list orders by name, then id', () async {
    await repo.create(name: 'Salary', type: IncomeSourceType.salary);
    await repo.create(name: 'Bonus', type: IncomeSourceType.bonus);
    expect((await repo.list()).map((s) => s.name), ['Bonus', 'Salary']);

    // Names are unique per profile, so the id tie-break never decides here.
    expect((await repo.list()).map((s) => s.id), ['src-2', 'src-1']);
  });

  test('update replaces name and type, keeps archived flag', () async {
    final source = await repo.create(
      name: 'Employer',
      type: IncomeSourceType.salary,
    );
    await repo.setArchived(source.id, true);
    final updated = await repo.update(
      source.id,
      name: ' Employer Ltd ',
      type: IncomeSourceType.business,
    );
    expect(updated.name, 'Employer Ltd');
    expect(updated.type, IncomeSourceType.business);
    expect(updated.archived, isTrue);
    final read = (await repo.byId(source.id))!;
    expect(read.name, 'Employer Ltd');
    expect(read.type, IncomeSourceType.business);
  });

  test('update to its own name is accepted', () async {
    final source = await repo.create(name: 'Rent', type: IncomeSourceType.rent);
    final updated = await repo.update(
      source.id,
      name: 'Rent',
      type: IncomeSourceType.other,
    );
    expect(updated.type, IncomeSourceType.other);
  });

  test('archive and unarchive', () async {
    final source = await repo.create(
      name: 'Bank',
      type: IncomeSourceType.interest,
    );
    await repo.setArchived(source.id, true);
    expect((await repo.byId(source.id))!.archived, isTrue);
    await repo.setArchived(source.id, false);
    expect((await repo.byId(source.id))!.archived, isFalse);
  });

  test('list can leave out archived sources', () async {
    final a = await repo.create(name: 'A', type: IncomeSourceType.other);
    await repo.create(name: 'B', type: IncomeSourceType.other);
    await repo.setArchived(a.id, true);
    expect((await repo.list()).map((s) => s.name), ['A', 'B']);
    expect((await repo.list(includeArchived: false)).map((s) => s.name), ['B']);
  });

  test('duplicate name is refused, also after trimming', () async {
    await repo.create(name: 'Salary', type: IncomeSourceType.salary);
    const message = 'An income source with this name already exists.';
    await expectLater(
      repo.create(name: 'Salary', type: IncomeSourceType.bonus),
      throwsA(stateError(message)),
    );
    await expectLater(
      repo.create(name: ' Salary ', type: IncomeSourceType.bonus),
      throwsA(stateError(message)),
    );
    expect(await repo.list(), hasLength(1));
  });

  test('update onto another name is refused and leaves the row', () async {
    await repo.create(name: 'Salary', type: IncomeSourceType.salary);
    final bonus = await repo.create(
      name: 'Bonus',
      type: IncomeSourceType.bonus,
    );
    await expectLater(
      repo.update(bonus.id, name: ' Salary', type: IncomeSourceType.other),
      throwsA(stateError('An income source with this name already exists.')),
    );
    final read = (await repo.byId(bonus.id))!;
    expect(read.name, 'Bonus');
    expect(read.type, IncomeSourceType.bonus);
  });

  test('blank or too long name is an ArgumentError', () async {
    await expectLater(
      repo.create(name: '   ', type: IncomeSourceType.other),
      throwsArgumentError,
    );
    await expectLater(
      repo.create(name: 'x' * 81, type: IncomeSourceType.other),
      throwsArgumentError,
    );
    expect(await repo.list(), isEmpty);
  });

  test('unknown id raises StateError', () async {
    await expectLater(
      repo.update('nope', name: 'X', type: IncomeSourceType.other),
      throwsA(stateError('Income source nope not found.')),
    );
    await expectLater(
      repo.setArchived('nope', true),
      throwsA(stateError('Income source nope not found.')),
    );
  });
}
