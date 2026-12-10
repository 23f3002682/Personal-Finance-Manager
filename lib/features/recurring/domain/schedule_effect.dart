import '../../personal/domain/models.dart';
import 'schedule.dart';

/// What confirming a match does to the matched ledger entry.
sealed class ScheduleEffect {
  /// Base constructor for the closed set of effects.
  const ScheduleEffect();
}

/// Classify the matched entry like this.
final class ClassifyAs extends ScheduleEffect {
  /// Creates a classification effect with [kind] and optional references.
  const ClassifyAs({required this.kind, this.categoryId, this.incomeSourceId});

  /// Kind the entry receives.
  final TransactionKind kind;

  /// Category the entry receives, or null for none.
  final String? categoryId;

  /// Income source the entry receives, or null for none.
  final String? incomeSourceId;
}

/// Record the match only; the entry's classification is left alone (EMI: the
/// transfer is linked by the import pipeline or by hand).
final class RecordOnly extends ScheduleEffect {
  /// Creates the record-only effect.
  const RecordOnly();
}

/// The effect of matching an entry to schedule [s], decided by its type.
ScheduleEffect scheduleEffect(RecurringSchedule s) => switch (s.type) {
  ScheduleType.sip => const ClassifyAs(kind: TransactionKind.investment),
  ScheduleType.salary || ScheduleType.income => ClassifyAs(
    kind: TransactionKind.income,
    categoryId: s.categoryId,
    incomeSourceId: s.incomeSourceId,
  ),
  ScheduleType.rent ||
  ScheduleType.insurance ||
  ScheduleType.subscription ||
  ScheduleType.other => ClassifyAs(
    kind: TransactionKind.expense,
    categoryId: s.categoryId,
  ),
  ScheduleType.emi => const RecordOnly(),
};
