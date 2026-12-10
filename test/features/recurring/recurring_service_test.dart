import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/expected.dart';
import 'package:expense_manager/features/recurring/domain/expected_matching.dart';
import 'package:expense_manager/features/recurring/domain/recurring_detector.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/recurring/services/recurring_service.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late RecurringRepository repo;
  late RecurringService service;

  final mar = YearMonth(2026, 3);
  final apr = YearMonth(2026, 4);
  final may = YearMonth(2026, 5);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(
      DateTime.utc(2026, 4, 20, 10, 30),
      today: LocalDate(2026, 4, 20),
    );
    final ids = SequentialIdGenerator(prefix: 'sch');
    repo = RecurringRepository(db, clock: clock, ids: ids);
    service = RecurringService(db, clock: clock, ids: ids);
    await _seed(db);
  });

  Future<RecurringSchedule> rent({
    String name = 'Rent',
    int day = 5,
    String account = 'acc-bank',
    int paise = 2500000,
    YearMonth? start,
  }) => repo.create(
    name: name,
    type: ScheduleType.rent,
    dayOfMonth: day,
    accountId: account,
    startMonth: start ?? apr,
    amount: Money(paise),
  );

  ExpectedItem item(ExpectedView view, String id, YearMonth month) =>
      view.items.singleWhere((i) => i.scheduleId == id && i.month == month);

  test('pending and overdue are decided by today', () async {
    final overdue = await rent(name: 'Overdue', day: 5);
    final recent = await rent(name: 'Recent', day: 18);
    final future = await rent(name: 'Future', day: 28);
    final view = await service.expected(from: apr, to: may);
    expect(item(view, overdue.id, apr).status, ExpectedStatus.overdue);
    expect(item(view, recent.id, apr).status, ExpectedStatus.pending);
    expect(item(view, future.id, apr).status, ExpectedStatus.pending);
    expect(item(view, overdue.id, may).status, ExpectedStatus.pending);
    expect(item(view, overdue.id, apr).amount, Money(2500000));
    expect(item(view, overdue.id, apr).direction, EntryDirection.debit);
    expect(view.items, hasLength(6));
    expect(view.archivedAccountScheduleIds, isEmpty);
  });

  test('a changed amount applies from its month', () async {
    final s = await rent();
    await repo.setAmountFrom(s.id, may, Money(2700000));
    final view = await service.expected(from: apr, to: may);
    expect(item(view, s.id, apr).amount, Money(2500000));
    expect(item(view, s.id, may).amount, Money(2700000));
  });

  test('a matched month shows the entry and an amount difference', () async {
    final s = await rent();
    final same = await rent(name: 'Same', day: 6);
    await _match(db, s.id, apr, 'e1', 2600000);
    await _match(db, same.id, apr, 'e2', 2500000);
    final view = await service.expected(from: apr, to: apr);
    final matched = item(view, s.id, apr);
    expect(matched.status, ExpectedStatus.matched);
    expect(matched.ledgerEntryId, 'e1');
    expect(matched.amount, Money(2500000));
    expect(matched.amountDiffers, isTrue);
    expect(item(view, same.id, apr).amountDiffers, isFalse);
  });

  test('a skipped month is shown as skipped', () async {
    final s = await rent();
    await repo.skip(s.id, apr);
    final view = await service.expected(from: apr, to: apr);
    expect(item(view, s.id, apr).status, ExpectedStatus.skipped);
  });

  test('a paused schedule gives no pending items but keeps outcomes', () async {
    final s = await rent(start: mar);
    await repo.skip(s.id, mar);
    await repo.update(
      s.id,
      name: 'Rent',
      dayOfMonth: 5,
      amountToleranceBp: 0,
      active: false,
    );
    final view = await service.expected(from: mar, to: may);
    expect(view.items.map((i) => (i.month, i.status)), [
      (mar, ExpectedStatus.skipped),
    ]);
    expect(view.archivedAccountScheduleIds, isEmpty);
  });

  test('day 31 clamps to the last day of February', () async {
    final s = await rent(day: 31, start: YearMonth(2027, 1));
    final view = await service.expected(
      from: YearMonth(2027, 2),
      to: YearMonth(2028, 2),
    );
    expect(
      item(view, s.id, YearMonth(2027, 2)).expectedDate,
      LocalDate(2027, 2, 28),
    );
    expect(
      item(view, s.id, YearMonth(2028, 2)).expectedDate,
      LocalDate(2028, 2, 29),
    );
  });

  test('a schedule on an archived account is listed, not expanded', () async {
    final kept = await rent(name: 'Kept');
    final b = await rent(name: 'Beta', account: 'acc-cash');
    final a = await rent(name: 'Alpha', account: 'acc-cash');
    await repo.skip(a.id, apr);
    await _archive(db, 'acc-cash');
    final view = await service.expected(from: apr, to: may);
    expect(view.archivedAccountScheduleIds, [a.id, b.id]);
    expect(view.items.map((i) => i.scheduleId).toSet(), {kept.id});
    expect(view.items, hasLength(2));
  });

  test('an EMI with an archived loan is listed, not expanded', () async {
    final emi = await repo.create(
      name: 'Car loan',
      type: ScheduleType.emi,
      dayOfMonth: 10,
      accountId: 'acc-bank',
      counterAccountId: 'acc-loan',
      startMonth: apr,
      amount: Money(1500000),
    );
    await _archive(db, 'acc-loan');
    final view = await service.expected(from: apr, to: may);
    expect(view.archivedAccountScheduleIds, [emi.id]);
    expect(view.items, isEmpty);
  });

  test('an inactive schedule on an archived account is not listed', () async {
    final s = await rent(account: 'acc-cash');
    await repo.update(
      s.id,
      name: 'Rent',
      dayOfMonth: 5,
      amountToleranceBp: 0,
      active: false,
    );
    await _archive(db, 'acc-cash');
    final view = await service.expected(from: apr, to: may);
    expect(view.archivedAccountScheduleIds, isEmpty);
    expect(view.items, isEmpty);
  });

  test('a range over 120 months is refused, 120 is allowed', () async {
    await rent();
    await expectLater(
      service.expected(from: apr, to: apr.addMonths(120)),
      throwsArgumentError,
    );
    await expectLater(
      service.expected(from: may, to: apr),
      throwsArgumentError,
    );
    final view = await service.expected(from: apr, to: apr.addMonths(119));
    expect(view.items, hasLength(120));
  });

  group('recurring suggestions', () {
    final aug = YearMonth(2026, 8);
    final oct = YearMonth(2026, 10);
    const netflix = 'netflix.com';

    setUp(() async {
      clock.set(DateTime.utc(2026, 11, 17, 9), today: LocalDate(2026, 11, 17));
      await _debit(db, 'nf-08', LocalDate(2026, 8, 5));
      await _debit(db, 'nf-09', LocalDate(2026, 9, 5));
      await _debit(db, 'nf-10', LocalDate(2026, 10, 6));
      // The current month is half finished and must not count.
      await _debit(db, 'nf-11', LocalDate(2026, 11, 5));
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              id: 'cat-ott',
              name: 'OTT',
              type: const Value('expense'),
            ),
          );
    });

    test('three complete months give one suggestion; the current month '
        'does not count', () async {
      final s = (await service.recurringSuggestions()).single;
      expect(s.accountId, 'acc-bank');
      expect(s.payeeKey, netflix);
      expect(s.firstMonth, aug);
      expect(s.lastMonth, oct);
      expect(s.entryIds, ['nf-08', 'nf-09', 'nf-10']);
      expect(s.amount, Money(64900));
      expect(s.dayOfMonth, 5);
      expect(s.type, ScheduleType.subscription);
    });

    test(
      'accepting saves the schedule and the suggestion disappears',
      () async {
        final s = (await service.recurringSuggestions()).single;
        final saved = await service.acceptRecurring(
          s,
          name: 'Netflix',
          type: ScheduleType.subscription,
          categoryId: 'cat-ott',
        );
        final stored = (await repo.byId(saved.id))!;
        expect(stored.name, 'Netflix');
        expect(stored.type, ScheduleType.subscription);
        expect(stored.matchKey, netflix);
        expect(stored.dayOfMonth, 5);
        expect(stored.accountId, 'acc-bank');
        expect(stored.categoryId, 'cat-ott');
        expect(stored.counterAccountId, isNull);
        expect(stored.startMonth, aug);
        expect(stored.amountFor(aug), Money(64900));
        expect(await service.recurringSuggestions(), isEmpty);
        // No entry was classified or matched.
        final kinds = await db.select(db.ledgerEntries).get();
        expect(kinds.map((e) => e.kind).toSet(), {'unclassified'});
        expect(await db.select(db.expectedEntries).get(), isEmpty);
      },
    );

    test(
      'an inactive schedule with the match key still hides the group',
      () async {
        final s = (await service.recurringSuggestions()).single;
        final saved = await service.acceptRecurring(
          s,
          name: 'Netflix',
          type: ScheduleType.other,
        );
        await repo.update(
          saved.id,
          name: 'Netflix',
          dayOfMonth: 5,
          matchKey: netflix,
          amountToleranceBp: 0,
          active: false,
        );
        expect(await service.recurringSuggestions(), isEmpty);
      },
    );

    test('the repository checks still apply on accept', () async {
      final s = (await service.recurringSuggestions()).single;
      await expectLater(
        service.acceptRecurring(
          s,
          name: 'Netflix',
          type: ScheduleType.subscription,
          categoryId: 'missing',
        ),
        throwsArgumentError,
      );
      expect(await repo.schedules(), isEmpty);
    });

    test('a dismissed suggestion disappears and stays away', () async {
      final s = (await service.recurringSuggestions()).single;
      await service.dismissRecurring(s);
      expect(await service.recurringSuggestions(), isEmpty);
      await service.dismissRecurring(s);
      final settings = SettingsRepository(db);
      expect(await settings.read(recurringDismissedGroupsKey), [
        recurringGroupKey('acc-bank', netflix),
      ]);
      // A month later the group would qualify again; it stays dismissed.
      clock.set(DateTime.utc(2026, 12, 17, 9), today: LocalDate(2026, 12, 17));
      expect(await service.recurringSuggestions(), isEmpty);
    });

    test('an entry already matched to a schedule is not counted', () async {
      final s = await rent(start: YearMonth(2026, 9));
      await db
          .into(db.expectedEntries)
          .insert(
            ExpectedEntriesCompanion.insert(
              id: 'out-1',
              scheduleId: s.id,
              month: '2026-09',
              status: 'matched',
              ledgerEntryId: const Value('nf-09'),
              createdAt: '2026-09-06T00:00:00.000Z',
            ),
          );
      expect(await service.recurringSuggestions(), isEmpty);
    });

    test('an unreadable dismissed-groups setting is an error', () async {
      await SettingsRepository(db).write(recurringDismissedGroupsKey, {'x': 1});
      await expectLater(
        service.recurringSuggestions(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Setting recurringDismissedGroups is unreadable.',
          ),
        ),
      );
    });
  });

  group('ledger matches (TASK-052)', () {
    setUp(() async {
      for (final (id, type) in [
        ('cat-rent', 'expense'),
        ('cat-food', 'expense'),
        ('cat-salary', 'income'),
      ]) {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(id: id, name: id, type: Value(type)),
            );
      }
      await db
          .into(db.incomeSources)
          .insert(
            IncomeSourcesCompanion.insert(
              id: 'src-job',
              name: 'Job',
              type: 'salary',
            ),
          );
    });

    Future<RecurringSchedule> sip({int day = 5, int paise = 500000}) =>
        repo.create(
          name: 'SIP $day',
          type: ScheduleType.sip,
          dayOfMonth: day,
          accountId: 'acc-bank',
          startMonth: apr,
          amount: Money(paise),
        );

    Future<RecurringSchedule> salary() => repo.create(
      name: 'Pay',
      type: ScheduleType.salary,
      dayOfMonth: 1,
      accountId: 'acc-bank',
      categoryId: 'cat-salary',
      incomeSourceId: 'src-job',
      matchKey: normalizePayee('NEFT ACME PAYROLL'),
      startMonth: apr,
      amount: Money(9000000),
    );

    Future<RecurringSchedule> rentSchedule() => repo.create(
      name: 'Rent',
      type: ScheduleType.rent,
      dayOfMonth: 5,
      accountId: 'acc-bank',
      categoryId: 'cat-rent',
      startMonth: apr,
      amount: Money(2500000),
    );

    Future<RecurringSchedule> emi() => repo.create(
      name: 'Loan',
      type: ScheduleType.emi,
      dayOfMonth: 5,
      accountId: 'acc-bank',
      counterAccountId: 'acc-loan',
      startMonth: apr,
      amount: Money(1500000),
    );

    Future<LedgerRow> row(String id) => (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(id))).getSingle();

    Future<List<ExpectedEntryRow>> outcomes() =>
        db.select(db.expectedEntries).get();

    Future<List<ExpectedMatchSuggestion>> suggestApr() =>
        service.ledgerMatchSuggestions(from: apr, to: apr);

    group('suggestions', () {
      test('one fitting debit for a SIP is preselected', () async {
        final s = await sip();
        await _entry(db, 'e1', LocalDate(2026, 4, 4), 500000);
        final only = (await suggestApr()).single;
        expect(only.scheduleId, s.id);
        expect(only.month, apr);
        expect(only.candidateKeys, ['e1']);
        expect(only.preselectedKey, 'e1');
      });

      test('two fitting debits are listed, none preselected', () async {
        await sip();
        await _entry(db, 'e1', LocalDate(2026, 4, 4), 500000);
        await _entry(db, 'e2', LocalDate(2026, 4, 7), 500000);
        final only = (await suggestApr()).single;
        expect(only.candidateKeys, ['e1', 'e2']);
        expect(only.preselectedKey, isNull);
      });

      test('an entry already matched is not a candidate', () async {
        final s = await sip();
        final other = await sip(day: 6);
        await _entry(db, 'e1', LocalDate(2026, 4, 4), 500000);
        await _entry(db, 'e2', LocalDate(2026, 4, 6), 500000);
        await repo.recordMatch(other.id, apr, 'e2');
        final only = (await suggestApr()).single;
        expect(only.scheduleId, s.id);
        expect(only.candidateKeys, ['e1']);
        expect(only.preselectedKey, 'e1');
      });

      test('window edges: -3 and +7 days are in, -4 and +8 are out', () async {
        final early = await sip(day: 1, paise: 100000);
        final late = await sip(day: 30, paise: 200000);
        await _entry(db, 'early-4', LocalDate(2026, 3, 28), 100000);
        await _entry(db, 'early-3', LocalDate(2026, 3, 29), 100000);
        await _entry(db, 'late+7', LocalDate(2026, 5, 7), 200000);
        await _entry(db, 'late+8', LocalDate(2026, 5, 8), 200000);
        final result = await suggestApr();
        expect(
          {for (final r in result) r.scheduleId: r.candidateKeys},
          {
            early.id: ['early-3'],
            late.id: ['late+7'],
          },
        );
      });

      test('a salary credit with another amount but the right payer is a '
          'candidate', () async {
        final s = await salary();
        await _entry(
          db,
          'pay',
          LocalDate(2026, 4, 2),
          9100000,
          direction: 'credit',
          narration: 'NEFT ACME PAYROLL',
        );
        await _entry(
          db,
          'other',
          LocalDate(2026, 4, 2),
          9000000,
          direction: 'credit',
          narration: 'SOMEONE ELSE',
        );
        final only = (await suggestApr()).single;
        expect(only.scheduleId, s.id);
        expect(only.candidateKeys, ['pay']);
      });

      test('derived and linked non-transfer entries are left out; a linked '
          'transfer is a candidate', () async {
        final s = await emi();
        for (final (link, kind) in [
          ('l1', 'transfer'),
          ('l2', 'cardPayment'),
        ]) {
          await db
              .into(db.movementLinks)
              .insert(MovementLinksCompanion.insert(id: link, kind: kind));
        }
        final day = LocalDate(2026, 4, 5);
        await _entry(db, 'move', day, 1500000, kind: 'transfer', link: 'l1');
        await _entry(
          db,
          'move-loan',
          day,
          1500000,
          direction: 'credit',
          kind: 'transfer',
          link: 'l1',
          source: 'manual',
          account: 'acc-loan',
        );
        await _entry(db, 'card', day, 1500000, kind: 'cardPayment', link: 'l2');
        await _entry(db, 'derived', day, 1500000, source: 'derived');
        final only = (await suggestApr()).single;
        expect(only.scheduleId, s.id);
        expect(only.candidateKeys, ['move']);
      });
    });

    group('linked transfers (NA-1)', () {
      final day = LocalDate(2026, 4, 5);

      /// A bank debit linked to a credit on [other] (kind transfer).
      Future<void> transfer(
        String link,
        String bankLeg,
        String other,
        int paise,
      ) async {
        await db
            .into(db.movementLinks)
            .insert(MovementLinksCompanion.insert(id: link, kind: 'transfer'));
        await _entry(db, bankLeg, day, paise, kind: 'transfer', link: link);
        await _entry(
          db,
          '$bankLeg-other',
          day,
          paise,
          direction: 'credit',
          kind: 'transfer',
          link: link,
          source: 'manual',
          account: other,
        );
      }

      Future<RecurringSchedule> otherEmi() async {
        await db
            .into(db.accounts)
            .insert(
              AccountsCompanion.insert(
                id: 'acc-loan2',
                name: 'acc-loan2',
                type: 'loan',
                openingDate: '2026-01-01',
              ),
            );
        return repo.create(
          name: 'Loan 2',
          type: ScheduleType.emi,
          dayOfMonth: 5,
          accountId: 'acc-bank',
          counterAccountId: 'acc-loan2',
          startMonth: apr,
          amount: Money(1500000),
        );
      }

      test('a bank-to-bank transfer of the rent amount is not offered for '
          'rent', () async {
        await rentSchedule();
        await transfer('l1', 'move', 'acc-cash', 2500000);
        expect(await suggestApr(), isEmpty);
      });

      test('a bank-to-loan transfer is offered for that loan only', () async {
        final mine = await emi();
        await otherEmi();
        await transfer('l1', 'move', 'acc-loan', 1500000);
        final only = (await suggestApr()).single;
        expect(only.scheduleId, mine.id);
        expect(only.candidateKeys, ['move']);
        expect(only.preselectedKey, 'move');
      });

      test('a link with no other leg, or two other legs, is left '
          'out', () async {
        await emi();
        await db
            .into(db.movementLinks)
            .insert(MovementLinksCompanion.insert(id: 'l1', kind: 'transfer'));
        await _entry(db, 'lone', day, 1500000, kind: 'transfer', link: 'l1');
        await transfer('l2', 'many', 'acc-loan', 1500000);
        await _entry(
          db,
          'many-extra',
          day,
          1500000,
          direction: 'credit',
          kind: 'transfer',
          link: 'l2',
          source: 'manual',
          account: 'acc-cash',
        );
        expect(await suggestApr(), isEmpty);
      });
    });

    group('confirmMatch', () {
      test('an unclassified imported salary credit becomes income with the '
          'schedule category and source, reviewed, and is matched', () async {
        final s = await salary();
        await _entry(
          db,
          'pay',
          LocalDate(2026, 4, 1),
          9000000,
          direction: 'credit',
          narration: 'NEFT ACME PAYROLL',
        );
        await service.confirmMatch(s.id, apr, 'pay');
        final entry = await row('pay');
        expect(entry.kind, 'income');
        expect(entry.categoryId, 'cat-salary');
        expect(entry.incomeSourceId, 'src-job');
        expect(entry.reviewed, isTrue);
        final outcome = (await outcomes()).single;
        expect(outcome.scheduleId, s.id);
        expect(outcome.month, '2026-04');
        expect(outcome.status, 'matched');
        expect(outcome.ledgerEntryId, 'pay');
      });

      test('a rule-classified entry loses its rule when the result '
          'changes', () async {
        await _rule(db, 'rule-1');
        final s = await rentSchedule();
        await _entry(
          db,
          'e1',
          LocalDate(2026, 4, 5),
          2500000,
          kind: 'expense',
          category: 'cat-food',
          rule: 'rule-1',
        );
        await service.confirmMatch(s.id, apr, 'e1');
        final entry = await row('e1');
        expect(entry.kind, 'expense');
        expect(entry.categoryId, 'cat-rent');
        expect(entry.ruleId, isNull);
        expect(entry.reviewed, isTrue);
        expect(await outcomes(), hasLength(1));
      });

      test('a manual entry keeps its classification', () async {
        final s = await rentSchedule();
        await _entry(
          db,
          'm1',
          LocalDate(2026, 4, 5),
          2500000,
          kind: 'expense',
          category: 'cat-food',
          source: 'manual',
        );
        final before = await row('m1');
        await service.confirmMatch(s.id, apr, 'm1');
        expect(await row('m1'), before);
        expect((await outcomes()).single.ledgerEntryId, 'm1');
      });

      test('an EMI records the match only', () async {
        final s = await emi();
        await _entry(db, 'e1', LocalDate(2026, 4, 5), 1500000);
        final before = await row('e1');
        await service.confirmMatch(s.id, apr, 'e1');
        expect(await row('e1'), before);
        expect((await outcomes()).single.ledgerEntryId, 'e1');
      });

      test('an imported entry with linked returns and a salary schedule is '
          'refused, with no outcome', () async {
        final s = await salary();
        await _entry(
          db,
          'pay',
          LocalDate(2026, 4, 1),
          9000000,
          direction: 'credit',
          narration: 'NEFT ACME PAYROLL',
        );
        await _entry(
          db,
          'back',
          LocalDate(2026, 4, 2),
          100,
          direction: 'credit',
          kind: 'refund',
          source: 'manual',
          original: 'pay',
        );
        final before = await row('pay');
        await expectLater(
          service.confirmMatch(s.id, apr, 'pay'),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'An entry with linked returns must remain an expense.',
            ),
          ),
        );
        expect(await row('pay'), before);
        expect(await outcomes(), isEmpty);
      });

      test('a failed match rolls back the classification', () async {
        final first = await sip();
        final s = await rentSchedule();
        await _entry(db, 'e1', LocalDate(2026, 4, 5), 2500000);
        await repo.recordMatch(first.id, apr, 'e1');
        final before = await row('e1');
        await expectLater(
          service.confirmMatch(s.id, apr, 'e1'),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Entry is already matched to a schedule.',
            ),
          ),
        );
        expect(await row('e1'), before);
        expect(await outcomes(), hasLength(1));
      });

      group('linked entries (NA-1)', () {
        final day = LocalDate(2026, 4, 5);

        Future<void> linkedTransfer(
          String other, {
          String kind = 'transfer',
        }) async {
          await db
              .into(db.movementLinks)
              .insert(MovementLinksCompanion.insert(id: 'l1', kind: kind));
          await _entry(db, 'move', day, 1500000, kind: kind, link: 'l1');
          await _entry(
            db,
            'move-other',
            day,
            1500000,
            direction: 'credit',
            kind: kind,
            link: 'l1',
            source: 'manual',
            account: other,
          );
        }

        Future<void> expectRefused(RecurringSchedule s) async {
          final before = await row('move');
          await expectLater(
            service.confirmMatch(s.id, apr, 'move'),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                'A linked entry can only match the EMI schedule of its other '
                    'account.',
              ),
            ),
          );
          expect(await row('move'), before);
          expect(await outcomes(), isEmpty);
        }

        test('rent is refused', () async {
          await linkedTransfer('acc-loan');
          await expectRefused(await rentSchedule());
        });

        test("another loan's EMI is refused", () async {
          await linkedTransfer('acc-loan');
          await db
              .into(db.accounts)
              .insert(
                AccountsCompanion.insert(
                  id: 'acc-loan2',
                  name: 'acc-loan2',
                  type: 'loan',
                  openingDate: '2026-01-01',
                ),
              );
          await expectRefused(
            await repo.create(
              name: 'Loan 2',
              type: ScheduleType.emi,
              dayOfMonth: 5,
              accountId: 'acc-bank',
              counterAccountId: 'acc-loan2',
              startMonth: apr,
              amount: Money(1500000),
            ),
          );
        });

        test('a card payment is refused even for an EMI', () async {
          await linkedTransfer('acc-loan', kind: 'cardPayment');
          await expectRefused(await emi());
        });

        test('the right EMI records the match and keeps the entry', () async {
          await linkedTransfer('acc-loan');
          final s = await emi();
          final before = await row('move');
          await service.confirmMatch(s.id, apr, 'move');
          expect(await row('move'), before);
          expect((await outcomes()).single.ledgerEntryId, 'move');
        });
      });

      test('an unknown schedule or entry is refused', () async {
        final s = await rentSchedule();
        await _entry(db, 'e1', LocalDate(2026, 4, 5), 2500000);
        await expectLater(
          service.confirmMatch('absent', apr, 'e1'),
          throwsStateError,
        );
        await expectLater(
          service.confirmMatch(s.id, apr, 'absent'),
          throwsStateError,
        );
        expect(await outcomes(), isEmpty);
      });
    });
  });
}

/// Inserts a ledger entry on [account] (imported into `batch-1` unless
/// [source] is `manual`).
Future<void> _entry(
  AppDatabase db,
  String id,
  LocalDate date,
  int paise, {
  String direction = 'debit',
  String kind = 'unclassified',
  String narration = 'PAYMENT',
  String source = 'import',
  String? category,
  String? rule,
  String? link,
  String? original,
  String account = 'acc-bank',
}) => db
    .into(db.ledgerEntries)
    .insert(
      LedgerEntriesCompanion.insert(
        id: id,
        accountId: account,
        date: date.toIso(),
        amountPaise: paise,
        direction: direction,
        kind: kind,
        categoryId: Value(category),
        ruleId: Value(rule),
        linkGroupId: Value(link),
        originalTransactionId: Value(original),
        narration: Value(narration),
        importBatchId: Value(source == 'manual' ? null : 'batch-1'),
        source: Value(source),
        createdAt: '2026-04-01T00:00:00.000Z',
        updatedAt: '2026-04-01T00:00:00.000Z',
      ),
    );

/// Inserts a manual rule row with [id]; its content is not read here.
Future<void> _rule(AppDatabase db, String id) => db
    .into(db.rules)
    .insert(
      RulesCompanion.insert(
        id: id,
        name: 'Rule',
        source: 'manual',
        conditionsJson: '[]',
        actionsJson: '{}',
        conditionKey: id,
        createdAt: '2026-04-01T00:00:00.000Z',
        updatedAt: '2026-04-01T00:00:00.000Z',
      ),
    );

Future<void> _debit(AppDatabase db, String id, LocalDate date) => db
    .into(db.ledgerEntries)
    .insert(
      LedgerEntriesCompanion.insert(
        id: id,
        accountId: 'acc-bank',
        date: date.toIso(),
        amountPaise: 64900,
        direction: 'debit',
        kind: 'unclassified',
        narration: const Value('NETFLIX.COM'),
        importBatchId: const Value('batch-1'),
        source: const Value('import'),
        createdAt: '2026-04-01T00:00:00.000Z',
        updatedAt: '2026-04-01T00:00:00.000Z',
      ),
    );

Future<void> _archive(AppDatabase db, String id) =>
    (db.update(db.accounts)..where((t) => t.id.equals(id))).write(
      const AccountsCompanion(archived: Value(true)),
    );

Future<void> _seed(AppDatabase db) async {
  for (final (id, type) in [
    ('acc-bank', 'bank'),
    ('acc-cash', 'cash'),
    ('acc-loan', 'loan'),
  ]) {
    await db
        .into(db.accounts)
        .insert(
          AccountsCompanion.insert(
            id: id,
            name: id,
            type: type,
            openingDate: '2026-01-01',
          ),
        );
  }
  await db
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
      );
}

Future<void> _match(
  AppDatabase db,
  String scheduleId,
  YearMonth month,
  String entryId,
  int paise,
) async {
  await db
      .into(db.ledgerEntries)
      .insert(
        LedgerEntriesCompanion.insert(
          id: entryId,
          accountId: 'acc-bank',
          date: '$month-05',
          amountPaise: paise,
          direction: 'debit',
          kind: 'expense',
          importBatchId: const Value('batch-1'),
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
