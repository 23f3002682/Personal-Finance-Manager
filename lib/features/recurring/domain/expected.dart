import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'schedule.dart';

/// Maximum inclusive range length (10 years) accepted by [expectedItems].
const _maxRangeMonths = 120;

/// Number of days after expected date before a pending item becomes overdue.
const _overdueAfterDays = 7;

/// Computed state of a schedule for a single calendar month.
enum ExpectedStatus { pending, overdue, matched, skipped }

/// Recorded resolution (matched entry or skip) for one schedule-month.
final class ExpectedOutcome {
  /// Creates a validated outcome; [matchedAmount] is required iff [ledgerEntryId] is set.
  ExpectedOutcome({
    required this.scheduleId,
    required this.month,
    this.ledgerEntryId,
    this.matchedAmount,
  }) {
    if (scheduleId.trim().isEmpty) {
      throw ArgumentError('Schedule id must not be blank.');
    }
    if (ledgerEntryId != null) {
      if (ledgerEntryId!.trim().isEmpty) {
        throw ArgumentError('Ledger entry id must not be blank.');
      }
      if (matchedAmount == null || !matchedAmount!.isPositive) {
        throw ArgumentError(
          'Matched outcome requires a positive matchedAmount.',
        );
      }
    } else if (matchedAmount != null) {
      throw ArgumentError('Skipped outcome must not have a matchedAmount.');
    }
  }

  /// Identifier of the schedule this outcome belongs to.
  final String scheduleId;

  /// Calendar month resolved by this outcome.
  final YearMonth month;

  /// Matched ledger entry id, or null when the month was skipped.
  final String? ledgerEntryId;

  /// Actual amount of the matched entry; null when skipped.
  final Money? matchedAmount;
}

/// Computed expectation for one schedule in one calendar month.
final class ExpectedItem {
  /// Creates an expected item snapshot.
  const ExpectedItem({
    required this.scheduleId,
    required this.month,
    required this.expectedDate,
    required this.amount,
    required this.direction,
    required this.status,
    this.ledgerEntryId,
    required this.amountDiffers,
  });

  /// Identifier of the owning schedule.
  final String scheduleId;

  /// Calendar month of this expectation.
  final YearMonth month;

  /// Scheduled date within [month].
  final LocalDate expectedDate;

  /// Expected schedule amount for [month].
  final Money amount;

  /// Expected cash-flow direction.
  final EntryDirection direction;

  /// Current status derived from outcomes, schedule activity, and reference date.
  final ExpectedStatus status;

  /// Matched ledger entry id when [status] is [ExpectedStatus.matched].
  final String? ledgerEntryId;

  /// True when matched with an amount different from [amount].
  final bool amountDiffers;
}

/// Computes expected items for [schedules] across [from]..[to] inclusive as of [today].
List<ExpectedItem> expectedItems({
  required List<RecurringSchedule> schedules,
  required List<ExpectedOutcome> outcomes,
  required YearMonth from,
  required YearMonth to,
  required LocalDate today,
}) {
  if (from.isAfter(to)) {
    throw ArgumentError('Range start month must not be after end month.');
  }
  final monthCount = to.monthsSince(from) + 1;
  if (monthCount > _maxRangeMonths) {
    throw ArgumentError('Range must not exceed $_maxRangeMonths months.');
  }

  final scheduleById = <String, RecurringSchedule>{};
  for (final schedule in schedules) {
    if (scheduleById.containsKey(schedule.id)) {
      throw ArgumentError('Duplicate schedule id.');
    }
    scheduleById[schedule.id] = schedule;
  }

  final outcomesByKey = <(String, YearMonth), ExpectedOutcome>{};
  for (final outcome in outcomes) {
    if (!scheduleById.containsKey(outcome.scheduleId)) {
      throw ArgumentError('Outcome references an unknown schedule.');
    }
    final key = (outcome.scheduleId, outcome.month);
    if (outcomesByKey.containsKey(key)) {
      throw ArgumentError('Duplicate outcome for schedule and month.');
    }
    outcomesByKey[key] = outcome;
  }

  final items = <ExpectedItem>[];
  for (var offset = 0; offset < monthCount; offset++) {
    final month = from.addMonths(offset);
    for (final schedule in schedules) {
      final outcome = outcomesByKey[(schedule.id, month)];
      if (outcome != null) {
        items.add(_buildFromOutcome(schedule, month, outcome));
        continue;
      }
      if (!schedule.active || !schedule.coversMonth(month)) {
        continue;
      }
      final date = schedule.expectedDate(month);
      final status = today.differenceInDays(date) > _overdueAfterDays
          ? ExpectedStatus.overdue
          : ExpectedStatus.pending;
      items.add(
        ExpectedItem(
          scheduleId: schedule.id,
          month: month,
          expectedDate: date,
          amount: schedule.amountFor(month),
          direction: schedule.direction,
          status: status,
          ledgerEntryId: null,
          amountDiffers: false,
        ),
      );
    }
  }

  items.sort((a, b) {
    final dateCmp = a.expectedDate.compareTo(b.expectedDate);
    if (dateCmp != 0) return dateCmp;
    final idCmp = a.scheduleId.compareTo(b.scheduleId);
    if (idCmp != 0) return idCmp;
    return a.month.compareTo(b.month);
  });

  return items;
}

ExpectedItem _buildFromOutcome(
  RecurringSchedule schedule,
  YearMonth month,
  ExpectedOutcome outcome,
) {
  // Outcomes recorded before startMonth (e.g. if startMonth moved later) still
  // stay visible; fall back to the earliest defined schedule amount.
  final effectiveAmount = month.isBefore(schedule.startMonth)
      ? schedule.amountFor(schedule.startMonth)
      : schedule.amountFor(month);
  final date = schedule.expectedDate(month);
  final entryId = outcome.ledgerEntryId;
  if (entryId == null) {
    return ExpectedItem(
      scheduleId: schedule.id,
      month: month,
      expectedDate: date,
      amount: effectiveAmount,
      direction: schedule.direction,
      status: ExpectedStatus.skipped,
      ledgerEntryId: null,
      amountDiffers: false,
    );
  }
  return ExpectedItem(
    scheduleId: schedule.id,
    month: month,
    expectedDate: date,
    amount: effectiveAmount,
    direction: schedule.direction,
    status: ExpectedStatus.matched,
    ledgerEntryId: entryId,
    amountDiffers: outcome.matchedAmount! != effectiveAmount,
  );
}
