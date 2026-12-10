import '../../../core/dates/local_date.dart';

/// The shape of a report period.
enum ReportPeriodKind { month, quarter, financialYear, calendarYear, custom }

/// An inclusive date range a report covers, with its comparison periods.
final class ReportPeriod {
  const ReportPeriod._(this.kind, this.from, this.to, this.startMonth);

  /// The first to the last day of [month].
  factory ReportPeriod.month(YearMonth month) => ReportPeriod._(
    ReportPeriodKind.month,
    month.firstDay,
    month.lastDay,
    null,
  );

  /// Quarter [quarter] (1–4) of the financial [year], not of the calendar.
  factory ReportPeriod.quarter(FinancialYear year, int quarter) {
    RangeError.checkValueInInterval(quarter, 1, 4, 'quarter');
    final first = year.firstMonth.addMonths(3 * (quarter - 1));
    return ReportPeriod._(
      ReportPeriodKind.quarter,
      first.firstDay,
      first.addMonths(2).lastDay,
      year.startMonth,
    );
  }

  /// The whole financial [year].
  factory ReportPeriod.financialYear(FinancialYear year) => ReportPeriod._(
    ReportPeriodKind.financialYear,
    year.firstDay,
    year.lastDay,
    year.startMonth,
  );

  /// 1 January to 31 December of [year] (1–9999).
  factory ReportPeriod.calendarYear(int year) {
    RangeError.checkValueInInterval(year, 1, 9999, 'year');
    return ReportPeriod._(
      ReportPeriodKind.calendarYear,
      LocalDate(year, 1, 1),
      LocalDate(year, 12, 31),
      null,
    );
  }

  /// Any inclusive range; [from] must not be after [to].
  factory ReportPeriod.custom(LocalDate from, LocalDate to) {
    if (from.isAfter(to)) {
      throw ArgumentError.value(from, 'from', 'Must not be after to');
    }
    return ReportPeriod._(ReportPeriodKind.custom, from, to, null);
  }

  /// The shape of this period.
  final ReportPeriodKind kind;

  /// First day, inclusive.
  final LocalDate from;

  /// Last day, inclusive.
  final LocalDate to;

  /// The financial-year start month for quarters and financial years.
  final int? startMonth;

  /// Every calendar month that intersects the period, ascending.
  List<YearMonth> get months {
    final first = from.yearMonth;
    final count = to.yearMonth.monthsSince(first) + 1;
    return List.unmodifiable(
      List.generate(count, (i) => first.addMonths(i), growable: false),
    );
  }

  /// Whether [date] falls inside the period (inclusive on both ends).
  bool contains(LocalDate date) => !date.isBefore(from) && !date.isAfter(to);

  /// The like period immediately before, or null if it would start before
  /// year 1. A quarter shifted into year 1 before its first full financial
  /// year is still returned (for start month 4, the quarter before Q1 of FY
  /// 0001-02 is 0001-01-01..0001-03-31), although no `FinancialYear`
  /// contains it.
  ReportPeriod? previous() => switch (kind) {
    ReportPeriodKind.month => _shiftMonths(1),
    ReportPeriodKind.quarter => _shiftMonths(3),
    ReportPeriodKind.financialYear => _shiftMonths(12),
    ReportPeriodKind.calendarYear => _shiftMonths(12),
    ReportPeriodKind.custom => _previousCustom(),
  };

  /// [previous], cut to the same elapsed span while this period is still
  /// running on [today], so a part period is never compared with a whole one
  /// (Tab S8+ walkthrough REP-3): FY to 10 Dec against last FY to 10 Dec,
  /// 1–31 Mar so far (on the 30th) against 1–28 Feb. The end day keeps the
  /// same date one period back, clamped to that period's last day. Once this
  /// period has ended (or before it starts), and for custom periods, it is
  /// the whole [previous]. Null when [previous] is null.
  ReportPeriod? previousToDate(LocalDate today) {
    final before = previous();
    if (before == null || kind == ReportPeriodKind.custom) return before;
    if (!today.isBefore(to) || today.isBefore(from)) return before;
    final months = switch (kind) {
      ReportPeriodKind.month => 1,
      ReportPeriodKind.quarter => 3,
      _ => 12,
    };
    final end = today.addMonths(-months);
    return ReportPeriod.custom(
      before.from,
      end.isAfter(before.to) ? before.to : end,
    );
  }

  /// The like period one year earlier, or null if it would start before
  /// year 1.
  ReportPeriod? sameLastYear() => switch (kind) {
    ReportPeriodKind.month => _shiftMonths(12),
    ReportPeriodKind.quarter => _shiftMonths(12),
    ReportPeriodKind.financialYear => previous(),
    ReportPeriodKind.calendarYear => previous(),
    ReportPeriodKind.custom =>
      from.year < 2
          ? null
          : ReportPeriod.custom(from.addMonths(-12), to.addMonths(-12)),
  };

  /// Moves a whole-month period back by [months]; null before year 1.
  ReportPeriod? _shiftMonths(int months) {
    final first = from.yearMonth;
    final index = (first.year - 1) * 12 + (first.month - 1);
    if (index < months) return null;
    final span = to.yearMonth.monthsSince(first);
    final start = first.addMonths(-months);
    return ReportPeriod._(
      kind,
      start.firstDay,
      start.addMonths(span).lastDay,
      startMonth,
    );
  }

  /// Same number of days, ending the day before [from]; null before year 1.
  ReportPeriod? _previousCustom() {
    final days = to.differenceInDays(from) + 1;
    if (from.differenceInDays(LocalDate(1, 1, 1)) < days) return null;
    return ReportPeriod.custom(from.addDays(-days), from.addDays(-1));
  }

  @override
  bool operator ==(Object other) =>
      other is ReportPeriod &&
      other.kind == kind &&
      other.from == from &&
      other.to == to &&
      other.startMonth == startMonth;

  @override
  int get hashCode => Object.hash(kind, from, to, startMonth);

  @override
  String toString() => 'ReportPeriod(${kind.name} $from..$to)';
}
