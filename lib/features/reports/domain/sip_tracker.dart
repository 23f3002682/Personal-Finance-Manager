import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../recurring/domain/expected.dart';
import '../../recurring/domain/schedule.dart';
import 'facts.dart';

/// One SIP schedule's expected months over the tracked range.
final class SipScheduleTrack {
  /// Creates a track; [items] is copied unmodifiable.
  SipScheduleTrack({
    required this.scheduleId,
    required this.holdingId,
    required this.active,
    required List<ExpectedItem> items,
    required this.matched,
    required this.skipped,
    required this.pending,
    required this.overdue,
    required this.amountDiffers,
    required this.expectedTotal,
  }) : items = List.unmodifiable(items);

  /// The schedule.
  final String scheduleId;

  /// The holding the SIP buys, if linked.
  final String? holdingId;

  /// Whether the schedule is active.
  final bool active;

  /// The schedule's items, by month.
  final List<ExpectedItem> items;

  /// Months matched to an entry.
  final int matched;

  /// Months skipped.
  final int skipped;

  /// Months still pending.
  final int pending;

  /// Months overdue.
  final int overdue;

  /// Matched months whose amount differs from the expected one.
  final int amountDiffers;

  /// Sum of every item's expected amount.
  final Money expectedTotal;
}

/// The SIP tracker of a month range.
final class SipTracker {
  /// Creates a tracker; the lists are copied unmodifiable.
  SipTracker({
    required this.from,
    required this.to,
    required List<SipScheduleTrack> schedules,
    required List<String> archivedAccountScheduleIds,
  }) : schedules = List.unmodifiable(schedules),
       archivedAccountScheduleIds = List.unmodifiable(
         archivedAccountScheduleIds,
       );

  /// First month tracked.
  final YearMonth from;

  /// Last month tracked.
  final YearMonth to;

  /// SIP schedules with items in range, by id.
  final List<SipScheduleTrack> schedules;

  /// Active SIP schedules left out because an account is archived.
  final List<String> archivedAccountScheduleIds;
}

/// Builds the tracker from the schedules and the computed expected [items].
SipTracker buildSipTracker({
  required YearMonth from,
  required YearMonth to,
  required List<RecurringSchedule> schedules,
  required List<ExpectedItem> items,
  required List<String> archivedAccountScheduleIds,
}) {
  final byId = {for (final s in schedules) s.id: s};
  final grouped = <String, List<ExpectedItem>>{};
  for (final item in items) {
    final schedule = byId[item.scheduleId];
    if (schedule == null) throw StateError('Invalid schedule row');
    if (schedule.type != ScheduleType.sip) continue;
    grouped.putIfAbsent(item.scheduleId, () => []).add(item);
  }
  final ids = grouped.keys.toList()..sort();
  return SipTracker(
    from: from,
    to: to,
    schedules: [for (final id in ids) _track(byId[id]!, grouped[id]!)],
    archivedAccountScheduleIds: [
      for (final id in archivedAccountScheduleIds)
        if (byId[id]?.type == ScheduleType.sip) id,
    ],
  );
}

SipScheduleTrack _track(RecurringSchedule schedule, List<ExpectedItem> items) {
  final sorted = [...items]..sort((a, b) => a.month.compareTo(b.month));
  var matched = 0;
  var skipped = 0;
  var pending = 0;
  var overdue = 0;
  for (final item in sorted) {
    switch (item.status) {
      case ExpectedStatus.matched:
        matched++;
      case ExpectedStatus.skipped:
        skipped++;
      case ExpectedStatus.pending:
        pending++;
      case ExpectedStatus.overdue:
        overdue++;
    }
  }
  return SipScheduleTrack(
    scheduleId: schedule.id,
    holdingId: schedule.holdingId,
    active: schedule.active,
    items: sorted,
    matched: matched,
    skipped: skipped,
    pending: pending,
    overdue: overdue,
    amountDiffers: sorted.where((item) => item.amountDiffers).length,
    expectedTotal: reportSum(sorted.map((item) => item.amount)),
  );
}
