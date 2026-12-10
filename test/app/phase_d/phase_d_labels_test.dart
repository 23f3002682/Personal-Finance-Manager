import 'package:expense_manager/app/phase_d/phase_d_labels.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('schedule types read as words or acronyms, never raw enum names', () {
    expect(scheduleTypeLabel(ScheduleType.sip), 'SIP');
    expect(scheduleTypeLabel(ScheduleType.emi), 'EMI');
    expect(scheduleTypeLabel(ScheduleType.salary), 'Salary');
    expect(scheduleTypeLabel(ScheduleType.subscription), 'Subscription');
    for (final t in ScheduleType.values) {
      expect(scheduleTypeLabel(t), isNot(t.name));
    }
  });

  test('income source types and directions are capitalised', () {
    expect(incomeSourceTypeLabel(IncomeSourceType.interest), 'Interest');
    expect(incomeSourceTypeLabel(IncomeSourceType.rent), 'Rent');
    expect(entryDirectionLabel(EntryDirection.debit), 'Debit');
    expect(entryDirectionLabel(EntryDirection.credit), 'Credit');
  });
}
