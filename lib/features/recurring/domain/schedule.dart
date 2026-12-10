import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import '../../rules/domain/payee.dart';

/// Kind of recurring financial obligation or income stream.
enum ScheduleType {
  sip,
  salary,
  income,
  emi,
  rent,
  insurance,
  subscription,
  other,
}

/// Effective scheduled amount from [effectiveMonth] onward until the next change.
final class ScheduleChange {
  /// Creates an immutable schedule amount change with a positive [amount].
  ScheduleChange({required this.effectiveMonth, required this.amount}) {
    if (!amount.isPositive) {
      throw ArgumentError('Schedule change amount must be positive.');
    }
  }

  /// First calendar month in which [amount] applies.
  final YearMonth effectiveMonth;

  /// Expected positive amount in paise.
  final Money amount;

  @override
  bool operator ==(Object other) =>
      other is ScheduleChange &&
      other.effectiveMonth == effectiveMonth &&
      other.amount == amount;

  @override
  int get hashCode => Object.hash(effectiveMonth, amount);
}

/// Definition of a recurring payment or receipt and its amount history.
final class RecurringSchedule {
  /// Creates a validated recurring schedule with sorted, immutable [changes].
  RecurringSchedule({
    required this.id,
    required this.name,
    required this.type,
    required this.dayOfMonth,
    required this.accountId,
    this.counterAccountId,
    this.categoryId,
    this.incomeSourceId,
    this.holdingId,
    String? matchKey,
    int? amountToleranceBp,
    required this.startMonth,
    this.endMonth,
    this.active = true,
    required List<ScheduleChange> changes,
  }) : matchKey = _normalizeMatchKey(matchKey),
       amountToleranceBp = amountToleranceBp ?? defaultToleranceBp(type),
       changes = _validateAndSortChanges(
         changes: changes,
         startMonth: startMonth,
         endMonth: endMonth,
       ) {
    if (id.trim().isEmpty) {
      throw ArgumentError('Schedule id must not be blank.');
    }
    if (name.trim().isEmpty) {
      throw ArgumentError('Schedule name must not be blank.');
    }
    if (accountId.trim().isEmpty) {
      throw ArgumentError('Account id must not be blank.');
    }
    if (categoryId != null && categoryId!.trim().isEmpty) {
      throw ArgumentError('Category id must not be blank.');
    }
    if (incomeSourceId != null && incomeSourceId!.trim().isEmpty) {
      throw ArgumentError('Income source id must not be blank.');
    }
    if (counterAccountId != null && counterAccountId!.trim().isEmpty) {
      throw ArgumentError('Counter account id must not be blank.');
    }
    if (dayOfMonth < 1 || dayOfMonth > 31) {
      throw ArgumentError('Day of month must be between 1 and 31.');
    }
    if (this.amountToleranceBp < 0 || this.amountToleranceBp > 10000) {
      throw ArgumentError(
        'Amount tolerance must be between 0 and 10000 basis points.',
      );
    }
    if (endMonth != null && endMonth!.isBefore(startMonth)) {
      throw ArgumentError('End month must not be before start month.');
    }
    if ((type == ScheduleType.salary || type == ScheduleType.income) &&
        this.matchKey == null) {
      throw ArgumentError('Salary and income schedules require a matchKey.');
    }
    if (type == ScheduleType.emi) {
      if (counterAccountId == null) {
        throw ArgumentError('EMI schedules require a counterAccountId.');
      }
      if (counterAccountId == accountId) {
        throw ArgumentError('Counter account must differ from account.');
      }
    } else if (counterAccountId != null) {
      throw ArgumentError('Only EMI schedules may have a counterAccountId.');
    }
    if (incomeSourceId != null &&
        type != ScheduleType.salary &&
        type != ScheduleType.income) {
      throw ArgumentError(
        'Only salary and income schedules may have an incomeSourceId.',
      );
    }
    if (holdingId != null) {
      if (holdingId!.trim().isEmpty) {
        throw ArgumentError('Holding id must not be blank.');
      }
      if (type != ScheduleType.sip) {
        throw ArgumentError('Only SIP schedules can name a holding.');
      }
    }
  }

  /// Unique schedule identifier.
  final String id;

  /// User-facing schedule name.
  final String name;

  /// Classification determining direction and matching strategy.
  final ScheduleType type;

  /// Target day of the month (1–31), clamped for shorter months.
  final int dayOfMonth;

  /// Primary account where the recurring movement occurs.
  final String accountId;

  /// Loan counter account for EMI transfers; null for other types.
  final String? counterAccountId;

  /// Default category assigned when matched.
  final String? categoryId;

  /// Linked income source for salary or income schedules.
  final String? incomeSourceId;

  /// The holding this SIP buys (link-suggestion preference, design §10); null for every other type.
  final String? holdingId;

  /// Payee key (`normalizePayee`) required for salary/income matching.
  final String? matchKey;

  /// Allowed relative amount variance in basis points (0–10000).
  final int amountToleranceBp;

  /// First month covered by this schedule (inclusive).
  final YearMonth startMonth;

  /// Optional final month covered by this schedule (inclusive).
  final YearMonth? endMonth;

  /// Whether future unmatched months generate pending expectations.
  final bool active;

  /// Chronological, unmodifiable list of amount changes starting at [startMonth].
  final List<ScheduleChange> changes;

  /// Expected cash-flow direction on [accountId].
  EntryDirection get direction =>
      (type == ScheduleType.salary || type == ScheduleType.income)
      ? EntryDirection.credit
      : EntryDirection.debit;

  /// Whether matching filters candidates by amount tolerance.
  bool get matchesByAmount =>
      type != ScheduleType.salary && type != ScheduleType.income;

  /// Expected amount active during [month]; throws before [startMonth].
  Money amountFor(YearMonth month) {
    if (month.isBefore(startMonth)) {
      throw ArgumentError('Month is before the schedule starts.');
    }
    var current = changes.first.amount;
    for (final change in changes) {
      if (change.effectiveMonth.isAfter(month)) break;
      current = change.amount;
    }
    return current;
  }

  /// Expected calendar date in [month], clamped to the month's last day.
  LocalDate expectedDate(YearMonth month) {
    final maxDay = LocalDate.daysInMonth(month.year, month.month);
    return LocalDate(
      month.year,
      month.month,
      dayOfMonth > maxDay ? maxDay : dayOfMonth,
    );
  }

  /// Whether [month] falls within [startMonth]..[endMonth], ignoring [active].
  bool coversMonth(YearMonth month) {
    if (month.isBefore(startMonth)) return false;
    final end = endMonth;
    return end == null || !month.isAfter(end);
  }

  /// Default tolerance in basis points for [type] (1500 for subscription, 0 otherwise).
  static int defaultToleranceBp(ScheduleType type) =>
      type == ScheduleType.subscription ? 1500 : 0;

  static String? _normalizeMatchKey(String? raw) {
    if (raw == null) return null;
    // Same key as the rules use, so a typed "UPI/ACME Tech" matches the payee.
    final key = normalizePayee(raw);
    if (key.isEmpty) {
      throw ArgumentError('Match key must not be blank.');
    }
    return key;
  }

  static List<ScheduleChange> _validateAndSortChanges({
    required List<ScheduleChange> changes,
    required YearMonth startMonth,
    required YearMonth? endMonth,
  }) {
    if (changes.isEmpty) {
      throw ArgumentError('Schedule must have at least one change.');
    }
    final seenMonths = <YearMonth>{};
    for (final change in changes) {
      if (!seenMonths.add(change.effectiveMonth)) {
        throw ArgumentError(
          'Schedule changes must have unique effective months.',
        );
      }
    }
    final sorted = List<ScheduleChange>.of(changes)
      ..sort((a, b) => a.effectiveMonth.compareTo(b.effectiveMonth));
    if (sorted.first.effectiveMonth != startMonth) {
      throw ArgumentError('Earliest schedule change must equal startMonth.');
    }
    if (endMonth != null && sorted.last.effectiveMonth.isAfter(endMonth)) {
      throw ArgumentError('Schedule change must not be after endMonth.');
    }
    return List.unmodifiable(sorted);
  }
}
