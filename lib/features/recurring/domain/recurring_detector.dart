import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'schedule.dart';

/// Calendar months examined, ending at the current month (D-049).
const int detectorWindowMonths = 4;

/// Fewest consecutive months a payment must appear in.
const int detectorMinMonths = 3;

/// Largest allowed gap between the earliest and latest day of the month.
const int detectorMaxDaySpread = 5;

/// Largest allowed distance of any amount from the median, in percent.
const int detectorAmountSpreadPercent = 10;

/// One ledger entry as the detector sees it. The caller computes [payeeKey].
final class DetectorEntry {
  const DetectorEntry({
    required this.entryId,
    required this.accountId,
    required this.date,
    required this.amount,
    required this.direction,
    required this.kind,
    required this.payeeKey,
    required this.narration,
  });

  final String entryId;
  final String accountId;
  final LocalDate date;
  final Money amount;
  final EntryDirection direction;
  final TransactionKind kind;

  /// Normalised payee; empty when there is none.
  final String payeeKey;

  /// Used only for the SIP word test.
  final String narration;
}

/// A pre-filled schedule suggestion. The detector never saves it.
final class RecurringSuggestion {
  RecurringSuggestion({
    required this.accountId,
    required this.payeeKey,
    required this.type,
    required this.dayOfMonth,
    required this.amount,
    required this.firstMonth,
    required this.lastMonth,
    required List<String> entryIds,
  }) : entryIds = List.unmodifiable(entryIds);

  final String accountId;
  final String payeeKey;
  final ScheduleType type;
  final int dayOfMonth;
  final Money amount;
  final YearMonth firstMonth;
  final YearMonth lastMonth;

  /// Oldest first.
  final List<String> entryIds;

  String get groupKey => recurringGroupKey(accountId, payeeKey);
}

/// Key for "this payee on this account", used to skip scheduled or dismissed
/// groups.
String recurringGroupKey(String accountId, String payeeKey) =>
    '$accountId\n$payeeKey';

/// Finds debits that repeat once a month. Suggestions only; nothing is saved.
List<RecurringSuggestion> detectRecurringPayments({
  required List<DetectorEntry> entries,
  required YearMonth through,
  Set<String> matchedEntryIds = const {},
  Set<String> scheduledGroupKeys = const {},
  Set<String> dismissedGroupKeys = const {},
}) {
  final seen = <String>{};
  for (final entry in entries) {
    if (!seen.add(entry.entryId)) {
      throw ArgumentError('Duplicate entry id.');
    }
  }

  final windowStart = through.addMonths(-(detectorWindowMonths - 1));
  final groups = <String, List<DetectorEntry>>{};
  for (final entry in entries) {
    if (!_isEligible(entry, windowStart, through, matchedEntryIds)) continue;
    final key = recurringGroupKey(entry.accountId, entry.payeeKey);
    if (scheduledGroupKeys.contains(key) || dismissedGroupKeys.contains(key)) {
      continue;
    }
    (groups[key] ??= []).add(entry);
  }

  final results = <RecurringSuggestion>[];
  for (final group in groups.values) {
    final suggestion = _suggest(group, windowStart);
    if (suggestion != null) results.add(suggestion);
  }
  results.sort((a, b) {
    final byAccount = a.accountId.compareTo(b.accountId);
    return byAccount != 0 ? byAccount : a.payeeKey.compareTo(b.payeeKey);
  });
  return List.unmodifiable(results);
}

bool _isEligible(
  DetectorEntry entry,
  YearMonth windowStart,
  YearMonth through,
  Set<String> matchedEntryIds,
) {
  if (entry.direction != EntryDirection.debit) return false;
  switch (entry.kind) {
    case TransactionKind.expense:
    case TransactionKind.investment:
    case TransactionKind.unclassified:
      break;
    default:
      return false;
  }
  final month = entry.date.yearMonth;
  if (month.isBefore(windowStart) || month.isAfter(through)) return false;
  if (entry.payeeKey.isEmpty) return false;
  if (matchedEntryIds.contains(entry.entryId)) return false;
  return entry.amount.isPositive;
}

int _compareEntries(DetectorEntry a, DetectorEntry b) {
  final byDate = a.date.compareTo(b.date);
  return byDate != 0 ? byDate : a.entryId.compareTo(b.entryId);
}

RecurringSuggestion? _suggest(
  List<DetectorEntry> group,
  YearMonth windowStart,
) {
  if (group.length < detectorMinMonths) return null;
  final sorted = [...group]..sort(_compareEntries);

  // Once a month: sorted by date, so equal months are adjacent.
  final monthIndexes = <int>[];
  for (final entry in sorted) {
    monthIndexes.add(entry.date.yearMonth.monthsSince(windowStart));
  }
  for (var i = 1; i < monthIndexes.length; i++) {
    if (monthIndexes[i] == monthIndexes[i - 1]) return null;
    if (monthIndexes[i] != monthIndexes[i - 1] + 1) return null;
  }
  if (sorted.length < detectorMinMonths) return null;

  final days = sorted.map((e) => e.date.day).toList()..sort();
  if (days.last - days.first > detectorMaxDaySpread) return null;

  final amounts = sorted.map((e) => e.amount.paise).toList()..sort();
  final median = BigInt.from(amounts[(amounts.length - 1) ~/ 2]);
  final hundred = BigInt.from(100);
  final limit = median * BigInt.from(detectorAmountSpreadPercent);
  for (final paise in amounts) {
    if ((BigInt.from(paise) - median).abs() * hundred > limit) return null;
  }

  final isSip = sorted.any(
    (e) => e.kind == TransactionKind.investment || _hasSipWord(e.narration),
  );
  return RecurringSuggestion(
    accountId: sorted.first.accountId,
    payeeKey: sorted.first.payeeKey,
    type: isSip ? ScheduleType.sip : ScheduleType.subscription,
    dayOfMonth: days[(days.length - 1) ~/ 2],
    amount: sorted.last.amount,
    firstMonth: sorted.first.date.yearMonth,
    lastMonth: sorted.last.date.yearMonth,
    entryIds: [for (final e in sorted) e.entryId],
  );
}

/// True when [text] has `sip` or `systematic` as a whole word, where a word is
/// a maximal run of ASCII letters and digits.
bool _hasSipWord(String text) {
  final lower = text.toLowerCase();
  final word = StringBuffer();
  var found = false;
  void flush() {
    final w = word.toString();
    if (w == 'sip' || w == 'systematic') found = true;
    word.clear();
  }

  for (final unit in lower.codeUnits) {
    final isLetter = unit >= 0x61 && unit <= 0x7a;
    final isDigit = unit >= 0x30 && unit <= 0x39;
    if (isLetter || isDigit) {
      word.writeCharCode(unit);
    } else {
      flush();
    }
  }
  flush();
  return found;
}
