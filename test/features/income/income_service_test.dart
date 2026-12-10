import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/income/domain/salary_detection.dart';
import 'package:expense_manager/features/income/services/income_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late IncomeService service;
  late RuleRepository rules;
  late RecurringRepository schedules;
  late SettingsRepository settings;

  late Account bank;
  late Category salaryCategory;
  late Category foodCategory;
  late List<String> entryIds;

  const payeeKey = 'neft acme technologies';
  const pay = Money(8500000);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(
      DateTime.utc(2026, 11, 17, 9),
      today: LocalDate(2026, 11, 17),
    );
    ids = SequentialIdGenerator();
    service = IncomeService(db, clock: clock, ids: ids);
    rules = RuleRepository(db, clock: clock, ids: ids);
    schedules = RecurringRepository(db, clock: clock, ids: ids);
    settings = SettingsRepository(db);
    final personal = PersonalRepository(database: db, clock: clock, ids: ids);
    final categories = CategoryRepository(database: db, clock: clock, ids: ids);
    final writer = ImportedLedgerWriter(db, clock: clock, ids: ids);

    bank = await personal.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 1, 1),
    );
    await (db.update(db.accounts)..where((t) => t.id.equals(bank.id))).write(
      const AccountsCompanion(tracking: Value('statement')),
    );
    salaryCategory = await categories.createCategory(
      'Salary',
      type: CategoryType.income,
    );
    foodCategory = await categories.createCategory(
      'Food',
      type: CategoryType.expense,
    );

    final batchId = ids.newId();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: batchId,
            accountId: bank.id,
            fileHash: 'hash-$batchId',
            createdAt: clock.nowUtc().toIso8601String(),
          ),
        );
    entryIds = [
      for (final date in [
        LocalDate(2026, 8, 1),
        LocalDate(2026, 9, 30),
        LocalDate(2026, 10, 31),
      ])
        (await writer.insertImported(
          batchId: batchId,
          accountId: bank.id,
          date: date,
          amount: pay,
          direction: EntryDirection.credit,
          narration: 'NEFT ACME TECHNOLOGIES',
        )).id,
    ];
    await (db.update(
      db.importBatches,
    )..where((t) => t.id.equals(batchId))).write(
      ImportBatchesCompanion(
        status: const Value('committed'),
        reconcileStatus: const Value('reconciled'),
        committedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
  });

  Future<List<LedgerRow>> ledger() => (db.select(
    db.ledgerEntries,
  )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

  Future<int> count(String table) async {
    final row = await db
        .customSelect('SELECT COUNT(*) AS n FROM $table')
        .getSingle();
    return row.read<int>('n');
  }

  Future<SalarySuggestion> onlySuggestion() async =>
      (await service.salarySuggestions()).single;

  /// Nothing but the seeded ledger exists: no source, rule or schedule.
  Future<void> expectNothingWritten(List<LedgerRow> before) async {
    expect(await count('income_sources'), 0);
    expect(await count('rules'), 0);
    expect(await count('recurring_schedules'), 0);
    expect(await count('schedule_changes'), 0);
    expect(await ledger(), before);
  }

  test('three monthly credits from one payer give one suggestion', () async {
    final suggestions = await service.salarySuggestions();
    expect(suggestions, hasLength(1));
    final s = suggestions.single;
    expect(s.payeeKey, payeeKey);
    expect(s.accountId, bank.id);
    expect(s.months, [
      YearMonth(2026, 8),
      YearMonth(2026, 9),
      YearMonth(2026, 10),
    ]);
    expect(s.entryIds, entryIds);
    expect(s.latestAmount, pay);
    // 30th, 31st and 1st: the early pay day anchors the schedule (D-049(d)).
    expect(s.dayOfMonth, 30);
  });

  test('accepting as salary creates source, rule, schedule and classifies '
      'the entries', () async {
    final accepted = await service.acceptSalary(
      await onlySuggestion(),
      sourceName: 'Acme',
      scheduleType: ScheduleType.salary,
      categoryId: salaryCategory.id,
    );

    expect(accepted.source.type, IncomeSourceType.salary);
    expect(accepted.source.name, 'Acme');
    expect(accepted.entriesClassified, 3);

    final rule = (await rules.byId(accepted.rule.id))!;
    expect(rule.source, RuleSource.manual);
    expect(rule.name, 'Acme');
    expect(rule.conditions, [
      PayeeEquals(payeeKey),
      const DirectionIs(EntryDirection.credit),
    ]);
    expect(rule.actions.kind, TransactionKind.income);
    expect(rule.actions.categoryId, salaryCategory.id);
    expect(rule.actions.incomeSourceId, accepted.source.id);

    for (final row in await ledger()) {
      expect(row.kind, TransactionKind.income.name);
      expect(row.incomeSourceId, accepted.source.id);
      expect(row.categoryId, salaryCategory.id);
      expect(row.ruleId, rule.id);
      expect(row.reviewed, isFalse);
    }

    final schedule = (await schedules.schedules()).single;
    expect(schedule.id, accepted.schedule!.id);
    expect(schedule.type, ScheduleType.salary);
    expect(schedule.name, 'Acme');
    expect(schedule.matchKey, payeeKey);
    expect(schedule.dayOfMonth, 30);
    expect(schedule.accountId, bank.id);
    expect(schedule.incomeSourceId, accepted.source.id);
    expect(schedule.categoryId, salaryCategory.id);
    expect(schedule.startMonth, YearMonth(2026, 8));
    expect(schedule.amountFor(YearMonth(2026, 8)), pay);

    expect(await service.salarySuggestions(), isEmpty);
  });

  test('accepting as income gives an "other" source and an income '
      'schedule', () async {
    final accepted = await service.acceptSalary(
      await onlySuggestion(),
      sourceName: 'Loan interest',
      scheduleType: ScheduleType.income,
      categoryId: salaryCategory.id,
    );
    expect(accepted.source.type, IncomeSourceType.other);
    expect(accepted.schedule!.type, ScheduleType.income);
    expect((await schedules.schedules()).single.type, ScheduleType.income);
  });

  test('a schedule type other than salary or income is refused', () async {
    final before = await ledger();
    await expectLater(
      service.acceptSalary(
        await onlySuggestion(),
        sourceName: 'Acme',
        scheduleType: ScheduleType.rent,
        categoryId: salaryCategory.id,
      ),
      throwsArgumentError,
    );
    await expectNothingWritten(before);
  });

  test('createSchedule false creates no schedule', () async {
    final accepted = await service.acceptSalary(
      await onlySuggestion(),
      sourceName: 'Acme',
      scheduleType: ScheduleType.salary,
      categoryId: salaryCategory.id,
      createSchedule: false,
    );
    expect(accepted.schedule, isNull);
    expect(accepted.entriesClassified, 3);
    expect(await count('income_sources'), 1);
    expect(await count('rules'), 1);
    expect(await count('recurring_schedules'), 0);
  });

  test('an expense category is refused and nothing is written', () async {
    final before = await ledger();
    await expectLater(
      service.acceptSalary(
        await onlySuggestion(),
        sourceName: 'Acme',
        scheduleType: ScheduleType.salary,
        categoryId: foodCategory.id,
      ),
      throwsArgumentError,
    );
    await expectNothingWritten(before);
    for (final row in before) {
      expect(row.kind, TransactionKind.unclassified.name);
    }
  });

  test('an existing manual rule for the payer is refused and nothing is '
      'written', () async {
    final existing = await rules.create(
      name: 'Old rule',
      source: RuleSource.manual,
      conditions: [
        PayeeEquals(payeeKey),
        const DirectionIs(EntryDirection.credit),
      ],
      actions: RuleActions(
        kind: TransactionKind.income,
        categoryId: salaryCategory.id,
      ),
    );
    final before = await ledger();
    await expectLater(
      service.acceptSalary(
        await onlySuggestion(),
        sourceName: 'Acme',
        scheduleType: ScheduleType.salary,
        categoryId: salaryCategory.id,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'A rule for this payer already exists.',
        ),
      ),
    );
    expect(await count('income_sources'), 0);
    expect((await rules.all()).map((r) => r.id), [existing.id]);
    expect(await count('recurring_schedules'), 0);
    expect(await ledger(), before);
  });

  test('a declined payer is not suggested again; declining twice keeps one '
      'copy, sorted', () async {
    await service.declineSalary(payeeKey);
    expect(await service.salarySuggestions(), isEmpty);
    await service.declineSalary(payeeKey);
    await service.declineSalary('aaa payer');
    expect(await settings.read(salaryDeclinedPayeesKey), [
      'aaa payer',
      payeeKey,
    ]);
    expect(await service.salarySuggestions(), isEmpty);
  });

  test('an unreadable declined-payees setting is an error', () async {
    await settings.write(salaryDeclinedPayeesKey, {'x': 1});
    await expectLater(
      service.salarySuggestions(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Setting salaryDeclinedPayees is unreadable.',
        ),
      ),
    );
    await settings.write(salaryDeclinedPayeesKey, ['a', 1]);
    await expectLater(service.salarySuggestions(), throwsStateError);
    await expectLater(service.declineSalary(payeeKey), throwsStateError);
    expect(await settings.read(salaryDeclinedPayeesKey), ['a', 1]);
  });
}
