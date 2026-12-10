import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/rules/domain/payee.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final jan2026 = YearMonth(2026, 1);
  final mar2026 = YearMonth(2026, 3);
  final jun2026 = YearMonth(2026, 6);

  RecurringSchedule buildSchedule({
    String id = 'sched-1',
    String name = 'Monthly SIP',
    ScheduleType type = ScheduleType.sip,
    int dayOfMonth = 10,
    String accountId = 'bank-1',
    String? counterAccountId,
    String? categoryId = 'cat-inv',
    String? incomeSourceId,
    String? matchKey,
    int? amountToleranceBp,
    YearMonth? startMonth,
    YearMonth? endMonth,
    bool active = true,
    List<ScheduleChange>? changes,
  }) {
    final start = startMonth ?? jan2026;
    return RecurringSchedule(
      id: id,
      name: name,
      type: type,
      dayOfMonth: dayOfMonth,
      accountId: accountId,
      counterAccountId: counterAccountId,
      categoryId: categoryId,
      incomeSourceId: incomeSourceId,
      matchKey: matchKey,
      amountToleranceBp: amountToleranceBp,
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

  group('ScheduleChange', () {
    test('accepts positive amount and rejects zero or negative', () {
      final valid = ScheduleChange(
        effectiveMonth: jan2026,
        amount: const Money(1),
      );
      expect(valid.effectiveMonth, jan2026);
      expect(valid.amount, const Money(1));

      expect(
        () => ScheduleChange(effectiveMonth: jan2026, amount: Money.zero),
        throwsArgumentError,
      );
      expect(
        () => ScheduleChange(effectiveMonth: jan2026, amount: const Money(-1)),
        throwsArgumentError,
      );
    });
  });

  group('RecurringSchedule validation', () {
    test('rejects blank id, name, accountId, and optional ids', () {
      for (final blank in ['', '   ', '\t\n']) {
        expect(() => buildSchedule(id: blank), throwsArgumentError);
        expect(() => buildSchedule(name: blank), throwsArgumentError);
        expect(() => buildSchedule(accountId: blank), throwsArgumentError);
        expect(() => buildSchedule(categoryId: blank), throwsArgumentError);
        expect(
          () => buildSchedule(
            type: ScheduleType.salary,
            matchKey: 'acme',
            categoryId: 'cat-inc',
            incomeSourceId: blank,
          ),
          throwsArgumentError,
        );
        expect(
          () => buildSchedule(type: ScheduleType.emi, counterAccountId: blank),
          throwsArgumentError,
        );
      }
    });

    test('validates dayOfMonth 1..31', () {
      expect(buildSchedule(dayOfMonth: 1).dayOfMonth, 1);
      expect(buildSchedule(dayOfMonth: 31).dayOfMonth, 31);
      expect(() => buildSchedule(dayOfMonth: 0), throwsArgumentError);
      expect(() => buildSchedule(dayOfMonth: -1), throwsArgumentError);
      expect(() => buildSchedule(dayOfMonth: 32), throwsArgumentError);
    });

    test('validates amountToleranceBp 0..10000', () {
      expect(buildSchedule(amountToleranceBp: 0).amountToleranceBp, 0);
      expect(buildSchedule(amountToleranceBp: 10000).amountToleranceBp, 10000);
      expect(() => buildSchedule(amountToleranceBp: -1), throwsArgumentError);
      expect(
        () => buildSchedule(amountToleranceBp: 10001),
        throwsArgumentError,
      );
    });

    test('rejects endMonth before startMonth and allows equal', () {
      expect(
        buildSchedule(startMonth: mar2026, endMonth: mar2026).endMonth,
        mar2026,
      );
      expect(
        () => buildSchedule(startMonth: mar2026, endMonth: jan2026),
        throwsArgumentError,
      );
    });

    test('rejects empty changes', () {
      expect(() => buildSchedule(changes: []), throwsArgumentError);
    });

    test('rejects duplicate change months', () {
      expect(
        () => buildSchedule(
          changes: [
            ScheduleChange(effectiveMonth: jan2026, amount: const Money(100)),
            ScheduleChange(effectiveMonth: jan2026, amount: const Money(200)),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('rejects earliest change not equal to startMonth', () {
      expect(
        () => buildSchedule(
          startMonth: jan2026,
          changes: [
            ScheduleChange(
              effectiveMonth: YearMonth(2025, 12),
              amount: const Money(100),
            ),
            ScheduleChange(effectiveMonth: jan2026, amount: const Money(200)),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => buildSchedule(
          startMonth: jan2026,
          changes: [
            ScheduleChange(effectiveMonth: mar2026, amount: const Money(100)),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('rejects change after endMonth', () {
      expect(
        () => buildSchedule(
          startMonth: jan2026,
          endMonth: mar2026,
          changes: [
            ScheduleChange(effectiveMonth: jan2026, amount: const Money(100)),
            ScheduleChange(effectiveMonth: jun2026, amount: const Money(200)),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('validates and normalizes matchKey', () {
      final schedule = buildSchedule(matchKey: '  HDFC-SIP  ');
      expect(schedule.matchKey, 'hdfc-sip');

      expect(() => buildSchedule(matchKey: ''), throwsArgumentError);
      expect(() => buildSchedule(matchKey: '   \t '), throwsArgumentError);
    });

    test('stores the match key as a payee key', () {
      final schedule = buildSchedule(
        type: ScheduleType.salary,
        matchKey: 'UPI/ACME  Tech',
      );
      expect(schedule.matchKey, normalizePayee('UPI/ACME  Tech'));
      expect(schedule.matchKey, 'acme tech');
      // A key that is only a payment-rail prefix normalises to nothing.
      expect(() => buildSchedule(matchKey: 'UPI/'), throwsArgumentError);
    });

    test('requires matchKey for salary and income', () {
      expect(
        () => buildSchedule(type: ScheduleType.salary, matchKey: null),
        throwsArgumentError,
      );
      expect(
        () => buildSchedule(type: ScheduleType.income, matchKey: null),
        throwsArgumentError,
      );
      expect(
        buildSchedule(
          type: ScheduleType.salary,
          matchKey: 'Acme Corp',
        ).matchKey,
        'acme corp',
      );
      expect(
        buildSchedule(type: ScheduleType.income, matchKey: 'Tenant').matchKey,
        'tenant',
      );
    });

    test('enforces counterAccountId rules for emi and non-emi', () {
      expect(
        () => buildSchedule(type: ScheduleType.emi, counterAccountId: null),
        throwsArgumentError,
      );
      expect(
        () => buildSchedule(
          type: ScheduleType.emi,
          accountId: 'bank-1',
          counterAccountId: 'bank-1',
        ),
        throwsArgumentError,
      );
      expect(
        buildSchedule(
          type: ScheduleType.emi,
          accountId: 'bank-1',
          counterAccountId: 'loan-1',
        ).counterAccountId,
        'loan-1',
      );

      for (final type in ScheduleType.values) {
        if (type == ScheduleType.emi) continue;
        expect(
          () => buildSchedule(
            type: type,
            matchKey: type == ScheduleType.salary || type == ScheduleType.income
                ? 'payer'
                : null,
            counterAccountId: 'other-acc',
          ),
          throwsArgumentError,
        );
      }
    });

    test('allows incomeSourceId only for salary and income', () {
      expect(
        buildSchedule(
          type: ScheduleType.salary,
          matchKey: 'employer',
          incomeSourceId: 'src-1',
        ).incomeSourceId,
        'src-1',
      );
      expect(
        buildSchedule(
          type: ScheduleType.income,
          matchKey: 'client',
          incomeSourceId: 'src-2',
        ).incomeSourceId,
        'src-2',
      );

      for (final type in ScheduleType.values) {
        if (type == ScheduleType.salary || type == ScheduleType.income) {
          continue;
        }
        expect(
          () => buildSchedule(
            type: type,
            counterAccountId: type == ScheduleType.emi ? 'loan-1' : null,
            incomeSourceId: 'src-1',
          ),
          throwsArgumentError,
        );
      }
    });

    test('allows holdingId only for sip and refuses a blank one', () {
      RecurringSchedule withHolding(ScheduleType type, String? holdingId) =>
          RecurringSchedule(
            id: 'sched-h',
            name: 'Schedule',
            type: type,
            dayOfMonth: 10,
            accountId: 'bank-1',
            counterAccountId: type == ScheduleType.emi ? 'loan-1' : null,
            matchKey: type == ScheduleType.salary || type == ScheduleType.income
                ? 'employer'
                : null,
            holdingId: holdingId,
            startMonth: jan2026,
            changes: [
              ScheduleChange(
                effectiveMonth: jan2026,
                amount: Money.fromRupees(5000),
              ),
            ],
          );

      expect(withHolding(ScheduleType.sip, 'hold-1').holdingId, 'hold-1');
      expect(withHolding(ScheduleType.sip, null).holdingId, isNull);
      expect(buildSchedule().holdingId, isNull);
      for (final blank in ['', '   ']) {
        expect(
          () => withHolding(ScheduleType.sip, blank),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Holding id must not be blank.',
            ),
          ),
        );
      }
      for (final type in ScheduleType.values) {
        if (type == ScheduleType.sip) continue;
        expect(withHolding(type, null).holdingId, isNull);
        expect(
          () => withHolding(type, 'hold-1'),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Only SIP schedules can name a holding.',
            ),
          ),
          reason: type.name,
        );
      }
    });

    test('error messages never leak name or matchKey', () {
      const secretName = 'SecretEmployerPlan';
      const secretKey = 'secret_upi@bank';
      try {
        buildSchedule(name: secretName, dayOfMonth: 99);
        fail('Expected ArgumentError');
      } on ArgumentError catch (error) {
        expect(error.toString(), isNot(contains(secretName)));
      }
      try {
        buildSchedule(
          type: ScheduleType.emi,
          matchKey: secretKey,
          counterAccountId: null,
        );
        fail('Expected ArgumentError');
      } on ArgumentError catch (error) {
        expect(error.toString(), isNot(contains(secretKey)));
      }
    });
  });

  group('RecurringSchedule properties and tolerances', () {
    test('direction is credit for salary/income and debit for all others', () {
      for (final type in ScheduleType.values) {
        final schedule = buildSchedule(
          type: type,
          matchKey: type == ScheduleType.salary || type == ScheduleType.income
              ? 'payer'
              : null,
          counterAccountId: type == ScheduleType.emi ? 'loan-1' : null,
        );
        final expectedDirection =
            (type == ScheduleType.salary || type == ScheduleType.income)
            ? EntryDirection.credit
            : EntryDirection.debit;
        expect(schedule.direction, expectedDirection);
      }
    });

    test('matchesByAmount is false for salary/income and true otherwise', () {
      for (final type in ScheduleType.values) {
        final schedule = buildSchedule(
          type: type,
          matchKey: type == ScheduleType.salary || type == ScheduleType.income
              ? 'payer'
              : null,
          counterAccountId: type == ScheduleType.emi ? 'loan-1' : null,
        );
        expect(
          schedule.matchesByAmount,
          type != ScheduleType.salary && type != ScheduleType.income,
        );
      }
    });

    test('defaultToleranceBp is 1500 for subscription and 0 otherwise', () {
      for (final type in ScheduleType.values) {
        expect(
          RecurringSchedule.defaultToleranceBp(type),
          type == ScheduleType.subscription ? 1500 : 0,
        );
      }
      expect(
        buildSchedule(type: ScheduleType.subscription).amountToleranceBp,
        1500,
      );
      expect(
        buildSchedule(
          type: ScheduleType.subscription,
          amountToleranceBp: 0,
        ).amountToleranceBp,
        0,
      );
      expect(buildSchedule(type: ScheduleType.sip).amountToleranceBp, 0);
    });
  });

  group('RecurringSchedule.expectedDate', () {
    test('clamps day 29, 30, 31 in February of leap and non-leap years', () {
      for (final day in [29, 30, 31]) {
        final schedule = buildSchedule(dayOfMonth: day);
        expect(
          schedule.expectedDate(YearMonth(2024, 2)),
          LocalDate(2024, 2, 29),
        );
        expect(
          schedule.expectedDate(YearMonth(2025, 2)),
          LocalDate(2025, 2, 28),
        );
        expect(
          schedule.expectedDate(YearMonth(2100, 2)),
          LocalDate(2100, 2, 28),
        );
        expect(
          schedule.expectedDate(YearMonth(2000, 2)),
          LocalDate(2000, 2, 29),
        );
      }
    });

    test('clamps day 31 in 30-day months and keeps 31 in 31-day months', () {
      final schedule = buildSchedule(dayOfMonth: 31);
      for (final m in [4, 6, 9, 11]) {
        expect(
          schedule.expectedDate(YearMonth(2026, m)),
          LocalDate(2026, m, 30),
        );
      }
      for (final m in [1, 3, 5, 7, 8, 10]) {
        expect(
          schedule.expectedDate(YearMonth(2026, m)),
          LocalDate(2026, m, 31),
        );
      }
      expect(
        schedule.expectedDate(YearMonth(2026, 12)),
        LocalDate(2026, 12, 31),
      );
    });

    test('handles day 1 across all months', () {
      final schedule = buildSchedule(dayOfMonth: 1);
      expect(schedule.expectedDate(YearMonth(2026, 2)), LocalDate(2026, 2, 1));
      expect(
        schedule.expectedDate(YearMonth(2026, 12)),
        LocalDate(2026, 12, 1),
      );
    });
  });

  group('RecurringSchedule.amountFor and changes', () {
    test('sorts unsorted changes and returns unmodifiable list', () {
      final inputChanges = [
        ScheduleChange(effectiveMonth: jun2026, amount: Money.fromRupees(7000)),
        ScheduleChange(effectiveMonth: jan2026, amount: Money.fromRupees(5000)),
        ScheduleChange(effectiveMonth: mar2026, amount: Money.fromRupees(6000)),
      ];
      final schedule = buildSchedule(
        startMonth: jan2026,
        changes: inputChanges,
      );
      inputChanges.clear();

      expect(schedule.changes.map((c) => c.effectiveMonth).toList(), [
        jan2026,
        mar2026,
        jun2026,
      ]);
      expect(
        () => schedule.changes.add(
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 8),
            amount: Money.fromRupees(8000),
          ),
        ),
        throwsUnsupportedError,
      );
    });

    test('throws before startMonth and returns latest <= month otherwise', () {
      final schedule = buildSchedule(
        startMonth: jan2026,
        endMonth: YearMonth(2026, 8),
        changes: [
          ScheduleChange(
            effectiveMonth: jan2026,
            amount: Money.fromRupees(5000),
          ),
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 4),
            amount: Money.fromRupees(6000),
          ),
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 7),
            amount: Money.fromRupees(7500),
          ),
        ],
      );

      expect(
        () => schedule.amountFor(YearMonth(2025, 12)),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Month is before the schedule starts.',
          ),
        ),
      );
      expect(schedule.amountFor(jan2026), Money.fromRupees(5000));
      expect(schedule.amountFor(YearMonth(2026, 3)), Money.fromRupees(5000));
      expect(schedule.amountFor(YearMonth(2026, 4)), Money.fromRupees(6000));
      expect(schedule.amountFor(YearMonth(2026, 6)), Money.fromRupees(6000));
      expect(schedule.amountFor(YearMonth(2026, 7)), Money.fromRupees(7500));
      // After endMonth still answers.
      expect(schedule.amountFor(YearMonth(2026, 12)), Money.fromRupees(7500));
    });
  });

  group('RecurringSchedule.coversMonth', () {
    test('respects inclusive startMonth/endMonth and ignores active', () {
      final bounded = buildSchedule(
        startMonth: YearMonth(2026, 2),
        endMonth: YearMonth(2026, 4),
        active: false,
        changes: [
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 2),
            amount: Money.fromRupees(1000),
          ),
        ],
      );
      expect(bounded.coversMonth(YearMonth(2026, 1)), isFalse);
      expect(bounded.coversMonth(YearMonth(2026, 2)), isTrue);
      expect(bounded.coversMonth(YearMonth(2026, 3)), isTrue);
      expect(bounded.coversMonth(YearMonth(2026, 4)), isTrue);
      expect(bounded.coversMonth(YearMonth(2026, 5)), isFalse);

      final openEnded = buildSchedule(
        startMonth: YearMonth(2026, 2),
        changes: [
          ScheduleChange(
            effectiveMonth: YearMonth(2026, 2),
            amount: Money.fromRupees(1000),
          ),
        ],
      );
      expect(openEnded.coversMonth(YearMonth(2026, 1)), isFalse);
      expect(openEnded.coversMonth(YearMonth(2026, 2)), isTrue);
      expect(openEnded.coversMonth(YearMonth(2035, 12)), isTrue);
    });
  });
}
