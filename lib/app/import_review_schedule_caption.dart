part of 'import_review_screen.dart';

const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// `Nov 2026` for [month].
String _monthLabel(YearMonth month) =>
    '${_monthNames[month.month - 1]} ${month.year}';

extension _ScheduleCaption on _ImportReviewScreenState {
  /// Caption naming the schedule-month a row's decision pays, if any.
  List<Widget> _scheduleCaptions(RowDecision dec, Map<String, String> names) {
    final scheduleId = dec.scheduleId;
    if (scheduleId == null) return const [];
    return [
      Text(
        'Schedule: ${names[scheduleId] ?? '(deleted)'}, '
        '${_monthLabel(dec.scheduleMonth!)}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ];
  }

  /// Row-menu items: "Not this schedule" for a matched row, else one
  /// "Match to" item per schedule option (none for a linked row).
  List<PopupMenuEntry<({RowAction action, String? matchedEntryId})>>
  _scheduleItems(
    RowDecision dec,
    List<ScheduleOption> options,
    void Function(RowDecision) save,
  ) {
    if (dec.action != RowAction.create || dec.movement != null) return const [];
    // These items carry no value: onTap saves, so the action switch never
    // sees them and the current-action highlight is unchanged.
    if (dec.scheduleId != null) {
      return [
        PopupMenuItem(
          onTap: () => save(_withSchedule(dec, null)),
          child: const Text('Not this schedule'),
        ),
      ];
    }
    return [
      for (final option in options)
        PopupMenuItem(
          onTap: () => save(_withSchedule(dec, option)),
          child: Text(
            'Match to ${option.scheduleName}, ${_monthLabel(option.month)}',
          ),
        ),
    ];
  }
}

/// [dec] matched to [option] (or unmatched when `null`), everything else
/// kept. An unclassified row matched to a classifying schedule takes the
/// schedule's classification.
RowDecision _withSchedule(RowDecision dec, ScheduleOption? option) {
  final effect = option?.effect;
  final classify =
      effect is ClassifyAs && dec.kind == TransactionKind.unclassified;
  return RowDecision(
    action: dec.action,
    kind: classify ? effect.kind : dec.kind,
    categoryId: classify ? effect.categoryId : dec.categoryId,
    merchant: dec.merchant,
    note: dec.note,
    correction: dec.correction,
    movement: dec.movement,
    matchedEntryId: dec.matchedEntryId,
    ruleId: dec.ruleId,
    incomeSourceId: classify ? effect.incomeSourceId : dec.incomeSourceId,
    scheduleId: option?.scheduleId,
    scheduleMonth: option?.month,
  );
}
