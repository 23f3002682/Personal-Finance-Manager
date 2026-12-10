import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../data/close_record_repository.dart';
import '../domain/close_record.dart';
import '../domain/close_timeline.dart';
import 'networth_service.dart';

/// Closes months, rebuilds close records and draws the close-aware timeline
/// (D-068 b, c). Only [close] and [rebuildAll] write.
final class CloseService {
  /// Creates the service; [netWorth] and [records] share one database.
  CloseService({
    required NetWorthService netWorth,
    required CloseRecordRepository records,
    required Clock clock,
  }) : _netWorth = netWorth,
       _records = records,
       _clock = clock;

  final NetWorthService _netWorth;
  final CloseRecordRepository _records;
  final Clock _clock;

  /// Closes [month] (its last day must not be after today), replacing any
  /// earlier record. Open checklist items never block a close.
  Future<CloseRecord> close(YearMonth month) async {
    if (month.lastDay.isAfter(_clock.today())) {
      throw ArgumentError('The month has not ended yet.');
    }
    final sheet = await _netWorth.at(month.lastDay);
    final record = CloseRecord(
      month: month,
      totals: CloseTotals.fromSheet(sheet),
      closedAt: _clock.nowUtc(),
    );
    await _records.put(record);
    return record;
  }

  /// Recomputes every record and rewrites (one transaction) those whose
  /// totals changed in any field; returns their months, ascending. Every
  /// month is computed before anything is written.
  Future<List<YearMonth>> rebuildAll() async {
    final changed = <(YearMonth, CloseTotals)>[];
    for (final stored in await _records.records()) {
      final fresh = CloseTotals.fromSheet(
        await _netWorth.at(stored.month.lastDay),
      );
      if (fresh.encode() != stored.totals.encode()) {
        changed.add((stored.month, fresh));
      }
    }
    if (changed.isEmpty) return const [];
    final now = _clock.nowUtc();
    await _records.putAll([
      for (final (month, totals) in changed)
        CloseRecord(month: month, totals: totals, closedAt: now),
    ]);
    return [for (final (month, _) in changed) month];
  }

  /// The close-aware timeline from [first] to [last]; read only.
  Future<List<TimelinePoint>> timeline(YearMonth first, YearMonth last) async {
    final sheets = await _netWorth.timeline(first, last);
    final records = {
      for (final r in await _records.records(from: first, to: last)) r.month: r,
    };
    return [
      for (final sheet in sheets)
        timelinePoint(sheet, records[sheet.date.yearMonth]),
    ];
  }

  /// The record of [month], if it was closed.
  Future<CloseRecord?> record(YearMonth month) => _records.record(month);
}
