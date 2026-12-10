import '../../../core/dates/local_date.dart';

/// Monthly statement import coverage status for one account.
enum CoverageStatus { reconciled, incomplete, missing }

/// Per-account monthly statement coverage over a contiguous calendar-month span.
final class CoverageGrid {
  /// Creates an immutable coverage grid for [accountIds] across [months].
  CoverageGrid({
    required List<String> accountIds,
    required List<YearMonth> months,
    required Map<String, Map<YearMonth, CoverageStatus>> cells,
  }) : accountIds = List.unmodifiable(accountIds),
       months = List.unmodifiable(months),
       cells = Map.unmodifiable({
         for (final entry in cells.entries)
           entry.key: Map<YearMonth, CoverageStatus>.unmodifiable(entry.value),
       });

  final List<String> accountIds;
  final List<YearMonth> months;
  final Map<String, Map<YearMonth, CoverageStatus>> cells;

  /// Returns the coverage status for [accountId] in [month].
  CoverageStatus statusFor(String accountId, YearMonth month) {
    final accountCells = cells[accountId];
    if (accountCells == null) {
      throw ArgumentError.value(accountId, 'accountId', 'Unknown account.');
    }
    final status = accountCells[month];
    if (status == null) {
      throw ArgumentError.value(month, 'month', 'Month outside grid range.');
    }
    return status;
  }
}

/// Computes per-account calendar-month coverage from [committedBatches] over
/// `[firstMonth.yearMonth, lastMonth.yearMonth]`.
///
/// A gap between two consecutive reconciled batches of an account counts as
/// reconciled when the earlier closing balance equals the later opening
/// balance, no other batch overlaps the gap and the gap is at most
/// [maxCoverageBridgeDays] days (a bridge). Null balances never bridge.
CoverageGrid coverage({
  required List<
    ({
      String accountId,
      LocalDate start,
      LocalDate end,
      String reconcileStatus,
      int? openingPaise,
      int? closingPaise,
    })
  >
  committedBatches,
  required List<String> accountIds,
  required LocalDate firstMonth,
  required LocalDate lastMonth,
}) {
  final startMonth = firstMonth.yearMonth;
  final endMonth = lastMonth.yearMonth;
  if (startMonth.isAfter(endMonth)) {
    throw ArgumentError('firstMonth must not be after lastMonth.');
  }

  final months = <YearMonth>[];
  final monthCount = endMonth.monthsSince(startMonth) + 1;
  for (var i = 0; i < monthCount; i++) {
    months.add(startMonth.addMonths(i));
  }

  final uniqueAccounts = <String>[];
  final seenAccounts = <String>{};
  for (final id in accountIds) {
    if (seenAccounts.add(id)) uniqueAccounts.add(id);
  }

  final batchesByAccount = <String, List<_Batch>>{};
  for (final batch in committedBatches) {
    if (!seenAccounts.contains(batch.accountId)) continue;
    if (batch.start.isAfter(batch.end)) {
      throw ArgumentError('Committed batch start must not be after end.');
    }
    batchesByAccount.putIfAbsent(batch.accountId, () => []).add((
      start: batch.start,
      end: batch.end,
      reconcileStatus: batch.reconcileStatus,
      openingPaise: batch.openingPaise,
      closingPaise: batch.closingPaise,
    ));
  }

  final cells = <String, Map<YearMonth, CoverageStatus>>{};
  for (final accountId in uniqueAccounts) {
    final batches = batchesByAccount[accountId] ?? const <_Batch>[];
    final accountBatches = <_Range>[
      for (final b in batches)
        (start: b.start, end: b.end, reconcileStatus: b.reconcileStatus),
      ..._bridges(batches),
    ];
    final row = <YearMonth, CoverageStatus>{};
    for (final month in months) {
      row[month] = _monthCoverage(month, accountBatches);
    }
    cells[accountId] = row;
  }

  return CoverageGrid(accountIds: uniqueAccounts, months: months, cells: cells);
}

/// Longest gap (in days, inclusive) that two chained reconciled batches may
/// bridge. A monthly statement covers about 30 days, so a missing statement
/// always leaves a longer gap and is never shown as covered (D-051c).
const int maxCoverageBridgeDays = 20;

typedef _Batch = ({
  LocalDate start,
  LocalDate end,
  String reconcileStatus,
  int? openingPaise,
  int? closingPaise,
});

typedef _Range = ({LocalDate start, LocalDate end, String reconcileStatus});

/// The gaps of one account's timeline that count as reconciled: between
/// consecutive reconciled batches whose balances chain, with no other batch
/// overlapping the gap.
List<_Range> _bridges(List<_Batch> batches) {
  // List.sort is not stable; the input index breaks ties.
  final order = List<int>.generate(batches.length, (i) => i)
    ..sort((x, y) {
      final a = batches[x];
      final b = batches[y];
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      final byEnd = a.end.compareTo(b.end);
      return byEnd != 0 ? byEnd : x.compareTo(y);
    });
  final bridges = <_Range>[];
  for (var k = 0; k + 1 < order.length; k++) {
    final a = batches[order[k]];
    final b = batches[order[k + 1]];
    if (a.reconcileStatus != 'reconciled' ||
        b.reconcileStatus != 'reconciled') {
      continue;
    }
    if (!a.end.isBefore(b.start.addDays(-1))) continue;
    final closing = a.closingPaise;
    if (closing == null || b.openingPaise == null) continue;
    if (closing != b.openingPaise) continue;
    final gapStart = a.end.addDays(1);
    final gapEnd = b.start.addDays(-1);
    if (gapEnd.differenceInDays(gapStart) + 1 > maxCoverageBridgeDays) {
      continue;
    }
    var overlapped = false;
    for (var i = 0; i < batches.length; i++) {
      if (i == order[k] || i == order[k + 1]) continue;
      final other = batches[i];
      if (!other.end.isBefore(gapStart) && !other.start.isAfter(gapEnd)) {
        overlapped = true;
        break;
      }
    }
    if (overlapped) continue;
    bridges.add((start: gapStart, end: gapEnd, reconcileStatus: 'reconciled'));
  }
  return bridges;
}

CoverageStatus _monthCoverage(YearMonth month, List<_Range> batches) {
  final monthStart = month.firstDay;
  final monthEnd = month.lastDay;

  var anyOverlap = false;
  var hasNonReconciled = false;
  final reconciledRanges = <({LocalDate start, LocalDate end})>[];

  for (final batch in batches) {
    if (batch.end.isBefore(monthStart) || batch.start.isAfter(monthEnd)) {
      continue;
    }
    anyOverlap = true;
    if (batch.reconcileStatus != 'reconciled') {
      hasNonReconciled = true;
      break;
    }
    final clampedStart = batch.start.isBefore(monthStart)
        ? monthStart
        : batch.start;
    final clampedEnd = batch.end.isAfter(monthEnd) ? monthEnd : batch.end;
    reconciledRanges.add((start: clampedStart, end: clampedEnd));
  }

  if (!anyOverlap) return CoverageStatus.missing;
  if (hasNonReconciled) return CoverageStatus.incomplete;

  reconciledRanges.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.end.compareTo(b.end);
  });

  LocalDate? coveredEnd;
  for (final range in reconciledRanges) {
    if (coveredEnd == null) {
      if (range.start != monthStart) return CoverageStatus.incomplete;
      coveredEnd = range.end;
    } else {
      if (range.start.isAfter(coveredEnd.addDays(1))) {
        return CoverageStatus.incomplete;
      }
      if (range.end.isAfter(coveredEnd)) {
        coveredEnd = range.end;
      }
    }
  }
  return coveredEnd == monthEnd
      ? CoverageStatus.reconciled
      : CoverageStatus.incomplete;
}
