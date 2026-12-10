import 'package:expense_manager/core/dates/local_date.dart';

/// Source of "now". Inject this instead of calling `DateTime.now()` so that
/// services are deterministic in tests.
abstract interface class Clock {
  /// Current instant in UTC (used for audit timestamps).
  DateTime nowUtc();

  /// Today's calendar date in the device's local timezone.
  LocalDate today();
}

class SystemClock implements Clock {
  const SystemClock();

  @override
  DateTime nowUtc() => DateTime.now().toUtc();

  @override
  LocalDate today() => LocalDate.fromDateTime(DateTime.now());
}

/// A clock that returns a fixed time; advance it manually in tests.
class FixedClock implements Clock {
  FixedClock(DateTime utc, {LocalDate? today})
    : _utc = utc.toUtc(),
      _today = today;

  DateTime _utc;
  LocalDate? _today;

  void advance(Duration duration) => _utc = _utc.add(duration);

  void set(DateTime utc, {LocalDate? today}) {
    _utc = utc.toUtc();
    _today = today;
  }

  @override
  DateTime nowUtc() => _utc;

  @override
  LocalDate today() => _today ?? LocalDate(_utc.year, _utc.month, _utc.day);
}
