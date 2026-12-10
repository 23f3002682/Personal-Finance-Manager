import '../../features/income/domain/income_source.dart';
import '../../features/personal/domain/models.dart';
import '../../features/recurring/domain/schedule.dart';

String _capitalised(String raw) => '${raw[0].toUpperCase()}${raw.substring(1)}';

/// User-facing name of a schedule type (never the raw enum name).
String scheduleTypeLabel(ScheduleType type) => switch (type) {
  ScheduleType.sip => 'SIP',
  ScheduleType.emi => 'EMI',
  _ => _capitalised(type.name),
};

/// User-facing name of an income source type.
String incomeSourceTypeLabel(IncomeSourceType type) => _capitalised(type.name);

/// User-facing name of an entry direction.
String entryDirectionLabel(EntryDirection direction) =>
    _capitalised(direction.name);
