import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/recurring/domain/schedule_effect.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = YearMonth(2026, 4);

  RecurringSchedule schedule(ScheduleType type) {
    final income = type == ScheduleType.salary || type == ScheduleType.income;
    final noCategory = type == ScheduleType.sip || type == ScheduleType.emi;
    return RecurringSchedule(
      id: 's-${type.name}',
      name: type.name,
      type: type,
      dayOfMonth: 5,
      accountId: 'acc-bank',
      counterAccountId: type == ScheduleType.emi ? 'acc-loan' : null,
      categoryId: noCategory ? null : (income ? 'cat-inc' : 'cat-exp'),
      incomeSourceId: income ? 'src-job' : null,
      matchKey: income ? 'acme' : null,
      startMonth: start,
      changes: [ScheduleChange(effectiveMonth: start, amount: Money(100))],
    );
  }

  test('every schedule type has an effect', () {
    final expected = <ScheduleType, ScheduleEffect>{
      ScheduleType.sip: const ClassifyAs(kind: TransactionKind.investment),
      ScheduleType.salary: const ClassifyAs(
        kind: TransactionKind.income,
        categoryId: 'cat-inc',
        incomeSourceId: 'src-job',
      ),
      ScheduleType.income: const ClassifyAs(
        kind: TransactionKind.income,
        categoryId: 'cat-inc',
        incomeSourceId: 'src-job',
      ),
      ScheduleType.emi: const RecordOnly(),
      ScheduleType.rent: const ClassifyAs(
        kind: TransactionKind.expense,
        categoryId: 'cat-exp',
      ),
      ScheduleType.insurance: const ClassifyAs(
        kind: TransactionKind.expense,
        categoryId: 'cat-exp',
      ),
      ScheduleType.subscription: const ClassifyAs(
        kind: TransactionKind.expense,
        categoryId: 'cat-exp',
      ),
      ScheduleType.other: const ClassifyAs(
        kind: TransactionKind.expense,
        categoryId: 'cat-exp',
      ),
    };
    expect(expected.keys.toSet(), ScheduleType.values.toSet());
    for (final MapEntry(key: type, value: want) in expected.entries) {
      final got = scheduleEffect(schedule(type));
      switch ((want, got)) {
        case (final ClassifyAs w, final ClassifyAs g):
          expect(g.kind, w.kind, reason: type.name);
          expect(g.categoryId, w.categoryId, reason: type.name);
          expect(g.incomeSourceId, w.incomeSourceId, reason: type.name);
        case (RecordOnly(), RecordOnly()):
          break;
        default:
          fail('${type.name}: wrong effect ${got.runtimeType}');
      }
    }
  });

  test('a schedule without a category gives no category', () {
    final s = RecurringSchedule(
      id: 's-rent',
      name: 'Rent',
      type: ScheduleType.rent,
      dayOfMonth: 5,
      accountId: 'acc-bank',
      startMonth: start,
      changes: [ScheduleChange(effectiveMonth: start, amount: Money(100))],
    );
    final effect = scheduleEffect(s) as ClassifyAs;
    expect(effect.kind, TransactionKind.expense);
    expect(effect.categoryId, isNull);
    expect(effect.incomeSourceId, isNull);
  });
}
