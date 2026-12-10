import 'dart:math';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/expected.dart';
import 'package:expense_manager/features/recurring/domain/expected_matching.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';

const _maxMoneyPaise = 9223372036854775807;

void main() {
  RecurringSchedule makeSchedule({
    String id = 's1',
    ScheduleType type = ScheduleType.sip,
    int dayOfMonth = 10,
    String accountId = 'bank-1',
    String? counterAccountId,
    String? matchKey,
    int? amountToleranceBp,
    Money? amount,
    YearMonth? startMonth,
  }) {
    final start = startMonth ?? YearMonth(2026, 1);
    return RecurringSchedule(
      id: id,
      name: 'Schedule $id',
      type: type,
      dayOfMonth: dayOfMonth,
      accountId: accountId,
      counterAccountId: counterAccountId,
      matchKey: matchKey,
      amountToleranceBp: amountToleranceBp,
      startMonth: start,
      changes: [
        ScheduleChange(
          effectiveMonth: start,
          amount: amount ?? Money.fromRupees(5000),
        ),
      ],
    );
  }

  ExpectedItem makeItem({
    required RecurringSchedule schedule,
    YearMonth? month,
    ExpectedStatus status = ExpectedStatus.pending,
    String? ledgerEntryId,
  }) {
    final m = month ?? YearMonth(2026, 4);
    return ExpectedItem(
      scheduleId: schedule.id,
      month: m,
      expectedDate: schedule.expectedDate(m),
      amount: schedule.amountFor(m),
      direction: schedule.direction,
      status: status,
      ledgerEntryId: ledgerEntryId,
      amountDiffers: false,
    );
  }

  MatchCandidate makeCandidate({
    required String key,
    String accountId = 'bank-1',
    required LocalDate date,
    required Money amount,
    EntryDirection direction = EntryDirection.debit,
    String payeeKey = '',
    String? linkedCounterAccountId,
  }) {
    return MatchCandidate(
      key: key,
      accountId: accountId,
      date: date,
      amount: amount,
      direction: direction,
      payeeKey: payeeKey,
      linkedCounterAccountId: linkedCounterAccountId,
    );
  }

  group('MatchCandidate and input validation', () {
    test('rejects blank key, blank accountId, and non-positive amount', () {
      final date = LocalDate(2026, 4, 10);
      expect(
        () => MatchCandidate(
          key: '  ',
          accountId: 'bank-1',
          date: date,
          amount: const Money(100),
          direction: EntryDirection.debit,
          payeeKey: '',
        ),
        throwsArgumentError,
      );
      expect(
        () => MatchCandidate(
          key: 'c1',
          accountId: '',
          date: date,
          amount: const Money(100),
          direction: EntryDirection.debit,
          payeeKey: '',
        ),
        throwsArgumentError,
      );
      expect(
        () => MatchCandidate(
          key: 'c1',
          accountId: 'bank-1',
          date: date,
          amount: Money.zero,
          direction: EntryDirection.debit,
          payeeKey: '',
        ),
        throwsArgumentError,
      );
    });

    test(
      'rejects unknown scheduleId on pending item and duplicate candidates',
      () {
        final schedule = makeSchedule();
        final item = makeItem(schedule: schedule);
        expect(
          () => suggestExpectedMatches(
            items: [item],
            schedules: const {},
            candidates: const [],
          ),
          throwsArgumentError,
        );

        expect(
          () => suggestExpectedMatches(
            items: [item],
            schedules: {schedule.id: schedule},
            candidates: [
              makeCandidate(
                key: 'dup',
                date: LocalDate(2026, 4, 10),
                amount: Money.fromRupees(5000),
              ),
              makeCandidate(
                key: 'dup',
                date: LocalDate(2026, 4, 10),
                amount: Money.fromRupees(5000),
              ),
            ],
          ),
          throwsArgumentError,
        );
      },
    );
  });

  group('Date window (-3 .. +7 days inclusive)', () {
    test('accepts -3 and +7 days and rejects -4 and +8 days', () {
      final schedule = makeSchedule(dayOfMonth: 10);
      final item = makeItem(schedule: schedule, month: YearMonth(2026, 4));
      final schedules = {schedule.id: schedule};

      // -3 days (Apr 7) fits, -4 days (Apr 6) does not
      final early = suggestExpectedMatches(
        items: [item],
        schedules: schedules,
        candidates: [
          makeCandidate(
            key: 'c-4',
            date: LocalDate(2026, 4, 6),
            amount: Money.fromRupees(5000),
          ),
          makeCandidate(
            key: 'c-3',
            date: LocalDate(2026, 4, 7),
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(early.single.candidateKeys, ['c-3']);
      expect(early.single.preselectedKey, 'c-3');

      // +7 days (Apr 17) fits, +8 days (Apr 18) does not
      final late = suggestExpectedMatches(
        items: [item],
        schedules: schedules,
        candidates: [
          makeCandidate(
            key: 'c+7',
            date: LocalDate(2026, 4, 17),
            amount: Money.fromRupees(5000),
          ),
          makeCandidate(
            key: 'c+8',
            date: LocalDate(2026, 4, 18),
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(late.single.candidateKeys, ['c+7']);
      expect(late.single.preselectedKey, 'c+7');
    });

    test('handles window crossing a month end', () {
      final startMonthSchedule = makeSchedule(dayOfMonth: 1);
      final aprItem = makeItem(
        schedule: startMonthSchedule,
        month: YearMonth(2026, 4),
      );
      final result = suggestExpectedMatches(
        items: [aprItem],
        schedules: {startMonthSchedule.id: startMonthSchedule},
        candidates: [
          makeCandidate(
            key: 'mar28',
            date: LocalDate(2026, 3, 28), // -4 days -> out
            amount: Money.fromRupees(5000),
          ),
          makeCandidate(
            key: 'mar29',
            date: LocalDate(2026, 3, 29), // -3 days -> in
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(result.single.candidateKeys, ['mar29']);
      expect(result.single.preselectedKey, 'mar29');

      final endMonthSchedule = makeSchedule(id: 's2', dayOfMonth: 30);
      final marItem = makeItem(
        schedule: endMonthSchedule,
        month: YearMonth(2026, 3),
      );
      final resultNextMonth = suggestExpectedMatches(
        items: [marItem],
        schedules: {endMonthSchedule.id: endMonthSchedule},
        candidates: [
          makeCandidate(
            key: 'apr06',
            date: LocalDate(2026, 4, 6), // +7 days -> in
            amount: Money.fromRupees(5000),
          ),
          makeCandidate(
            key: 'apr07',
            date: LocalDate(2026, 4, 7), // +8 days -> out
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(resultNextMonth.single.candidateKeys, ['apr06']);
    });
  });

  group('Amount tolerance and large values', () {
    test('tolerance 1500 bp passes at exact 15% and fails 1 paisa beyond', () {
      final sub = makeSchedule(
        type: ScheduleType.subscription,
        amount: Money.fromRupees(100), // 10000 paise -> ±1500 paise
      );
      final item = makeItem(schedule: sub);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {sub.id: sub},
        candidates: [
          makeCandidate(
            key: 'low-fail',
            date: LocalDate(2026, 4, 10),
            amount: const Money(8499),
          ),
          makeCandidate(
            key: 'low-pass',
            date: LocalDate(2026, 4, 10),
            amount: const Money(8500),
          ),
          makeCandidate(
            key: 'high-pass',
            date: LocalDate(2026, 4, 10),
            amount: const Money(11500),
          ),
          makeCandidate(
            key: 'high-fail',
            date: LocalDate(2026, 4, 10),
            amount: const Money(11501),
          ),
        ],
      );
      expect(result.single.candidateKeys, ['high-pass', 'low-pass']);
      expect(result.single.preselectedKey, isNull);
    });

    test('tolerance 0 requires exact amount', () {
      final sip = makeSchedule(
        type: ScheduleType.sip,
        amount: Money.fromRupees(5000),
      );
      final item = makeItem(schedule: sip);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {sip.id: sip},
        candidates: [
          makeCandidate(
            key: 'off-minus',
            date: LocalDate(2026, 4, 10),
            amount: const Money(499999),
          ),
          makeCandidate(
            key: 'off-plus',
            date: LocalDate(2026, 4, 10),
            amount: const Money(500001),
          ),
          makeCandidate(
            key: 'exact',
            date: LocalDate(2026, 4, 10),
            amount: const Money(500000),
          ),
        ],
      );
      expect(result.single.candidateKeys, ['exact']);
      expect(result.single.preselectedKey, 'exact');
    });

    test('non-round tolerance boundary uses exact integer products', () {
      final sub = makeSchedule(
        type: ScheduleType.subscription,
        amount: const Money(1001), // 1001 * 1500 = 1,501,500; 150 * 10000 = 1,500,000 <=; 151 * 10000 = 1,510,000 >
      );
      final item = makeItem(schedule: sub);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {sub.id: sub},
        candidates: [
          makeCandidate(
            key: 'low-fail',
            date: LocalDate(2026, 4, 10),
            amount: const Money(850), // diff 151 -> fail
          ),
          makeCandidate(
            key: 'low-pass',
            date: LocalDate(2026, 4, 10),
            amount: const Money(851), // diff 150 -> pass
          ),
          makeCandidate(
            key: 'high-pass',
            date: LocalDate(2026, 4, 10),
            amount: const Money(1151), // diff 150 -> pass
          ),
          makeCandidate(
            key: 'high-fail',
            date: LocalDate(2026, 4, 10),
            amount: const Money(1152), // diff 151 -> fail
          ),
        ],
      );
      expect(result.single.candidateKeys, ['high-pass', 'low-pass']);
    });

    test(
      'inexact single candidate within tolerance is listed but not preselected',
      () {
        final sub = makeSchedule(
          type: ScheduleType.subscription,
          amount: Money.fromRupees(100),
        );
        final item = makeItem(schedule: sub);
        final result = suggestExpectedMatches(
          items: [item],
          schedules: {sub.id: sub},
          candidates: [
            makeCandidate(
              key: 'slightly-more',
              date: LocalDate(2026, 4, 10),
              amount: Money.fromRupees(105),
            ),
          ],
        );
        expect(result.single.candidateKeys, ['slightly-more']);
        expect(result.single.preselectedKey, isNull);
      },
    );

    test('amounts near Money maximum do not overflow tolerance comparison', () {
      const huge = Money(_maxMoneyPaise);
      const smallDiff = Money(_maxMoneyPaise - 1);
      const muchSmaller = Money(_maxMoneyPaise ~/ 2);
      final hugeSub = makeSchedule(
        type: ScheduleType.subscription,
        amount: huge,
      );
      final item = makeItem(schedule: hugeSub);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {hugeSub.id: hugeSub},
        candidates: [
          makeCandidate(
            key: 'too-far',
            date: LocalDate(2026, 4, 10),
            amount: muchSmaller,
          ),
          makeCandidate(
            key: 'within-tol',
            date: LocalDate(2026, 4, 10),
            amount: smallDiff,
          ),
        ],
      );
      expect(result.single.candidateKeys, ['within-tol']);
      expect(result.single.preselectedKey, isNull);
    });
  });

  group('matchKey, salary/income, account, direction', () {
    test('matchKey requires equal payeeKey and rejects different or empty', () {
      final rent = makeSchedule(
        type: ScheduleType.rent,
        matchKey: 'Landlord',
        amount: Money.fromRupees(20000),
      );
      final item = makeItem(schedule: rent);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {rent.id: rent},
        candidates: [
          makeCandidate(
            key: 'empty-payee',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(20000),
            payeeKey: '',
          ),
          makeCandidate(
            key: 'other-payee',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(20000),
            payeeKey: 'other',
          ),
          makeCandidate(
            key: 'right-payee',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(20000),
            payeeKey: 'landlord',
          ),
        ],
      );
      expect(result.single.candidateKeys, ['right-payee']);
      expect(result.single.preselectedKey, 'right-payee');
    });

    test(
      'salary with very different amount fits and is preselected when alone',
      () {
        final salary = makeSchedule(
          type: ScheduleType.salary,
          matchKey: 'acme corp',
          amount: Money.fromRupees(100000),
        );
        final item = makeItem(schedule: salary);
        final result = suggestExpectedMatches(
          items: [item],
          schedules: {salary.id: salary},
          candidates: [
            makeCandidate(
              key: 'bonus-month',
              date: LocalDate(2026, 4, 10),
              amount: Money.fromRupees(250000),
              direction: EntryDirection.credit,
              payeeKey: 'acme corp',
            ),
          ],
        );
        expect(result.single.candidateKeys, ['bonus-month']);
        expect(result.single.preselectedKey, 'bonus-month');
      },
    );

    test('wrong account or wrong direction never fits', () {
      final sip = makeSchedule(
        accountId: 'bank-1',
        amount: Money.fromRupees(5000),
      );
      final item = makeItem(schedule: sip);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {sip.id: sip},
        candidates: [
          makeCandidate(
            key: 'wrong-acc',
            accountId: 'bank-2',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(5000),
            direction: EntryDirection.debit,
          ),
          makeCandidate(
            key: 'wrong-dir',
            accountId: 'bank-1',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(5000),
            direction: EntryDirection.credit,
          ),
        ],
      );
      expect(result, isEmpty);
    });
  });

  group('Ordering, ambiguity, exclusions, and status filtering', () {
    test(
      'orders candidates: exact amount first, then date distance, then key',
      () {
        final sub = makeSchedule(
          type: ScheduleType.subscription,
          dayOfMonth: 10,
          amount: Money.fromRupees(100),
        );
        final item = makeItem(schedule: sub, month: YearMonth(2026, 4));
        final result = suggestExpectedMatches(
          items: [item],
          schedules: {sub.id: sub},
          candidates: [
            makeCandidate(
              key: 'inexact-same-day',
              date: LocalDate(2026, 4, 10), // dist 0, inexact
              amount: Money.fromRupees(105),
            ),
            makeCandidate(
              key: 'exact-farther-b',
              date: LocalDate(2026, 4, 13), // dist 3, exact
              amount: Money.fromRupees(100),
            ),
            makeCandidate(
              key: 'exact-farther-a',
              date: LocalDate(2026, 4, 7), // dist 3, exact
              amount: Money.fromRupees(100),
            ),
            makeCandidate(
              key: 'exact-closer',
              date: LocalDate(2026, 4, 11), // dist 1, exact
              amount: Money.fromRupees(100),
            ),
          ],
        );
        expect(result.single.candidateKeys, [
          'exact-closer',
          'exact-farther-a',
          'exact-farther-b',
          'inexact-same-day',
        ]);
        expect(result.single.preselectedKey, isNull);
      },
    );

    test('one candidate fitting two items is preselected for neither', () {
      final s1 = makeSchedule(id: 's1', dayOfMonth: 5);
      final s2 = makeSchedule(id: 's2', dayOfMonth: 15);
      final item1 = makeItem(schedule: s1);
      final item2 = makeItem(schedule: s2);

      final result = suggestExpectedMatches(
        items: [item1, item2],
        schedules: {'s1': s1, 's2': s2},
        candidates: [
          makeCandidate(
            key: 'shared',
            date: LocalDate(2026, 4, 12), // +7 from s1, -3 from s2 -> fits both
            amount: Money.fromRupees(5000),
          ),
          makeCandidate(
            key: 'only-s2',
            date: LocalDate(2026, 4, 15), // +10 from s1 (out), 0 from s2 (fits)
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(result.length, 2);
      expect(result[0].scheduleId, 's1');
      expect(result[0].candidateKeys, ['shared']);
      expect(result[0].preselectedKey, isNull);

      expect(result[1].scheduleId, 's2');
      expect(result[1].candidateKeys, ['only-s2', 'shared']);
      expect(result[1].preselectedKey, isNull);

      // Symmetric 1-to-2 tie: single candidate per item, shared between both.
      final symmetric = suggestExpectedMatches(
        items: [item1, item2],
        schedules: {'s1': s1, 's2': s2},
        candidates: [
          makeCandidate(
            key: 'shared',
            date: LocalDate(2026, 4, 12),
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(symmetric.length, 2);
      expect(symmetric[0].preselectedKey, isNull);
      expect(symmetric[1].preselectedKey, isNull);
    });

    test('excludedKeys removes candidates and can resolve ambiguity', () {
      final sip = makeSchedule();
      final item = makeItem(schedule: sip);
      final result = suggestExpectedMatches(
        items: [item],
        schedules: {sip.id: sip},
        candidates: [
          makeCandidate(
            key: 'claimed',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(5000),
          ),
          makeCandidate(
            key: 'free',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(5000),
          ),
        ],
        excludedKeys: const {'claimed'},
      );
      expect(result.single.candidateKeys, ['free']);
      expect(result.single.preselectedKey, 'free');
    });

    test('ignores matched and skipped items and works for overdue items', () {
      final s1 = makeSchedule(id: 's1', dayOfMonth: 10);
      final s2 = makeSchedule(id: 's2', dayOfMonth: 10);
      final s3 = makeSchedule(id: 's3', dayOfMonth: 10);
      final matched = makeItem(
        schedule: s1,
        status: ExpectedStatus.matched,
        ledgerEntryId: 'e1',
      );
      final skipped = makeItem(schedule: s2, status: ExpectedStatus.skipped);
      final overdue = makeItem(schedule: s3, status: ExpectedStatus.overdue);

      final result = suggestExpectedMatches(
        items: [matched, skipped, overdue],
        schedules: {'s1': s1, 's2': s2, 's3': s3},
        candidates: [
          makeCandidate(
            key: 'c1',
            date: LocalDate(2026, 4, 10),
            amount: Money.fromRupees(5000),
          ),
        ],
      );
      expect(result.length, 1);
      expect(result.single.scheduleId, 's3');
      expect(result.single.preselectedKey, 'c1');
    });

    test('sorts suggestions by expectedDate, scheduleId, month and is deterministic', () {
      final sA = makeSchedule(
        id: 'a',
        dayOfMonth: 10,
        amount: Money.fromRupees(1000),
      );
      final sB = makeSchedule(
        id: 'b',
        dayOfMonth: 5,
        amount: Money.fromRupees(2000),
      );
      final sC = makeSchedule(
        id: 'c',
        dayOfMonth: 10,
        amount: Money.fromRupees(3000),
      );
      final items = [
        makeItem(schedule: sC, month: YearMonth(2026, 4)),
        makeItem(schedule: sA, month: YearMonth(2026, 4)),
        makeItem(schedule: sB, month: YearMonth(2026, 4)),
        makeItem(schedule: sA, month: YearMonth(2026, 3)),
      ];
      final candidates = [
        makeCandidate(
          key: 'k1',
          date: LocalDate(2026, 4, 10),
          amount: Money.fromRupees(1000),
        ),
        makeCandidate(
          key: 'k2',
          date: LocalDate(2026, 4, 5),
          amount: Money.fromRupees(2000),
        ),
        makeCandidate(
          key: 'k3',
          date: LocalDate(2026, 4, 10),
          amount: Money.fromRupees(3000),
        ),
        makeCandidate(
          key: 'k4',
          date: LocalDate(2026, 3, 10),
          amount: Money.fromRupees(1000),
        ),
      ];
      final schedules = {'a': sA, 'b': sB, 'c': sC};

      final baseline = suggestExpectedMatches(
        items: items,
        schedules: schedules,
        candidates: candidates,
      );
      expect(baseline.map((s) => '${s.month}:${s.scheduleId}').toList(), [
        '2026-03:a',
        '2026-04:b',
        '2026-04:a',
        '2026-04:c',
      ]);

      final rng = Random(99);
      for (var trial = 0; trial < 10; trial++) {
        final shuffledItems = List.of(items)..shuffle(rng);
        final shuffledCandidates = List.of(candidates)..shuffle(rng);
        final result = suggestExpectedMatches(
          items: shuffledItems,
          schedules: schedules,
          candidates: shuffledCandidates,
        );
        expect(
          result
              .map(
                (s) => (
                  s.scheduleId,
                  s.month,
                  s.candidateKeys.join('|'),
                  s.preselectedKey,
                ),
              )
              .toList(),
          baseline
              .map(
                (s) => (
                  s.scheduleId,
                  s.month,
                  s.candidateKeys.join('|'),
                  s.preselectedKey,
                ),
              )
              .toList(),
        );
      }
    });
  });

  group('linked transfer candidates (NA-1)', () {
    final day = LocalDate(2026, 4, 10);
    final amount = Money.fromRupees(5000);

    List<ExpectedMatchSuggestion> run(
      RecurringSchedule schedule,
      MatchCandidate candidate,
    ) => suggestExpectedMatches(
      items: [makeItem(schedule: schedule)],
      schedules: {schedule.id: schedule},
      candidates: [candidate],
    );

    MatchCandidate linked(String counter) => makeCandidate(
      key: 'move',
      date: day,
      amount: amount,
      linkedCounterAccountId: counter,
    );

    test('fits the EMI of the same loan and is preselected when unique', () {
      final emi = makeSchedule(
        type: ScheduleType.emi,
        counterAccountId: 'loan-1',
      );
      final only = run(emi, linked('loan-1')).single;
      expect(only.candidateKeys, ['move']);
      expect(only.preselectedKey, 'move');
    });

    test('does not fit an EMI of a different loan', () {
      final emi = makeSchedule(
        type: ScheduleType.emi,
        counterAccountId: 'loan-1',
      );
      expect(run(emi, linked('loan-2')), isEmpty);
    });

    test('does not fit rent, SIP or other schedules', () {
      for (final type in [
        ScheduleType.rent,
        ScheduleType.sip,
        ScheduleType.other,
      ]) {
        expect(
          run(makeSchedule(type: type), linked('loan-1')),
          isEmpty,
          reason: type.name,
        );
      }
    });

    test('an unlinked candidate is unchanged for every type', () {
      final plain = makeCandidate(key: 'plain', date: day, amount: amount);
      for (final schedule in [
        makeSchedule(type: ScheduleType.rent),
        makeSchedule(type: ScheduleType.sip),
        makeSchedule(type: ScheduleType.emi, counterAccountId: 'loan-1'),
      ]) {
        expect(run(schedule, plain).single.candidateKeys, ['plain']);
      }
    });

    test('the constructor refuses a blank or same-account counter', () {
      for (final bad in ['  ', 'bank-1']) {
        expect(
          () => MatchCandidate(
            key: 'k',
            accountId: 'bank-1',
            date: day,
            amount: amount,
            direction: EntryDirection.debit,
            payeeKey: '',
            linkedCounterAccountId: bad,
          ),
          throwsArgumentError,
          reason: bad,
        );
      }
    });
  });
}
