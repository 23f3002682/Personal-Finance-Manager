/// A calendar date without time or timezone (`YYYY-MM-DD`), years 1–9999.
///
/// Bank statements give dates, not instants. Storing them as midnight UTC
/// timestamps causes off-by-one-day bugs, so financial dates use this type.
final class LocalDate implements Comparable<LocalDate> {
  LocalDate(this.year, this.month, this.day) {
    final max = daysInMonth(year, month);
    if (day < 1 || day > max) {
      throw RangeError.range(day, 1, max, 'day');
    }
  }

  /// Uses the calendar fields of [dt] as-is (no timezone conversion).
  factory LocalDate.fromDateTime(DateTime dt) =>
      LocalDate(dt.year, dt.month, dt.day);

  /// Parses `YYYY-MM-DD`. Throws [FormatException] otherwise.
  factory LocalDate.parse(String iso) {
    final date = tryParse(iso);
    if (date == null) {
      throw FormatException('Not a valid YYYY-MM-DD date', iso);
    }
    return date;
  }

  static LocalDate? tryParse(String iso) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(iso);
    if (match == null || match.end != iso.length) return null;
    final y = int.parse(match.group(1)!);
    final m = int.parse(match.group(2)!);
    final d = int.parse(match.group(3)!);
    if (y < 1 || y > 9999 || m < 1 || m > 12) return null;
    if (d < 1 || d > daysInMonth(y, m)) return null;
    return LocalDate(y, m, d);
  }

  final int year;
  final int month;
  final int day;

  static bool isLeapYear(int year) =>
      (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;

  static int daysInMonth(int year, int month) {
    RangeError.checkValueInInterval(year, 1, 9999, 'year');
    RangeError.checkValueInInterval(month, 1, 12, 'month');
    const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    if (month == 2 && isLeapYear(year)) return 29;
    return days[month - 1];
  }

  YearMonth get yearMonth => YearMonth(year, month);

  /// ISO weekday: Monday = 1 … Sunday = 7.
  int get weekday => _utc.weekday;

  DateTime get _utc => DateTime.utc(year, month, day);

  /// Adds days, throwing [RangeError] if the result leaves years 1–9999.
  LocalDate addDays(int days) {
    final utc = _utc;
    final minimum = DateTime.utc(1, 1, 1).difference(utc).inDays;
    final maximum = DateTime.utc(9999, 12, 31).difference(utc).inDays;
    // Check before Duration multiplies the offset into microseconds.
    RangeError.checkValueInInterval(days, minimum, maximum, 'days');
    final d = utc.add(Duration(days: days));
    return LocalDate(d.year, d.month, d.day);
  }

  /// Adds calendar months, clamping the day (31 Jan + 1 month = 28/29 Feb).
  LocalDate addMonths(int months) {
    final target = yearMonth.addMonths(months);
    final maxDay = daysInMonth(target.year, target.month);
    return LocalDate(target.year, target.month, day > maxDay ? maxDay : day);
  }

  /// Whole days from [other] to this date (positive if this is later).
  int differenceInDays(LocalDate other) => _utc.difference(other._utc).inDays;

  String toIso() =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';

  bool isBefore(LocalDate other) => compareTo(other) < 0;
  bool isAfter(LocalDate other) => compareTo(other) > 0;

  @override
  int compareTo(LocalDate other) {
    if (year != other.year) return year.compareTo(other.year);
    if (month != other.month) return month.compareTo(other.month);
    return day.compareTo(other.day);
  }

  @override
  bool operator ==(Object other) =>
      other is LocalDate &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => toIso();
}

/// A calendar month (`YYYY-MM`), years 1–9999.
final class YearMonth implements Comparable<YearMonth> {
  YearMonth(this.year, this.month) {
    RangeError.checkValueInInterval(year, 1, 9999, 'year');
    if (month < 1 || month > 12) {
      throw RangeError.range(month, 1, 12, 'month');
    }
  }

  /// Parses `YYYY-MM`. Throws [FormatException] for invalid or unbounded text.
  factory YearMonth.parse(String iso) {
    final match = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(iso);
    if (match == null || match.end != iso.length) {
      throw FormatException('Not a valid YYYY-MM month', iso);
    }
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    if (year < 1 || year > 9999 || month < 1 || month > 12) {
      throw FormatException('Not a valid YYYY-MM month', iso);
    }
    return YearMonth(year, month);
  }

  final int year;
  final int month;

  LocalDate get firstDay => LocalDate(year, month, 1);
  LocalDate get lastDay =>
      LocalDate(year, month, LocalDate.daysInMonth(year, month));

  /// Adds months, throwing [RangeError] if the result leaves years 1–9999.
  YearMonth addMonths(int months) {
    final index = (year - 1) * 12 + (month - 1);
    RangeError.checkValueInInterval(
      months,
      -index,
      9999 * 12 - 1 - index,
      'months',
    );
    final target = index + months;
    return YearMonth(target ~/ 12 + 1, target % 12 + 1);
  }

  YearMonth get next => addMonths(1);
  YearMonth get previous => addMonths(-1);

  /// Number of months from [other] to this month (positive if later).
  int monthsSince(YearMonth other) =>
      (year * 12 + month) - (other.year * 12 + other.month);

  bool contains(LocalDate date) => date.year == year && date.month == month;

  String toIso() =>
      '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';

  @override
  int compareTo(YearMonth other) => monthsSince(other);

  bool isBefore(YearMonth other) => compareTo(other) < 0;
  bool isAfter(YearMonth other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is YearMonth && other.year == year && other.month == month;

  @override
  int get hashCode => Object.hash(year, month);

  @override
  String toString() => toIso();
}

/// A financial year that starts in [startMonth] (1 = calendar year, 4 = April).
///
/// Changing the start month only changes how months are *grouped* in reports;
/// it never alters stored dates or balances.
final class FinancialYear {
  /// Creates a full financial year within years 1–9999.
  ///
  /// Throws [RangeError] for an invalid [startMonth] or [startYear]. The latest
  /// start year is 9999 for January, or 9998 for other start months.
  FinancialYear({required this.startYear, this.startMonth = 1}) {
    if (startMonth < 1 || startMonth > 12) {
      throw RangeError.range(startMonth, 1, 12, 'startMonth');
    }
    RangeError.checkValueInInterval(
      startYear,
      1,
      startMonth == 1 ? 9999 : 9998,
      'startYear',
    );
  }

  /// The financial year that contains [date].
  ///
  /// Throws [RangeError] if [startMonth] is outside 1–12 or the containing
  /// financial year cannot be represented in full within years 1–9999.
  factory FinancialYear.containing(LocalDate date, {int startMonth = 1}) {
    RangeError.checkValueInInterval(startMonth, 1, 12, 'startMonth');
    final startYear = date.month >= startMonth ? date.year : date.year - 1;
    return FinancialYear(startYear: startYear, startMonth: startMonth);
  }

  final int startYear;
  final int startMonth;

  YearMonth get firstMonth => YearMonth(startYear, startMonth);
  YearMonth get lastMonth => firstMonth.addMonths(11);
  LocalDate get firstDay => firstMonth.firstDay;
  LocalDate get lastDay => lastMonth.lastDay;

  List<YearMonth> get months =>
      List.generate(12, (i) => firstMonth.addMonths(i), growable: false);

  bool contains(LocalDate date) =>
      !date.isBefore(firstDay) && !date.isAfter(lastDay);

  /// `2025` for calendar years, `2025-26` for April–March style years.
  String get label {
    if (startMonth == 1) return '$startYear';
    final endShort = ((startYear + 1) % 100).toString().padLeft(2, '0');
    return '$startYear-$endShort';
  }

  @override
  bool operator ==(Object other) =>
      other is FinancialYear &&
      other.startYear == startYear &&
      other.startMonth == startMonth;

  @override
  int get hashCode => Object.hash(startYear, startMonth);

  @override
  String toString() => 'FinancialYear($label)';
}
