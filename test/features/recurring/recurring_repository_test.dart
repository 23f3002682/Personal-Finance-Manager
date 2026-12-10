import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late RecurringRepository repo;

  final apr = YearMonth(2026, 4);
  final mar = YearMonth(2026, 3);
  final may = YearMonth(2026, 5);
  final jun = YearMonth(2026, 6);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2026, 4, 1, 10, 30));
    ids = SequentialIdGenerator(prefix: 'sch');
    repo = RecurringRepository(db, clock: clock, ids: ids);
    await seedRecurringFixtures(db);
  });

  Future<int> count(String table) async => (await db
      .customSelect('SELECT count(*) AS c FROM $table')
      .getSingle()
      .then((r) => r.read<int>('c')));

  Future<RecurringSchedule> subscription({
    String name = 'Streaming',
    int day = 5,
    YearMonth? end,
    int paise = 19900,
    YearMonth? start,
  }) => repo.create(
    name: name,
    type: ScheduleType.subscription,
    dayOfMonth: day,
    accountId: 'acc-bank',
    categoryId: 'cat-exp',
    startMonth: start ?? mar,
    endMonth: end,
    amount: Money(paise),
  );

  Future<void> skipRow(String scheduleId, YearMonth month) => db
      .into(db.expectedEntries)
      .insert(
        ExpectedEntriesCompanion.insert(
          id: 'out-$scheduleId-$month',
          scheduleId: scheduleId,
          month: month.toString(),
          status: 'skipped',
          createdAt: '2026-04-01T00:00:00.000Z',
        ),
      );

  group('create', () {
    test('stores every schedule type with valid references', () async {
      final cases = <ScheduleType, Future<RecurringSchedule> Function()>{
        ScheduleType.sip: () => repo.create(
          name: 'SIP',
          type: ScheduleType.sip,
          dayOfMonth: 7,
          accountId: 'acc-bank',
          startMonth: mar,
          amount: Money(500000),
        ),
        ScheduleType.salary: () => repo.create(
          name: 'Pay',
          type: ScheduleType.salary,
          dayOfMonth: 1,
          accountId: 'acc-bank',
          categoryId: 'cat-inc',
          incomeSourceId: 'src-job',
          matchKey: '  Acme Pay ',
          startMonth: mar,
          amount: Money(9000000),
        ),
        ScheduleType.income: () => repo.create(
          name: 'Interest',
          type: ScheduleType.income,
          dayOfMonth: 15,
          accountId: 'acc-card',
          matchKey: 'interest',
          startMonth: mar,
          amount: Money(1200),
        ),
        ScheduleType.emi: () => repo.create(
          name: 'Car loan',
          type: ScheduleType.emi,
          dayOfMonth: 10,
          accountId: 'acc-cash',
          counterAccountId: 'acc-loan',
          startMonth: mar,
          endMonth: YearMonth(2027, 3),
          amount: Money(1500000),
        ),
        ScheduleType.rent: () => repo.create(
          name: 'Rent',
          type: ScheduleType.rent,
          dayOfMonth: 3,
          accountId: 'acc-wallet',
          categoryId: 'cat-exp',
          startMonth: mar,
          amount: Money(2500000),
        ),
        ScheduleType.insurance: () => repo.create(
          name: 'Cover',
          type: ScheduleType.insurance,
          dayOfMonth: 20,
          accountId: 'acc-bank',
          startMonth: mar,
          amount: Money(80000),
        ),
        ScheduleType.subscription: () => subscription(),
        ScheduleType.other: () => repo.create(
          name: 'Misc',
          type: ScheduleType.other,
          dayOfMonth: 28,
          accountId: 'acc-bank',
          categoryId: 'cat-exp',
          startMonth: mar,
          amount: Money(100),
        ),
      };
      expect(cases.keys.toSet(), ScheduleType.values.toSet());
      for (final entry in cases.entries) {
        final created = await entry.value();
        final read = await repo.byId(created.id);
        expect(read, isNotNull, reason: entry.key.name);
        expect(read!.type, entry.key);
        expect(read.name, created.name);
        expect(read.startMonth, mar);
        expect(read.active, isTrue);
        expect(read.changes.single.effectiveMonth, mar);
        expect(read.amountFor(mar), created.amountFor(mar));
      }
      expect(await count('recurring_schedules'), 8);
      expect(await count('schedule_changes'), 8);
    });

    test('stores normalised match key, tolerance, months and times', () async {
      final salary = await repo.create(
        name: 'Pay',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        matchKey: '  Acme Pay ',
        startMonth: mar,
        endMonth: jun,
        amount: Money(9000000),
      );
      final sub = await subscription();
      final row = await (db.select(
        db.recurringSchedules,
      )..where((t) => t.id.equals(salary.id))).getSingle();
      expect(row.matchKey, 'acme pay');
      expect(row.amountToleranceBp, 0);
      expect(row.startMonth, '2026-03');
      expect(row.endMonth, '2026-06');
      expect(row.createdAt, '2026-04-01T10:30:00.000Z');
      expect(row.updatedAt, '2026-04-01T10:30:00.000Z');
      expect((await repo.byId(sub.id))!.amountToleranceBp, 1500);
      final change = await db.select(db.scheduleChanges).get();
      expect(
        change.map((c) => (c.scheduleId, c.effectiveMonth, c.amountPaise)),
        containsAll([
          (salary.id, '2026-03', 9000000),
          (sub.id, '2026-03', 19900),
        ]),
      );
      expect(await count('change_logs'), 0);
    });

    test('passes domain errors through and writes nothing', () async {
      await expectLater(
        repo.create(
          name: '  ',
          type: ScheduleType.other,
          dayOfMonth: 1,
          accountId: 'acc-bank',
          startMonth: mar,
          amount: Money(100),
        ),
        throwsArgumentError,
      );
      await expectLater(
        repo.create(
          name: 'Zero',
          type: ScheduleType.other,
          dayOfMonth: 1,
          accountId: 'acc-bank',
          startMonth: mar,
          amount: Money(0),
        ),
        throwsArgumentError,
      );
      expect(await count('recurring_schedules'), 0);
      expect(await count('schedule_changes'), 0);
    });

    final refusals = <String, Future<Object?> Function(RecurringRepository)>{
      'archived account': (r) => r.create(
        name: 'X',
        type: ScheduleType.other,
        dayOfMonth: 1,
        accountId: 'acc-old',
        startMonth: mar,
        amount: Money(100),
      ),
      'loan account': (r) => r.create(
        name: 'X',
        type: ScheduleType.other,
        dayOfMonth: 1,
        accountId: 'acc-loan',
        startMonth: mar,
        amount: Money(100),
      ),
      'missing account': (r) => r.create(
        name: 'X',
        type: ScheduleType.other,
        dayOfMonth: 1,
        accountId: 'absent',
        startMonth: mar,
        amount: Money(100),
      ),
      'credit-card account for sip': (r) => r.create(
        name: 'X',
        type: ScheduleType.sip,
        dayOfMonth: 1,
        accountId: 'acc-card',
        startMonth: mar,
        amount: Money(100),
      ),
      'credit-card account for emi': (r) => r.create(
        name: 'X',
        type: ScheduleType.emi,
        dayOfMonth: 1,
        accountId: 'acc-card',
        counterAccountId: 'acc-loan',
        startMonth: mar,
        amount: Money(100),
      ),
      'emi counter that is not a loan': (r) => r.create(
        name: 'X',
        type: ScheduleType.emi,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        counterAccountId: 'acc-cash',
        startMonth: mar,
        amount: Money(100),
      ),
      'emi with an archived loan': (r) => r.create(
        name: 'X',
        type: ScheduleType.emi,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        counterAccountId: 'acc-old-loan',
        startMonth: mar,
        amount: Money(100),
      ),
      'emi with a missing counter account': (r) => r.create(
        name: 'X',
        type: ScheduleType.emi,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        counterAccountId: 'absent',
        startMonth: mar,
        amount: Money(100),
      ),
      'emi without a counter account': (r) => r.create(
        name: 'X',
        type: ScheduleType.emi,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        startMonth: mar,
        amount: Money(100),
      ),
      'category on sip': (r) => r.create(
        name: 'X',
        type: ScheduleType.sip,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        categoryId: 'cat-exp',
        startMonth: mar,
        amount: Money(100),
      ),
      'category on emi': (r) => r.create(
        name: 'X',
        type: ScheduleType.emi,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        counterAccountId: 'acc-loan',
        categoryId: 'cat-exp',
        startMonth: mar,
        amount: Money(100),
      ),
      'expense category on salary': (r) => r.create(
        name: 'X',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        categoryId: 'cat-exp',
        matchKey: 'acme',
        startMonth: mar,
        amount: Money(100),
      ),
      'income category on rent': (r) => r.create(
        name: 'X',
        type: ScheduleType.rent,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        categoryId: 'cat-inc',
        startMonth: mar,
        amount: Money(100),
      ),
      'archived category': (r) => r.create(
        name: 'X',
        type: ScheduleType.rent,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        categoryId: 'cat-gone',
        startMonth: mar,
        amount: Money(100),
      ),
      'missing category': (r) => r.create(
        name: 'X',
        type: ScheduleType.rent,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        categoryId: 'absent',
        startMonth: mar,
        amount: Money(100),
      ),
      'archived income source': (r) => r.create(
        name: 'X',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        incomeSourceId: 'src-gone',
        matchKey: 'acme',
        startMonth: mar,
        amount: Money(100),
      ),
      'missing income source': (r) => r.create(
        name: 'X',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        incomeSourceId: 'absent',
        matchKey: 'acme',
        startMonth: mar,
        amount: Money(100),
      ),
    };
    for (final refusal in refusals.entries) {
      test('refuses ${refusal.key} and writes nothing', () async {
        await expectLater(refusal.value(repo), throwsArgumentError);
        expect(await count('recurring_schedules'), 0);
        expect(await count('schedule_changes'), 0);
      });
    }

    test('refusal messages carry no names', () async {
      await expectLater(
        repo.create(
          name: 'Private Landlord',
          type: ScheduleType.rent,
          dayOfMonth: 1,
          accountId: 'acc-old',
          startMonth: mar,
          amount: Money(100),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'message',
            allOf(isNot(contains('Private Landlord')), isNot(contains('Old'))),
          ),
        ),
      );
    });

    test('day 31 is stored and clamps in short months', () async {
      final s = await subscription(day: 31);
      final read = (await repo.byId(s.id))!;
      expect(read.dayOfMonth, 31);
      expect(read.expectedDate(YearMonth(2027, 2)), LocalDate(2027, 2, 28));
      expect(read.expectedDate(YearMonth(2028, 2)), LocalDate(2028, 2, 29));
      expect(read.expectedDate(YearMonth(2026, 4)), LocalDate(2026, 4, 30));
    });
  });

  group('reading', () {
    test(
      'schedules are ordered by name then id; byId misses are null',
      () async {
        await subscription(name: 'Beta');
        await subscription(name: 'Alpha');
        await subscription(name: 'Beta');
        final all = await repo.schedules();
        expect(all.map((s) => s.name), ['Alpha', 'Beta', 'Beta']);
        expect(all[1].id.compareTo(all[2].id), lessThan(0));
        expect(await repo.byId('absent'), isNull);
      },
    );

    test('schedules carry the full amount history', () async {
      final s = await subscription();
      await repo.setAmountFrom(s.id, may, Money(25000));
      final read = (await repo.schedules()).single;
      expect(read.changes.map((c) => c.effectiveMonth), [mar, may]);
    });

    test('a row that cannot be built is unreadable', () async {
      final s = await subscription();
      await db.customStatement(
        "DELETE FROM schedule_changes WHERE schedule_id = '${s.id}'",
      );
      await expectLater(
        repo.byId(s.id),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Schedule ${s.id} is unreadable.',
          ),
        ),
      );
      await expectLater(repo.schedules(), throwsStateError);
    });
  });

  group('amounts', () {
    test('setAmountFrom changes the amount from that month on', () async {
      final s = await subscription(paise: 19900);
      await repo.setAmountFrom(s.id, apr, Money(24900));
      final read = (await repo.byId(s.id))!;
      expect(read.amountFor(mar), Money(19900));
      expect(read.amountFor(apr), Money(24900));
      expect(read.amountFor(YearMonth(2026, 9)), Money(24900));
      expect(read.changes, hasLength(2));
    });

    test('setAmountFrom replaces a change and the start amount', () async {
      final s = await subscription(paise: 19900);
      await repo.setAmountFrom(s.id, apr, Money(24900));
      await repo.setAmountFrom(s.id, apr, Money(30000));
      await repo.setAmountFrom(s.id, mar, Money(20000));
      final read = (await repo.byId(s.id))!;
      expect(read.changes, hasLength(2));
      expect(read.amountFor(mar), Money(20000));
      expect(read.amountFor(apr), Money(30000));
    });

    test('setAmountFrom touches updated_at', () async {
      final s = await subscription();
      clock.set(DateTime.utc(2026, 5, 2, 8));
      await repo.setAmountFrom(s.id, apr, Money(24900));
      final row = await (db.select(
        db.recurringSchedules,
      )..where((t) => t.id.equals(s.id))).getSingle();
      expect(row.updatedAt, '2026-05-02T08:00:00.000Z');
      expect(row.createdAt, '2026-04-01T10:30:00.000Z');
    });

    test('setAmountFrom refuses months outside start..end', () async {
      final s = await subscription(start: mar, end: jun);
      await expectLater(
        repo.setAmountFrom(s.id, YearMonth(2026, 2), Money(100)),
        throwsArgumentError,
      );
      await expectLater(
        repo.setAmountFrom(s.id, YearMonth(2026, 7), Money(100)),
        throwsArgumentError,
      );
      await expectLater(
        repo.setAmountFrom(s.id, apr, Money(0)),
        throwsArgumentError,
      );
      expect(await count('schedule_changes'), 1);
    });

    test('removeAmountChange removes a later change only', () async {
      final s = await subscription(paise: 19900);
      await repo.setAmountFrom(s.id, apr, Money(24900));
      await expectLater(
        repo.removeAmountChange(s.id, mar),
        throwsArgumentError,
      );
      await expectLater(repo.removeAmountChange(s.id, may), throwsStateError);
      await expectLater(
        repo.removeAmountChange(s.id, YearMonth(2026, 2)),
        throwsStateError,
      );
      await repo.removeAmountChange(s.id, apr);
      final read = (await repo.byId(s.id))!;
      expect(read.changes, hasLength(1));
      expect(read.amountFor(apr), Money(19900));
    });
  });

  group('update', () {
    test('edits the allowed fields and keeps the fixed ones', () async {
      final s = await subscription();
      clock.set(DateTime.utc(2026, 6, 1, 9));
      final updated = await repo.update(
        s.id,
        name: 'Streaming plus',
        dayOfMonth: 9,
        categoryId: 'cat-exp2',
        matchKey: ' Netflix ',
        amountToleranceBp: 500,
        endMonth: YearMonth(2026, 12),
        active: true,
      );
      final read = (await repo.byId(s.id))!;
      expect(read.name, 'Streaming plus');
      expect(read.dayOfMonth, 9);
      expect(read.categoryId, 'cat-exp2');
      expect(read.matchKey, 'netflix');
      expect(read.amountToleranceBp, 500);
      expect(read.endMonth, YearMonth(2026, 12));
      expect(read.type, ScheduleType.subscription);
      expect(read.accountId, 'acc-bank');
      expect(read.startMonth, mar);
      expect(updated.name, read.name);
      final row = await (db.select(
        db.recurringSchedules,
      )..where((t) => t.id.equals(s.id))).getSingle();
      expect(row.updatedAt, '2026-06-01T09:00:00.000Z');
      expect(await count('change_logs'), 0);
    });

    test(
      'an end month before a stored outcome fails and changes nothing',
      () async {
        final s = await subscription();
        await skipRow(s.id, jun);
        await expectLater(
          repo.update(
            s.id,
            name: 'Renamed',
            dayOfMonth: 5,
            categoryId: 'cat-exp',
            amountToleranceBp: 1500,
            endMonth: may,
            active: true,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Outcomes exist after the new end month.',
            ),
          ),
        );
        final read = (await repo.byId(s.id))!;
        expect(read.name, 'Streaming');
        expect(read.endMonth, isNull);
        // The month itself may be the end month.
        await repo.update(
          s.id,
          name: 'Streaming',
          dayOfMonth: 5,
          categoryId: 'cat-exp',
          amountToleranceBp: 1500,
          endMonth: jun,
          active: true,
        );
        expect((await repo.byId(s.id))!.endMonth, jun);
      },
    );

    test('an end month before a later amount change is refused', () async {
      final s = await subscription();
      await repo.setAmountFrom(s.id, may, Money(30000));
      await expectLater(
        repo.update(
          s.id,
          name: 'Streaming',
          dayOfMonth: 5,
          categoryId: 'cat-exp',
          amountToleranceBp: 1500,
          endMonth: apr,
          active: true,
        ),
        throwsArgumentError,
      );
      expect((await repo.byId(s.id))!.endMonth, isNull);
    });

    test('pausing keeps every outcome', () async {
      final s = await subscription();
      await skipRow(s.id, apr);
      await repo.update(
        s.id,
        name: 'Streaming',
        dayOfMonth: 5,
        categoryId: 'cat-exp',
        amountToleranceBp: 1500,
        active: false,
      );
      expect((await repo.byId(s.id))!.active, isFalse);
      expect(await count('expected_entries'), 1);
    });

    test(
      'a schedule whose category was archived later can be renamed',
      () async {
        final s = await subscription();
        await (db.update(db.categories)..where((t) => t.id.equals('cat-exp')))
            .write(const CategoriesCompanion(archived: Value(true)));
        await repo.update(
          s.id,
          name: 'Renamed',
          dayOfMonth: 5,
          categoryId: 'cat-exp',
          amountToleranceBp: 1500,
          endMonth: jun,
          active: true,
        );
        final read = (await repo.byId(s.id))!;
        expect(read.name, 'Renamed');
        expect(read.categoryId, 'cat-exp');
        // Moving to an archived category is refused.
        await expectLater(
          repo.update(
            s.id,
            name: 'Renamed',
            dayOfMonth: 5,
            categoryId: 'cat-gone',
            amountToleranceBp: 1500,
            active: true,
          ),
          throwsArgumentError,
        );
      },
    );

    test('a changed category or source is checked again', () async {
      final s = await subscription();
      await expectLater(
        repo.update(
          s.id,
          name: 'Streaming',
          dayOfMonth: 5,
          categoryId: 'cat-inc',
          amountToleranceBp: 1500,
          active: true,
        ),
        throwsArgumentError,
      );
      await expectLater(
        repo.update(
          s.id,
          name: 'Streaming',
          dayOfMonth: 5,
          categoryId: 'cat-exp',
          incomeSourceId: 'src-job',
          amountToleranceBp: 1500,
          active: true,
        ),
        throwsArgumentError,
      );
      final pay = await repo.create(
        name: 'Pay',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        matchKey: 'acme',
        startMonth: mar,
        amount: Money(100),
      );
      await expectLater(
        repo.update(
          pay.id,
          name: 'Pay',
          dayOfMonth: 1,
          incomeSourceId: 'src-gone',
          matchKey: 'acme',
          amountToleranceBp: 0,
          active: true,
        ),
        throwsArgumentError,
      );
      await repo.update(
        pay.id,
        name: 'Pay',
        dayOfMonth: 1,
        incomeSourceId: 'src-job',
        matchKey: 'acme',
        amountToleranceBp: 0,
        active: true,
      );
      expect((await repo.byId(pay.id))!.incomeSourceId, 'src-job');
    });

    test('domain errors pass through', () async {
      final pay = await repo.create(
        name: 'Pay',
        type: ScheduleType.salary,
        dayOfMonth: 1,
        accountId: 'acc-bank',
        matchKey: 'acme',
        startMonth: mar,
        amount: Money(100),
      );
      await expectLater(
        repo.update(
          pay.id,
          name: 'Pay',
          dayOfMonth: 1,
          amountToleranceBp: 0,
          active: true,
        ),
        throwsArgumentError,
      );
      await expectLater(
        repo.update(
          pay.id,
          name: 'Pay',
          dayOfMonth: 32,
          matchKey: 'acme',
          amountToleranceBp: 0,
          active: true,
        ),
        throwsArgumentError,
      );
      expect((await repo.byId(pay.id))!.dayOfMonth, 1);
    });
  });

  group('skip, unskip, unmatch', () {
    test('skip then unskip', () async {
      final s = await subscription();
      clock.set(DateTime.utc(2026, 4, 9, 7));
      await repo.skip(s.id, apr);
      final row = await db.select(db.expectedEntries).getSingle();
      expect(row.scheduleId, s.id);
      expect(row.month, '2026-04');
      expect(row.status, 'skipped');
      expect(row.ledgerEntryId, isNull);
      expect(row.createdAt, '2026-04-09T07:00:00.000Z');
      await repo.unskip(s.id, apr);
      expect(await count('expected_entries'), 0);
      await expectLater(repo.unskip(s.id, apr), throwsStateError);
    });

    test('skip twice fails', () async {
      final s = await subscription();
      await repo.skip(s.id, apr);
      await expectLater(
        repo.skip(s.id, apr),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'This month already has an outcome.',
          ),
        ),
      );
      expect(await count('expected_entries'), 1);
    });

    test('skip outside the covered months or when paused fails', () async {
      final s = await subscription(start: mar, end: jun);
      await expectLater(
        repo.skip(s.id, YearMonth(2026, 2)),
        throwsArgumentError,
      );
      await expectLater(
        repo.skip(s.id, YearMonth(2026, 7)),
        throwsArgumentError,
      );
      await repo.update(
        s.id,
        name: 'Streaming',
        dayOfMonth: 5,
        categoryId: 'cat-exp',
        amountToleranceBp: 1500,
        endMonth: jun,
        active: false,
      );
      await expectLater(repo.skip(s.id, apr), throwsArgumentError);
      expect(await count('expected_entries'), 0);
    });

    test('a matched month cannot be skipped or unskipped', () async {
      final s = await subscription();
      await insertMatched(db, s.id, apr, 'e1', 19900);
      await expectLater(repo.skip(s.id, apr), throwsStateError);
      await expectLater(repo.unskip(s.id, apr), throwsStateError);
      expect(await count('expected_entries'), 1);
    });

    test('unmatch deletes the row and leaves the entry unchanged', () async {
      final s = await subscription();
      await insertMatched(db, s.id, apr, 'e1', 19900);
      final before = await (db.select(
        db.ledgerEntries,
      )..where((t) => t.id.equals('e1'))).getSingle();
      await repo.unmatch(s.id, apr);
      expect(await count('expected_entries'), 0);
      final after = await (db.select(
        db.ledgerEntries,
      )..where((t) => t.id.equals('e1'))).getSingle();
      expect(after, before);
      await expectLater(repo.unmatch(s.id, apr), throwsStateError);
    });

    test('unmatch of a skipped month fails', () async {
      final s = await subscription();
      await repo.skip(s.id, apr);
      await expectLater(repo.unmatch(s.id, apr), throwsStateError);
      expect(await count('expected_entries'), 1);
    });

    test('an unknown schedule id fails everywhere', () async {
      Matcher notFound() => isA<StateError>().having(
        (e) => e.message,
        'message',
        'Schedule absent not found.',
      );
      await expectLater(
        repo.update(
          'absent',
          name: 'X',
          dayOfMonth: 1,
          amountToleranceBp: 0,
          active: true,
        ),
        throwsA(notFound()),
      );
      await expectLater(
        repo.setAmountFrom('absent', apr, Money(100)),
        throwsA(notFound()),
      );
      await expectLater(
        repo.removeAmountChange('absent', apr),
        throwsA(notFound()),
      );
      await expectLater(repo.skip('absent', apr), throwsA(notFound()));
      await expectLater(repo.unskip('absent', apr), throwsA(notFound()));
      await expectLater(repo.unmatch('absent', apr), throwsA(notFound()));
    });
  });

  group('recordMatch', () {
    Future<void> entry(
      String id, {
      String account = 'acc-bank',
      String direction = 'debit',
      String source = 'import',
    }) async {
      if (source != 'manual') await ensureBatch(db);
      await db
          .into(db.ledgerEntries)
          .insert(
            LedgerEntriesCompanion.insert(
              id: id,
              accountId: account,
              date: '2026-04-05',
              amountPaise: 19900,
              direction: direction,
              kind: 'unclassified',
              importBatchId: Value(source == 'manual' ? null : 'batch-1'),
              source: Value(source),
              createdAt: '2026-04-01T00:00:00.000Z',
              updatedAt: '2026-04-01T00:00:00.000Z',
            ),
          );
    }

    Matcher argument(String message) => throwsA(
      isA<ArgumentError>().having((e) => e.message, 'message', message),
    );
    Matcher state(String message) =>
        throwsA(isA<StateError>().having((e) => e.message, 'message', message));

    test('inserts a matched outcome with the time of matching', () async {
      final s = await subscription();
      await entry('e1');
      clock.set(DateTime.utc(2026, 4, 9, 7));
      await repo.recordMatch(s.id, apr, 'e1');
      final row = await db.select(db.expectedEntries).getSingle();
      expect(row.scheduleId, s.id);
      expect(row.month, '2026-04');
      expect(row.status, 'matched');
      expect(row.ledgerEntryId, 'e1');
      expect(row.createdAt, '2026-04-09T07:00:00.000Z');
      final outcome = (await repo.outcomes(from: apr, to: apr)).single;
      expect(outcome.matchedAmount, Money(19900));
    });

    test('a manual entry can be matched', () async {
      final s = await subscription();
      await entry('m1', source: 'manual');
      await repo.recordMatch(s.id, apr, 'm1');
      expect(await count('expected_entries'), 1);
    });

    test('refuses an uncovered month', () async {
      final s = await subscription(start: mar, end: apr);
      await entry('e1');
      await expectLater(
        repo.recordMatch(s.id, YearMonth(2026, 2), 'e1'),
        throwsArgumentError,
      );
      await expectLater(repo.recordMatch(s.id, may, 'e1'), throwsArgumentError);
      expect(await count('expected_entries'), 0);
    });

    test('refuses a month that already has an outcome', () async {
      final s = await subscription();
      await entry('e1');
      await repo.skip(s.id, apr);
      await expectLater(
        repo.recordMatch(s.id, apr, 'e1'),
        state('This month already has an outcome.'),
      );
      expect(await count('expected_entries'), 1);
    });

    test('refuses an entry that does not fit the schedule', () async {
      final s = await subscription();
      await entry('cash', account: 'acc-cash');
      await entry('credit', direction: 'credit');
      await entry('derived', source: 'derived');
      for (final id in ['cash', 'credit', 'derived', 'absent']) {
        await expectLater(
          repo.recordMatch(s.id, apr, id),
          argument('Entry does not fit this schedule.'),
          reason: id,
        );
      }
      expect(await count('expected_entries'), 0);
    });

    test('refuses an entry already matched to another schedule', () async {
      final first = await subscription(name: 'First');
      final second = await subscription(name: 'Second');
      await entry('e1');
      await repo.recordMatch(first.id, apr, 'e1');
      await expectLater(
        repo.recordMatch(second.id, apr, 'e1'),
        state('Entry is already matched to a schedule.'),
      );
      await expectLater(
        repo.recordMatch(first.id, may, 'e1'),
        state('Entry is already matched to a schedule.'),
      );
      expect(await count('expected_entries'), 1);
    });

    test('a paused schedule can match a covered past month', () async {
      final s = await subscription(start: mar);
      await repo.update(
        s.id,
        name: 'Streaming',
        dayOfMonth: 5,
        categoryId: 'cat-exp',
        amountToleranceBp: 1500,
        active: false,
      );
      await entry('e1');
      await repo.recordMatch(s.id, apr, 'e1');
      final row = await db.select(db.expectedEntries).getSingle();
      expect(row.ledgerEntryId, 'e1');
    });

    test('refuses an unknown schedule', () async {
      await entry('e1');
      await expectLater(
        repo.recordMatch('absent', apr, 'e1'),
        state('Schedule absent not found.'),
      );
    });
  });

  group('outcomes', () {
    test(
      'returns only the range, with ledger amounts on matched rows',
      () async {
        final s = await subscription();
        await skipRow(s.id, mar);
        await insertMatched(db, s.id, apr, 'e1', 21000);
        await skipRow(s.id, may);
        await skipRow(s.id, jun);
        final result = await repo.outcomes(from: apr, to: may);
        expect(result.map((o) => o.month), [apr, may]);
        expect(result[0].scheduleId, s.id);
        expect(result[0].ledgerEntryId, 'e1');
        expect(result[0].matchedAmount, Money(21000));
        expect(result[1].ledgerEntryId, isNull);
        expect(result[1].matchedAmount, isNull);
        expect(await repo.outcomes(from: apr, to: apr), hasLength(1));
        expect(
          await repo.outcomes(from: YearMonth(2030, 1), to: YearMonth(2030, 2)),
          isEmpty,
        );
      },
    );

    test('refuses a reversed or over-long range', () async {
      await expectLater(repo.outcomes(from: may, to: apr), throwsArgumentError);
      await expectLater(
        repo.outcomes(from: apr, to: apr.addMonths(120)),
        throwsArgumentError,
      );
      await repo.outcomes(from: apr, to: apr.addMonths(119));
    });
  });

  group('holding (TASK-087)', () {
    setUp(() async {
      await db.customStatement(
        "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
      );
      await db.customStatement(
        'INSERT INTO instrument_categories (id, name, asset_class) '
        "VALUES ('icat', 'Funds', 'equity')",
      );
      await db.customStatement(
        'INSERT INTO instruments (id, category_id, name, valuation_method) '
        "VALUES ('ins', 'icat', 'Synthetic fund', 'nav')",
      );
      for (final (id, owner, closed) in const [
        ('hold-a', defaultProfileId, null),
        ('hold-b', defaultProfileId, '2026-02-01'),
        ('hold-other', 'other', null),
      ]) {
        await db.customStatement(
          'INSERT INTO holdings (id, owner_id, instrument_id, account_ref, '
          'opened_on, closed_on) VALUES (?, ?, ?, ?, ?, ?)',
          [id, owner, 'ins', id, '2026-01-01', closed],
        );
      }
    });

    Future<RecurringSchedule> sip({String? holdingId}) => repo.create(
      name: 'SIP',
      type: ScheduleType.sip,
      dayOfMonth: 7,
      accountId: 'acc-bank',
      holdingId: holdingId,
      startMonth: mar,
      amount: Money(500000),
    );

    Future<String?> storedHolding(String id) async => (await (db.select(
      db.recurringSchedules,
    )..where((t) => t.id.equals(id))).getSingle()).holdingId;

    Matcher refusal(String message) => throwsA(
      isA<ArgumentError>().having((e) => e.message, 'message', message),
    );

    test('create stores the holding; byId and schedules return it', () async {
      final s = await sip(holdingId: 'hold-a');
      expect(s.holdingId, 'hold-a');
      expect(await storedHolding(s.id), 'hold-a');
      expect((await repo.byId(s.id))!.holdingId, 'hold-a');
      expect((await repo.schedules()).single.holdingId, 'hold-a');
      final plain = await sip();
      expect((await repo.byId(plain.id))!.holdingId, isNull);
    });

    test('a closed holding is allowed', () async {
      final s = await sip(holdingId: 'hold-b');
      expect((await repo.byId(s.id))!.holdingId, 'hold-b');
    });

    test('create refuses a blank, unknown, other-profile or non-sip '
        'holding and writes nothing', () async {
      await expectLater(
        sip(holdingId: '  '),
        refusal('Holding id must not be blank.'),
      );
      await expectLater(
        sip(holdingId: 'missing'),
        refusal('Holding does not exist.'),
      );
      await expectLater(
        sip(holdingId: 'hold-other'),
        refusal('Holding does not exist.'),
      );
      await expectLater(
        repo.create(
          name: 'Rent',
          type: ScheduleType.rent,
          dayOfMonth: 3,
          accountId: 'acc-bank',
          holdingId: 'hold-a',
          startMonth: mar,
          amount: Money(100),
        ),
        refusal('Only SIP schedules can name a holding.'),
      );
      expect(await count('recurring_schedules'), 0);
      expect(await count('schedule_changes'), 0);
    });

    test('setHolding sets, changes and clears the holding', () async {
      final s = await sip();
      clock.advance(const Duration(minutes: 5));
      final set = await repo.setHolding(s.id, 'hold-a');
      expect(set.holdingId, 'hold-a');
      expect(set.name, 'SIP');
      expect(set.changes, s.changes);
      final row = await (db.select(
        db.recurringSchedules,
      )..where((t) => t.id.equals(s.id))).getSingle();
      expect(row.holdingId, 'hold-a');
      expect(row.updatedAt, '2026-04-01T10:35:00.000Z');
      expect(row.createdAt, '2026-04-01T10:30:00.000Z');

      await repo.setHolding(s.id, 'hold-b');
      expect((await repo.byId(s.id))!.holdingId, 'hold-b');

      final cleared = await repo.setHolding(s.id, null);
      expect(cleared.holdingId, isNull);
      expect(await storedHolding(s.id), isNull);
    });

    test('setHolding refuses and leaves the row unchanged', () async {
      final s = await sip(holdingId: 'hold-a');
      final rent = await repo.create(
        name: 'Rent',
        type: ScheduleType.rent,
        dayOfMonth: 3,
        accountId: 'acc-bank',
        startMonth: mar,
        amount: Money(100),
      );
      await expectLater(
        repo.setHolding(rent.id, 'hold-a'),
        refusal('Only SIP schedules can name a holding.'),
      );
      await expectLater(
        repo.setHolding(s.id, 'missing'),
        refusal('Holding does not exist.'),
      );
      await expectLater(
        repo.setHolding(s.id, 'hold-other'),
        refusal('Holding does not exist.'),
      );
      await expectLater(
        repo.setHolding(s.id, ''),
        refusal('Holding id must not be blank.'),
      );
      expect(await storedHolding(s.id), 'hold-a');
      expect(await storedHolding(rent.id), isNull);
    });

    test('setHolding on an unknown schedule fails as not found', () async {
      await expectLater(
        repo.setHolding('absent', 'hold-a'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Schedule absent not found.',
          ),
        ),
      );
    });

    test('update leaves the holding unchanged', () async {
      final s = await sip(holdingId: 'hold-a');
      final updated = await repo.update(
        s.id,
        name: 'SIP renamed',
        dayOfMonth: 9,
        amountToleranceBp: 0,
        active: false,
      );
      expect(updated.holdingId, 'hold-a');
      expect(await storedHolding(s.id), 'hold-a');
      expect((await repo.byId(s.id))!.name, 'SIP renamed');
    });
  });
}

/// Accounts, categories and income sources shared by the recurring tests.
Future<void> seedRecurringFixtures(AppDatabase db) async {
  Future<void> account(String id, String type, {bool archived = false}) => db
      .into(db.accounts)
      .insert(
        AccountsCompanion.insert(
          id: id,
          name: id,
          type: type,
          openingDate: '2026-01-01',
          archived: Value(archived),
        ),
      );
  await account('acc-bank', 'bank');
  await account('acc-cash', 'cash');
  await account('acc-wallet', 'wallet');
  await account('acc-card', 'creditCard');
  await account('acc-loan', 'loan');
  await account('acc-old', 'bank', archived: true);
  await account('acc-old-loan', 'loan', archived: true);
  Future<void> category(String id, String type, {bool archived = false}) => db
      .into(db.categories)
      .insert(
        CategoriesCompanion.insert(
          id: id,
          name: id,
          type: Value(type),
          archived: Value(archived),
        ),
      );
  await category('cat-exp', 'expense');
  await category('cat-exp2', 'expense');
  await category('cat-inc', 'income');
  await category('cat-gone', 'expense', archived: true);
  Future<void> source(String id, {bool archived = false}) => db
      .into(db.incomeSources)
      .insert(
        IncomeSourcesCompanion.insert(
          id: id,
          name: id,
          type: 'salary',
          archived: Value(archived),
        ),
      );
  await source('src-job');
  await source('src-gone', archived: true);
}

/// Inserts a committed imported debit on `acc-bank` and a matched outcome for
/// it, directly (matching itself is a later card).
Future<void> insertMatched(
  AppDatabase db,
  String scheduleId,
  YearMonth month,
  String entryId,
  int paise,
) async {
  const batchId = 'batch-1';
  final batch = await (db.select(
    db.importBatches,
  )..where((t) => t.id.equals(batchId))).getSingleOrNull();
  if (batch == null) {
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: batchId,
            accountId: 'acc-bank',
            fileHash: 'hash-1',
            status: const Value('committed'),
            reconcileStatus: const Value('reconciled'),
            committedAt: const Value('2026-04-01T00:00:00.000Z'),
            createdAt: '2026-04-01T00:00:00.000Z',
          ),
        );
  }
  await db
      .into(db.ledgerEntries)
      .insert(
        LedgerEntriesCompanion.insert(
          id: entryId,
          accountId: 'acc-bank',
          date: '${month.toString()}-05',
          amountPaise: paise,
          direction: 'debit',
          kind: 'expense',
          categoryId: const Value('cat-exp'),
          importBatchId: const Value(batchId),
          source: const Value('import'),
          createdAt: '2026-04-01T00:00:00.000Z',
          updatedAt: '2026-04-01T00:00:00.000Z',
        ),
      );
  await db
      .into(db.expectedEntries)
      .insert(
        ExpectedEntriesCompanion.insert(
          id: 'out-$scheduleId-$month',
          scheduleId: scheduleId,
          month: month.toString(),
          status: 'matched',
          ledgerEntryId: Value(entryId),
          createdAt: '2026-04-01T00:00:00.000Z',
        ),
      );
}

/// Inserts the committed `batch-1` on `acc-bank` once.
Future<void> ensureBatch(AppDatabase db) => db
    .into(db.importBatches)
    .insert(
      ImportBatchesCompanion.insert(
        id: 'batch-1',
        accountId: 'acc-bank',
        fileHash: 'hash-1',
        status: const Value('committed'),
        reconcileStatus: const Value('reconciled'),
        committedAt: const Value('2026-04-01T00:00:00.000Z'),
        createdAt: '2026-04-01T00:00:00.000Z',
      ),
      mode: InsertMode.insertOrIgnore,
    );
