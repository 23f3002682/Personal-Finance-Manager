import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'expected.dart';
import 'schedule.dart';

/// Earliest candidate offset in days relative to the expected date.
const _windowDaysBefore = -3;

/// Latest candidate offset in days relative to the expected date.
const _windowDaysAfter = 7;

/// Scale factor for basis-point integer comparisons (100% = 10,000 bp).
const _basisPointsScale = 10000;

/// Draft row or ledger entry offered for matching against expected items.
final class MatchCandidate {
  /// Creates a validated candidate with positive [amount] and non-blank [key]/[accountId].
  MatchCandidate({
    required this.key,
    required this.accountId,
    required this.date,
    required this.amount,
    required this.direction,
    required this.payeeKey,
    this.linkedCounterAccountId,
  }) {
    if (key.trim().isEmpty) {
      throw ArgumentError('Candidate key must not be blank.');
    }
    if (accountId.trim().isEmpty) {
      throw ArgumentError('Candidate accountId must not be blank.');
    }
    if (!amount.isPositive) {
      throw ArgumentError('Candidate amount must be positive.');
    }
    final counter = linkedCounterAccountId;
    if (counter != null && (counter.trim().isEmpty || counter == accountId)) {
      throw ArgumentError('Candidate linked counter account is invalid.');
    }
  }

  /// Caller-assigned identifier for a draft row or ledger entry.
  final String key;

  /// Account on which this movement occurred.
  final String accountId;

  /// Transaction posting date.
  final LocalDate date;

  /// Positive transaction amount in paise.
  final Money amount;

  /// Debit or credit direction.
  final EntryDirection direction;

  /// Caller-normalised payee key, or empty string when none.
  final String payeeKey;

  /// Account of the other leg when this candidate is a linked transfer leg;
  /// null when unlinked.
  final String? linkedCounterAccountId;
}

/// Ranked candidate keys (and optional unambiguous preselection) for one expected item.
final class ExpectedMatchSuggestion {
  /// Creates an immutable match suggestion for [scheduleId] and [month].
  ExpectedMatchSuggestion({
    required this.scheduleId,
    required this.month,
    required List<String> candidateKeys,
    this.preselectedKey,
  }) : candidateKeys = List.unmodifiable(candidateKeys);

  /// Target schedule identifier.
  final String scheduleId;

  /// Target calendar month.
  final YearMonth month;

  /// Matching candidate keys ordered by exact amount, date proximity, then key.
  final List<String> candidateKeys;

  /// Unambiguous candidate key to preselect, or null when user choice is needed.
  final String? preselectedKey;
}

/// Suggests candidate matches for pending/overdue [items], omitting items with no fit.
List<ExpectedMatchSuggestion> suggestExpectedMatches({
  required List<ExpectedItem> items,
  required Map<String, RecurringSchedule> schedules,
  required List<MatchCandidate> candidates,
  Set<String> excludedKeys = const {},
}) {
  final seenCandidateKeys = <String>{};
  final eligibleCandidates = <MatchCandidate>[];
  for (final candidate in candidates) {
    if (!seenCandidateKeys.add(candidate.key)) {
      throw ArgumentError('Duplicate candidate key.');
    }
    if (!excludedKeys.contains(candidate.key)) {
      eligibleCandidates.add(candidate);
    }
  }

  final activeItems = <ExpectedItem>[];
  final seenItemKeys = <(String, YearMonth)>{};
  for (final item in items) {
    if (item.status != ExpectedStatus.pending &&
        item.status != ExpectedStatus.overdue) {
      continue;
    }
    if (!schedules.containsKey(item.scheduleId)) {
      throw ArgumentError('Unknown schedule id for expected item.');
    }
    if (!seenItemKeys.add((item.scheduleId, item.month))) {
      throw ArgumentError('Duplicate expected item for schedule and month.');
    }
    activeItems.add(item);
  }

  final fitCountByCandidate = <String, int>{};
  final matchesByItem = <({ExpectedItem item, List<MatchCandidate> hits})>[];

  for (final item in activeItems) {
    final schedule = schedules[item.scheduleId]!;
    final hits = <MatchCandidate>[];
    for (final candidate in eligibleCandidates) {
      if (_fits(item: item, schedule: schedule, candidate: candidate)) {
        hits.add(candidate);
        fitCountByCandidate[candidate.key] =
            (fitCountByCandidate[candidate.key] ?? 0) + 1;
      }
    }
    if (hits.isEmpty) continue;

    hits.sort((a, b) {
      final aExact = a.amount == item.amount;
      final bExact = b.amount == item.amount;
      if (aExact != bExact) return aExact ? -1 : 1;

      final aDist = a.date.differenceInDays(item.expectedDate).abs();
      final bDist = b.date.differenceInDays(item.expectedDate).abs();
      final distCmp = aDist.compareTo(bDist);
      if (distCmp != 0) return distCmp;

      return a.key.compareTo(b.key);
    });

    matchesByItem.add((item: item, hits: hits));
  }

  matchesByItem.sort((a, b) {
    final dateCmp = a.item.expectedDate.compareTo(b.item.expectedDate);
    if (dateCmp != 0) return dateCmp;
    final idCmp = a.item.scheduleId.compareTo(b.item.scheduleId);
    if (idCmp != 0) return idCmp;
    return a.item.month.compareTo(b.item.month);
  });

  return [
    for (final match in matchesByItem)
      _buildSuggestion(
        item: match.item,
        schedule: schedules[match.item.scheduleId]!,
        hits: match.hits,
        fitCountByCandidate: fitCountByCandidate,
      ),
  ];
}

ExpectedMatchSuggestion _buildSuggestion({
  required ExpectedItem item,
  required RecurringSchedule schedule,
  required List<MatchCandidate> hits,
  required Map<String, int> fitCountByCandidate,
}) {
  String? preselectedKey;
  if (hits.length == 1) {
    final only = hits.single;
    final uniqueToItem = fitCountByCandidate[only.key] == 1;
    final amountAcceptable =
        !schedule.matchesByAmount || only.amount == item.amount;
    if (uniqueToItem && amountAcceptable) {
      preselectedKey = only.key;
    }
  }
  return ExpectedMatchSuggestion(
    scheduleId: item.scheduleId,
    month: item.month,
    candidateKeys: [for (final c in hits) c.key],
    preselectedKey: preselectedKey,
  );
}

bool _fits({
  required ExpectedItem item,
  required RecurringSchedule schedule,
  required MatchCandidate candidate,
}) {
  // A linked transfer only ever settles the EMI of its other account (NA-1).
  final linkedCounter = candidate.linkedCounterAccountId;
  if (linkedCounter != null &&
      !(schedule.type == ScheduleType.emi &&
          schedule.counterAccountId == linkedCounter)) {
    return false;
  }
  if (candidate.accountId != schedule.accountId) return false;
  if (candidate.direction != schedule.direction) return false;

  final deltaDays = candidate.date.differenceInDays(item.expectedDate);
  if (deltaDays < _windowDaysBefore || deltaDays > _windowDaysAfter) {
    return false;
  }

  if (schedule.matchKey != null && candidate.payeeKey != schedule.matchKey) {
    return false;
  }

  if (schedule.matchesByAmount) {
    final diff =
        (BigInt.from(candidate.amount.paise) - BigInt.from(item.amount.paise))
            .abs();
    final lhs = diff * BigInt.from(_basisPointsScale);
    final rhs =
        BigInt.from(item.amount.paise) *
        BigInt.from(schedule.amountToleranceBp);
    if (lhs > rhs) return false;
  }

  return true;
}
