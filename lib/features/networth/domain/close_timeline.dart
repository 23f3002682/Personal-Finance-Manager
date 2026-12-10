import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../reports/domain/balance_sheet.dart';
import '../../reports/domain/flags.dart';
import 'close_record.dart';

/// Where a timeline point's figure comes from.
enum TimelineSource { live, fromClose }

/// One month on the close-aware net-worth timeline (D-068 c).
final class TimelinePoint {
  /// Creates a point; use [timelinePoint].
  const TimelinePoint({
    required this.month,
    required this.date,
    required this.live,
    required this.record,
    required this.source,
    required this.changedSinceClose,
  });

  /// The month.
  final YearMonth month;

  /// The live sheet's date.
  final LocalDate date;

  /// The live balance sheet.
  final BalanceSheet live;

  /// The month's close record, if any.
  final CloseRecord? record;

  /// Which figure is shown.
  final TimelineSource source;

  /// True when the live figures differ from the close record's.
  final bool changedSinceClose;

  /// The shown net worth.
  Money get netWorth => source == TimelineSource.fromClose
      ? record!.totals.netWorth
      : live.netWorth;

  /// The shown figure's flags.
  ReportFlags get flags =>
      source == TimelineSource.fromClose ? record!.totals.flags : live.flags;
}

/// The timeline point of [live] and its month's [record]; first rule wins.
/// Throws [ArgumentError] when [record] belongs to another month.
TimelinePoint timelinePoint(BalanceSheet live, CloseRecord? record) {
  final month = live.date.yearMonth;
  if (record != null && record.month != month) {
    throw ArgumentError('Close record of another month.');
  }
  TimelinePoint point(TimelineSource source, {bool changed = false}) =>
      TimelinePoint(
        month: month,
        date: live.date,
        live: live,
        record: record,
        source: source,
        changedSinceClose: changed,
      );
  if (record == null || record.totals.date != live.date) {
    return point(TimelineSource.live);
  }
  if (live.flags.unknownValues) return point(TimelineSource.fromClose);
  return point(
    TimelineSource.live,
    changed: !record.totals.sameFigures(CloseTotals.fromSheet(live)),
  );
}
