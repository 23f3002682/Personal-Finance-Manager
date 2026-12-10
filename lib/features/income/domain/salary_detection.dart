import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';

/// How many complete calendar months before today are examined.
const int salaryLookbackMonths = 3;

/// Complete months that must hold a qualifying credit.
const int salaryMinMonths = 2;

/// Largest circular gap, in days of the month, between pay days.
const int salaryMaxDaySpread = 5;

/// One ledger entry as seen by salary detection.
final class SalaryEntry {
  const SalaryEntry({
    required this.entryId,
    required this.accountId,
    required this.accountType,
    required this.date,
    required this.amount,
    required this.direction,
    required this.kind,
    required this.payeeKey,
    this.incomeSourceId,
  });

  final String entryId;
  final String accountId;
  final AccountType accountType;
  final LocalDate date;
  final Money amount;
  final EntryDirection direction;
  final TransactionKind kind;

  /// Computed by the caller; empty when there is none.
  final String payeeKey;
  final String? incomeSourceId;
}

/// A payer that looks like the user's salary. A suggestion only.
final class SalarySuggestion {
  SalarySuggestion({
    required this.payeeKey,
    required this.accountId,
    required this.dayOfMonth,
    required this.latestAmount,
    required List<YearMonth> months,
    required List<String> entryIds,
  }) : months = List.unmodifiable(months),
       entryIds = List.unmodifiable(entryIds);

  final String payeeKey;
  final String accountId;

  /// The circularly earliest typical pay day (1-31).
  final int dayOfMonth;
  final Money latestAmount;

  /// Ascending complete months that had a qualifying credit.
  final List<YearMonth> months;

  /// One entry id per month, same order as [months].
  final List<String> entryIds;
}

/// Finds payers whose credits look like a monthly salary.
///
/// Pure: [today] is passed in and nothing is stored. The current month never
/// counts, so a half-finished month cannot create a pattern.
List<SalarySuggestion> detectSalary({
  required List<SalaryEntry> entries,
  required LocalDate today,
  Money threshold = const Money(1000000),
  Set<String> declinedPayeeKeys = const {},
}) {
  if (!threshold.isPositive) {
    throw ArgumentError('Threshold must be positive.');
  }
  final ids = <String>{};
  for (final entry in entries) {
    if (!ids.add(entry.entryId)) {
      throw ArgumentError('Duplicate entry id.');
    }
  }

  final current = today.yearMonth;
  final completeMonths = {
    for (var i = 1; i <= salaryLookbackMonths; i++) current.addMonths(-i),
  };

  final groups = <String, List<SalaryEntry>>{};
  for (final entry in entries) {
    if (!_isConsidered(entry)) continue;
    groups.putIfAbsent(entry.payeeKey, () => []).add(entry);
  }

  final result = <SalarySuggestion>[];
  final keys = groups.keys.toList()..sort();
  for (final key in keys) {
    if (declinedPayeeKeys.contains(key)) continue;
    final group = groups[key]!;
    if (group.any((e) => e.incomeSourceId != null)) continue;

    final best = <YearMonth, SalaryEntry>{};
    for (final entry in group) {
      final month = entry.date.yearMonth;
      if (!completeMonths.contains(month) || entry.amount < threshold) {
        continue;
      }
      final held = best[month];
      if (held == null || _isBetter(entry, held)) best[month] = entry;
    }
    if (best.length < salaryMinMonths) continue;

    final months = best.keys.toList()..sort();
    final reps = [for (final m in months) best[m]!];
    final days = {for (final r in reps) r.date.day}.toList()..sort();
    if (!_withinSpread(days)) continue;
    final day = _earliestDay(days);
    if (day == null) continue;

    final latest = reps.last;
    result.add(
      SalarySuggestion(
        payeeKey: key,
        accountId: latest.accountId,
        dayOfMonth: day,
        latestAmount: latest.amount,
        months: months,
        entryIds: [for (final r in reps) r.entryId],
      ),
    );
  }
  return result;
}

bool _isConsidered(SalaryEntry e) =>
    e.direction == EntryDirection.credit &&
    e.accountType == AccountType.bank &&
    (e.kind == TransactionKind.income ||
        e.kind == TransactionKind.unclassified) &&
    e.payeeKey.isNotEmpty;

/// Larger amount wins; ties go to the earlier date, then the smaller id.
bool _isBetter(SalaryEntry a, SalaryEntry b) {
  final byAmount = a.amount.compareTo(b.amount);
  if (byAmount != 0) return byAmount > 0;
  final byDate = a.date.compareTo(b.date);
  if (byDate != 0) return byDate < 0;
  return a.entryId.compareTo(b.entryId) < 0;
}

/// Days of the month are placed on a circle of 31 so 31st and 1st are close.
int _circularDistance(int a, int b) {
  final diff = (a - b).abs();
  return diff < 31 - diff ? diff : 31 - diff;
}

bool _withinSpread(List<int> days) {
  for (var i = 0; i < days.length; i++) {
    for (var j = i + 1; j < days.length; j++) {
      if (_circularDistance(days[i], days[j]) > salaryMaxDaySpread) {
        return false;
      }
    }
  }
  return true;
}

/// The day from which every other day lies at most [salaryMaxDaySpread] days
/// forward around the circle. [days] is sorted ascending and distinct.
int? _earliestDay(List<int> days) {
  for (final p in days) {
    if (days.every((q) => (q - p) % 31 <= salaryMaxDaySpread)) return p;
  }
  return null;
}
