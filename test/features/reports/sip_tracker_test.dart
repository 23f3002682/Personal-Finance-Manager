import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/expected.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/domain/sip_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

final _jan = YearMonth(2024, 1);
final _from = _jan;
final _to = YearMonth(2024, 6);

RecurringSchedule _schedule(
  String id,
  ScheduleType type, {
  String? holding,
  bool active = true,
}) => RecurringSchedule(
  id: id,
  name: 'Name $id',
  type: type,
  dayOfMonth: 5,
  accountId: 'bank',
  holdingId: holding,
  startMonth: _jan,
  active: active,
  changes: [ScheduleChange(effectiveMonth: _jan, amount: Money(2500000))],
);

ExpectedItem _item(
  String scheduleId,
  int monthOffset,
  ExpectedStatus status, {
  int paise = 2500000,
  bool differs = false,
}) {
  final month = _jan.addMonths(monthOffset);
  return ExpectedItem(
    scheduleId: scheduleId,
    month: month,
    expectedDate: month.firstDay.addDays(4),
    amount: Money(paise),
    direction: EntryDirection.debit,
    status: status,
    ledgerEntryId: status == ExpectedStatus.matched ? 'e$monthOffset' : null,
    amountDiffers: differs,
  );
}

SipTracker _build(
  List<RecurringSchedule> schedules,
  List<ExpectedItem> items, [
  List<String> archived = const [],
]) => buildSipTracker(
  from: _from,
  to: _to,
  schedules: schedules,
  items: items,
  archivedAccountScheduleIds: archived,
);

void main() {
  test('counts every status, amount differences and the expected total', () {
    final t = _build(
      [_schedule('s1', ScheduleType.sip, holding: 'h1')],
      [
        // Deliberately out of month order: the track sorts by month.
        _item('s1', 4, ExpectedStatus.overdue),
        _item('s1', 0, ExpectedStatus.matched),
        _item('s1', 1, ExpectedStatus.matched, paise: 3000000, differs: true),
        _item('s1', 2, ExpectedStatus.skipped),
        _item('s1', 3, ExpectedStatus.pending),
        _item('s1', 5, ExpectedStatus.overdue),
      ],
    );
    final s = t.schedules.single;
    expect(s.scheduleId, 's1');
    expect(s.holdingId, 'h1');
    expect(s.active, isTrue);
    expect(s.matched, 2);
    expect(s.skipped, 1);
    expect(s.pending, 1);
    expect(s.overdue, 2);
    expect(s.amountDiffers, 1);
    expect(s.expectedTotal.paise, 2500000 * 5 + 3000000);
    expect([for (final i in s.items) i.month.month], [1, 2, 3, 4, 5, 6]);
    expect(t.from, _from);
    expect(t.to, _to);
  });

  test('non-SIP schedules are dropped, SIPs without items are not listed', () {
    final t = _build(
      [
        _schedule('rent', ScheduleType.rent),
        _schedule('sip-b', ScheduleType.sip),
        _schedule('sip-a', ScheduleType.sip),
        _schedule('sip-none', ScheduleType.sip),
      ],
      [
        _item('rent', 0, ExpectedStatus.matched),
        _item('sip-b', 0, ExpectedStatus.pending),
        _item('sip-a', 0, ExpectedStatus.pending),
      ],
    );
    expect([for (final s in t.schedules) s.scheduleId], ['sip-a', 'sip-b']);
    expect(t.schedules.last.holdingId, isNull);
  });

  test('expectedTotal beyond 64 bits → ReportException(overflow)', () {
    const big = 5000000000000000000;
    expect(
      () => _build(
        [_schedule('s', ScheduleType.sip)],
        [
          _item('s', 0, ExpectedStatus.pending, paise: big),
          _item('s', 1, ExpectedStatus.pending, paise: big),
        ],
      ),
      throwsA(
        isA<ReportException>().having(
          (e) => e.code,
          'code',
          ReportErrorCode.overflow,
        ),
      ),
    );
  });

  test('an inactive schedule reports active false', () {
    final t = _build(
      [_schedule('s', ScheduleType.sip, active: false)],
      [_item('s', 0, ExpectedStatus.skipped)],
    );
    expect(t.schedules.single.active, isFalse);
  });

  test('an item of an unknown schedule is a StateError', () {
    expect(
      () => _build(
        [_schedule('s', ScheduleType.sip)],
        [_item('ghost', 0, ExpectedStatus.pending)],
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('archived ids are restricted to SIPs, in the given order', () {
    final t = _build(
      [
        _schedule('sip-2', ScheduleType.sip),
        _schedule('rent', ScheduleType.rent),
        _schedule('sip-1', ScheduleType.sip),
      ],
      [],
      ['sip-2', 'rent', 'unknown', 'sip-1'],
    );
    expect(t.archivedAccountScheduleIds, ['sip-2', 'sip-1']);
    expect(t.schedules, isEmpty);
  });

  test('no input gives an empty tracker', () {
    final t = _build([], []);
    expect(t.schedules, isEmpty);
    expect(t.archivedAccountScheduleIds, isEmpty);
  });
}
