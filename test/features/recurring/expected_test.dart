import 'dart:math';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/expected.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  RecurringSchedule makeSchedule({
    String id = 's1',
    String name = 'SIP',
    ScheduleType type = ScheduleType.sip,
    int dayOfMonth = 10,
    String accountId = 'bank-1',
    String? matchKey,
    YearMonth? startMonth,
    YearMonth? endMonth,
    bool active = true,
    List<ScheduleChange>? changes,
  }) {
    final start = startMonth ?? YearMonth(2026, 1);
    return RecurringSchedule(
      id: id,
      name: name,
      type: type,
      dayOfMonth: dayOfMonth,
      accountId: accountId,
      matchKey: matchKey,
      startMonth: start,
      endMonth: endMonth,
      active: active,
      changes:
          changes ??
          [
            ScheduleChange(
              effectiveMonth: start,
              amount: Money.fromRupees(5000),
            ),
          ],
    );
  }

  group('ExpectedOutcome validation', () {
    test(
      'rejects blank scheduleId, blank ledgerEntryId, and invalid amounts',
      () {
        final jan = YearMonth(2026, 1);
        expect(
          () => ExpectedOutcome(scheduleId: '  ', month: jan),
          throwsArgumentError,
        );
        expect(
          () => ExpectedOutcome(
            scheduleId: 's1',
            month: jan,
            ledgerEntryId: '',
            matchedAmount: Money.fromRupees(100),
          ),
          throwsArgumentError,
        );
        expect(
          () => ExpectedOutcome(
            scheduleId: 's1',
            month: jan,
            ledgerEntryId: 'e1',
            matchedAmount: null,
          ),
          throwsArgumentError,
        );
        expect(
          () => ExpectedOutcome(
            scheduleId: 's1',
            month: jan,
            ledgerEntryId: 'e1',
            matchedAmount: Money.zero,
          ),
          throwsArgumentError,
        );
        expect(
          () => ExpectedOutcome(
            scheduleId: 's1',
            month: jan,
            ledgerEntryId: null,
            matchedAmount: Money.fromRupees(100),
          ),
          throwsArgumentError,
        );
      },
    );
  });

  group('expectedItems argument validation', () {
    test('rejects from after to', () {
      expect(
        () => expectedItems(
          schedules: const [],
          outcomes: const [],
          from: YearMonth(2026, 5),
          to: YearMonth(2026, 4),
          today: LocalDate(2026, 5, 1),
        ),
        throwsArgumentError,
      );
    });

    test('allows 120 months and rejects 121 months', () {
      final from = YearMonth(2020, 1);
      final exact120 = YearMonth(2029, 12);
      final over120 = YearMonth(2030, 1);

      expect(
        expectedItems(
          schedules: const [],
          outcomes: const [],
          from: from,
          to: exact120,
          today: LocalDate(2026, 1, 1),
        ),
        isEmpty,
      );
      expect(
        () => expectedItems(
          schedules: const [],
          outcomes: const [],
          from: from,
          to: over120,
          today: LocalDate(2026, 1, 1),
        ),
        throwsArgumentError,
      );
    });

    test('rejects duplicate outcomes for same schedule and month', () {
      final schedule = makeSchedule();
      final jan = YearMonth(2026, 1);
      expect(
        () => expectedItems(
          schedules: [schedule],
          outcomes: [
            ExpectedOutcome(scheduleId: 's1', month: jan),
            ExpectedOutcome(
              scheduleId: 's1',
              month: jan,
              ledgerEntryId: 'e1',
              matchedAmount: Money.fromRupees(5000),
            ),
          ],
          from: jan,
          to: jan,
          today: LocalDate(2026, 1, 15),
        ),
        throwsArgumentError,
      );
    });

    test('rejects outcome for unknown schedule', () {
      final jan = YearMonth(2026, 1);
      expect(
        () => expectedItems(
          schedules: [makeSchedule(id: 's1')],
          outcomes: [ExpectedOutcome(scheduleId: 'missing', month: jan)],
          from: jan,
          to: jan,
          today: LocalDate(2026, 1, 15),
        ),
        throwsArgumentError,
      );
    });

    test('rejects duplicate schedule ids', () {
      final jan = YearMonth(2026, 1);
      expect(
        () => expectedItems(
          schedules: [
            makeSchedule(id: 's1'),
            makeSchedule(id: 's1'),
          ],
          outcomes: const [],
          from: jan,
          to: jan,
          today: LocalDate(2026, 1, 15),
        ),
        throwsArgumentError,
      );
    });
  });

  group('expectedItems computation', () {
    test('computes pending items across start/end months inclusive', () {
      final schedule = makeSchedule(
        startMonth: YearMonth(2026, 2),
        endMonth: YearMonth(2026, 4),
        dayOfMonth: 15,
      );
      final items = expectedItems(
        schedules: [schedule],
        outcomes: const [],
        from: YearMonth(2026, 1),
        to: YearMonth(2026, 5),
        today: LocalDate(2026, 1, 1),
      );
      expect(items.map((i) => i.month).toList(), [
        YearMonth(2026, 2),
        YearMonth(2026, 3),
        YearMonth(2026, 4),
      ]);
      expect(items.every((i) => i.status == ExpectedStatus.pending), isTrue);
      expect(items.every((i) => i.direction == EntryDirection.debit), isTrue);
    });

    test(
      'schedule created in the past lists all months in range without rows',
      () {
        final schedule = makeSchedule(
          startMonth: YearMonth(2025, 10),
          dayOfMonth: 5,
        );
        final items = expectedItems(
          schedules: [schedule],
          outcomes: const [],
          from: YearMonth(2025, 11),
          to: YearMonth(2026, 2),
          today: LocalDate(2026, 3, 1),
        );
        expect(items.map((i) => i.month).toList(), [
          YearMonth(2025, 11),
          YearMonth(2025, 12),
          YearMonth(2026, 1),
          YearMonth(2026, 2),
        ]);
        expect(items.every((i) => i.status == ExpectedStatus.overdue), isTrue);
      },
    );

    test('pending vs overdue boundary at 7 and 8 days', () {
      final schedule = makeSchedule(
        startMonth: YearMonth(2026, 5),
        endMonth: YearMonth(2026, 5),
        dayOfMonth: 10,
      );
      final at7Days = expectedItems(
        schedules: [schedule],
        outcomes: const [],
        from: YearMonth(2026, 5),
        to: YearMonth(2026, 5),
        today: LocalDate(2026, 5, 17),
      );
      expect(at7Days.single.status, ExpectedStatus.pending);

      final at8Days = expectedItems(
        schedules: [schedule],
        outcomes: const [],
        from: YearMonth(2026, 5),
        to: YearMonth(2026, 5),
        today: LocalDate(2026, 5, 18),
      );
      expect(at8Days.single.status, ExpectedStatus.overdue);
    });

    test('matched with equal and different amounts uses amountFor(month)', () {
      final schedule = makeSchedule(
        startMonth: YearMonth(2026, 1),
        changes: [
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 1),
            amount: Money.fromRupees(5000),
          ),
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 3),
            amount: Money.fromRupees(6000),
          ),
        ],
      );
      final items = expectedItems(
        schedules: [schedule],
        outcomes: [
          ExpectedOutcome(
            scheduleId: 's1',
            month: YearMonth(2026, 1),
            ledgerEntryId: 'e1',
            matchedAmount: Money.fromRupees(5000),
          ),
          ExpectedOutcome(
            scheduleId: 's1',
            month: YearMonth(2026, 2),
            ledgerEntryId: 'e2',
            matchedAmount: const Money(500001),
          ),
          ExpectedOutcome(
            scheduleId: 's1',
            month: YearMonth(2026, 3),
            ledgerEntryId: 'e3',
            matchedAmount: Money.fromRupees(5000),
          ),
        ],
        from: YearMonth(2026, 1),
        to: YearMonth(2026, 3),
        today: LocalDate(2026, 6, 1),
      );

      expect(items[0].status, ExpectedStatus.matched);
      expect(items[0].ledgerEntryId, 'e1');
      expect(items[0].amountDiffers, isFalse);

      expect(items[1].status, ExpectedStatus.matched);
      expect(items[1].ledgerEntryId, 'e2');
      expect(items[1].amountDiffers, isTrue);

      expect(items[2].status, ExpectedStatus.matched);
      expect(items[2].amount, Money.fromRupees(6000));
      expect(items[2].amountDiffers, isTrue);
    });

    test('skipped outcomes stay skipped even long after expectedDate', () {
      final schedule = makeSchedule(startMonth: YearMonth(2026, 1));
      final items = expectedItems(
        schedules: [schedule],
        outcomes: [
          ExpectedOutcome(scheduleId: 's1', month: YearMonth(2026, 1)),
        ],
        from: YearMonth(2026, 1),
        to: YearMonth(2026, 1),
        today: LocalDate(2026, 12, 1),
      );
      expect(items.single.status, ExpectedStatus.skipped);
      expect(items.single.ledgerEntryId, isNull);
      expect(items.single.amountDiffers, isFalse);
    });

    test('inactive schedule contributes only months with outcomes', () {
      final schedule = makeSchedule(
        startMonth: YearMonth(2026, 1),
        active: false,
      );
      final items = expectedItems(
        schedules: [schedule],
        outcomes: [
          ExpectedOutcome(
            scheduleId: 's1',
            month: YearMonth(2026, 1),
            ledgerEntryId: 'e1',
            matchedAmount: Money.fromRupees(5000),
          ),
          ExpectedOutcome(scheduleId: 's1', month: YearMonth(2026, 3)),
        ],
        from: YearMonth(2026, 1),
        to: YearMonth(2026, 4),
        today: LocalDate(2026, 5, 1),
      );
      expect(items.map((i) => i.month).toList(), [
        YearMonth(2026, 1),
        YearMonth(2026, 3),
      ]);
      expect(items[0].status, ExpectedStatus.matched);
      expect(items[1].status, ExpectedStatus.skipped);
    });

    test('outcome outside covered months in range is still listed', () {
      final schedule = makeSchedule(
        startMonth: YearMonth(2026, 2),
        endMonth: YearMonth(2026, 3),
        changes: [
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 2),
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      final items = expectedItems(
        schedules: [schedule],
        outcomes: [
          // Before startMonth (e.g. startMonth was moved later)
          ExpectedOutcome(
            scheduleId: 's1',
            month: YearMonth(2026, 1),
            ledgerEntryId: 'e0',
            matchedAmount: Money.fromRupees(5000),
          ),
          // After endMonth (e.g. endMonth was set earlier)
          ExpectedOutcome(scheduleId: 's1', month: YearMonth(2026, 4)),
          // Outside queried [from, to] range -> excluded by range
          ExpectedOutcome(scheduleId: 's1', month: YearMonth(2026, 6)),
        ],
        from: YearMonth(2026, 1),
        to: YearMonth(2026, 4),
        today: LocalDate(2026, 2, 1),
      );
      expect(items.map((i) => i.month).toList(), [
        YearMonth(2026, 1),
        YearMonth(2026, 2),
        YearMonth(2026, 3),
        YearMonth(2026, 4),
      ]);
      expect(items[0].status, ExpectedStatus.matched);
      expect(items[1].status, ExpectedStatus.pending);
      expect(items[2].status, ExpectedStatus.pending);
      expect(items[3].status, ExpectedStatus.skipped);
    });

    test('handles year end and FY boundary March to April', () {
      final schedule = makeSchedule(
        startMonth: YearMonth(2025, 11),
        dayOfMonth: 31,
        changes: [
          ScheduleChange(
            effectiveMonth: YearMonth(2025, 11),
            amount: Money.fromRupees(1000),
          ),
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 4),
            amount: Money.fromRupees(1200),
          ),
        ],
      );
      final items = expectedItems(
        schedules: [schedule],
        outcomes: const [],
        from: YearMonth(2025, 12),
        to: YearMonth(2026, 4),
        today: LocalDate(2026, 4, 15),
      );
      expect(items.map((i) => i.expectedDate).toList(), [
        LocalDate(2025, 12, 31),
        LocalDate(2026, 1, 31),
        LocalDate(2026, 2, 28),
        LocalDate(2026, 3, 31),
        LocalDate(2026, 4, 30),
      ]);
      expect(items[3].amount, Money.fromRupees(1000));
      expect(items[4].amount, Money.fromRupees(1200));
      expect(items[3].status, ExpectedStatus.overdue);
      expect(items[4].status, ExpectedStatus.pending);
    });

    test('sorts by expectedDate then scheduleId and is deterministic', () {
      final sB = makeSchedule(id: 'b', dayOfMonth: 10);
      final sA = makeSchedule(id: 'a', dayOfMonth: 10);
      final sC = makeSchedule(
        id: 'c',
        type: ScheduleType.salary,
        matchKey: 'acme',
        dayOfMonth: 5,
      );
      final schedules = [sB, sA, sC];
      final outcomes = [
        ExpectedOutcome(
          scheduleId: 'b',
          month: YearMonth(2026, 1),
          ledgerEntryId: 'e1',
          matchedAmount: Money.fromRupees(5000),
        ),
        ExpectedOutcome(scheduleId: 'c', month: YearMonth(2026, 2)),
      ];

      final baseline = expectedItems(
        schedules: schedules,
        outcomes: outcomes,
        from: YearMonth(2026, 1),
        to: YearMonth(2026, 2),
        today: LocalDate(2026, 1, 15),
      );
      expect(
        baseline.map((i) => '${i.expectedDate}:${i.scheduleId}').toList(),
        [
          '2026-01-05:c',
          '2026-01-10:a',
          '2026-01-10:b',
          '2026-02-05:c',
          '2026-02-10:a',
          '2026-02-10:b',
        ],
      );

      final rng = Random(42);
      for (var trial = 0; trial < 10; trial++) {
        final shuffledSchedules = List.of(schedules)..shuffle(rng);
        final shuffledOutcomes = List.of(outcomes)..shuffle(rng);
        final result = expectedItems(
          schedules: shuffledSchedules,
          outcomes: shuffledOutcomes,
          from: YearMonth(2026, 1),
          to: YearMonth(2026, 2),
          today: LocalDate(2026, 1, 15),
        );
        expect(
          result.map((i) => (i.scheduleId, i.month, i.status)).toList(),
          baseline.map((i) => (i.scheduleId, i.month, i.status)).toList(),
        );
      }
    });
  });
}
