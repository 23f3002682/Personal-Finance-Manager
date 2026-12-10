import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../personal/domain/models.dart';
import '../../recurring/data/recurring_repository.dart';
import '../../recurring/domain/expected.dart';
import '../../recurring/domain/expected_matching.dart';
import '../../recurring/domain/schedule.dart';
import '../../recurring/domain/schedule_effect.dart';
import '../../recurring/services/recurring_service.dart';
import '../../rules/data/rule_repository.dart';
import '../../rules/domain/payee.dart';
import '../domain/import_draft.dart';
import '../domain/statement_models.dart';
import 'import_repository.dart';
import 'import_rule_suggestions.dart';
import 'import_suggestions.dart';

/// Longest month range one `RecurringService.expected` call accepts.
const _expectedChunkMonths = 120;

/// One pending schedule-month that a draft row fits.
final class ScheduleOption {
  /// Creates an option for [month] of schedule [scheduleId].
  const ScheduleOption(
    this.scheduleId,
    this.month,
    this.scheduleName,
    this.effect,
  );

  /// The schedule the row fits.
  final String scheduleId;

  /// The schedule's month the row would pay.
  final YearMonth month;

  /// The schedule's name, for display.
  final String scheduleName;

  /// What matching does to the row's classification (EMI: nothing).
  final ScheduleEffect effect;
}

/// The default decision a match to [month] of [schedule] gives a row, or
/// `null` when the schedule only records the match (EMI).
RowDecision? scheduleDefaultFor(RecurringSchedule schedule, YearMonth month) {
  final effect = scheduleEffect(schedule);
  if (effect is! ClassifyAs) return null;
  return RowDecision(
    action: RowAction.create,
    kind: effect.kind,
    categoryId: effect.categoryId,
    incomeSourceId: effect.incomeSourceId,
    scheduleId: schedule.id,
    scheduleMonth: month,
  );
}

/// Returns `true` when [decision] is a schedule's default that the user has
/// not touched: it equals [scheduleDefaultFor] its own schedule-month, as the
/// schedule in [schedules] is now.
///
/// A decision naming a schedule that no longer exists counts as a (stale)
/// default when it carries no merchant, note, correction, movement, match or
/// rule.
bool isScheduleDefaultDecision(
  RowDecision decision,
  Map<String, RecurringSchedule> schedules,
) {
  final scheduleId = decision.scheduleId;
  if (scheduleId == null) return false;
  final schedule = schedules[scheduleId];
  if (schedule == null) {
    return decision.action == RowAction.create &&
        decision.merchant == null &&
        decision.note.isEmpty &&
        decision.correction == null &&
        decision.movement == null &&
        decision.matchedEntryId == null &&
        decision.ruleId == null;
  }
  return decision == scheduleDefaultFor(schedule, decision.scheduleMonth!);
}

/// Pending schedule-months that a batch's effective [rows] fit.
///
/// Candidates are rows with a date, a positive amount and a direction, except
/// rows whose decision in [decisions] skips, adopts or links them, and the
/// rows in [excluded] (those that just got a duplicate default). Items come
/// from `RecurringService.expected` for the months around the dated rows.
/// Returns options per row ordinal, defaults (unique, preselected
/// classifying matches only) and every schedule by id.
Future<
  ({
    Map<int, List<ScheduleOption>> options,
    Map<int, RowDecision> defaults,
    Map<String, RecurringSchedule> schedules,
  })
>
_suggestScheduleMatches(
  AppDatabase db, {
  required Clock clock,
  required IdGenerator ids,
  required String accountId,
  required List<ParsedRow> rows,
  required Map<int, RowDecision> decisions,
  required Set<int> excluded,
  required Map<String, RecurringSchedule> schedules,
}) async {
  final options = <int, List<ScheduleOption>>{};
  final defaults = <int, RowDecision>{};
  LocalDate? first;
  LocalDate? last;
  for (final row in rows) {
    final date = row.date;
    if (date == null) continue;
    if (first == null || date.isBefore(first)) first = date;
    if (last == null || date.isAfter(last)) last = date;
  }
  if (first == null || last == null) {
    return (options: options, defaults: defaults, schedules: schedules);
  }

  // `expected` refuses ranges over 120 months; a long history export or a
  // mis-parsed year must not break staging, so the window is read in chunks.
  final service = RecurringService(db, clock: clock, ids: ids);
  final to = last.addDays(3).yearMonth;
  final items = <ExpectedItem>[];
  for (
    var from = first.addDays(-7).yearMonth;
    !from.isAfter(to);
    from = from.addMonths(_expectedChunkMonths)
  ) {
    final chunkEnd = from.addMonths(_expectedChunkMonths - 1);
    final view = await service.expected(
      from: from,
      to: chunkEnd.isAfter(to) ? to : chunkEnd,
    );
    items.addAll(view.items);
  }
  final candidates = <MatchCandidate>[];
  for (final row in rows) {
    final date = row.date, amount = row.amount, direction = row.direction;
    final decision = decisions[row.ordinal];
    if (date == null ||
        amount == null ||
        !amount.isPositive ||
        direction == null ||
        excluded.contains(row.ordinal) ||
        decision?.movement != null ||
        (decision != null && decision.action != RowAction.create)) {
      continue;
    }
    candidates.add(
      MatchCandidate(
        key: '${row.ordinal}',
        accountId: accountId,
        date: date,
        amount: amount,
        direction: direction,
        // Corrections never change the narration, so this is the evidence's.
        payeeKey: normalizePayee(row.narration),
      ),
    );
  }

  final suggestions = suggestExpectedMatches(
    items: items,
    schedules: schedules,
    candidates: candidates,
  );
  for (final suggestion in suggestions) {
    final schedule = schedules[suggestion.scheduleId]!;
    for (final key in suggestion.candidateKeys) {
      final ordinal = int.parse(key);
      (options[ordinal] ??= []).add(
        ScheduleOption(
          schedule.id,
          suggestion.month,
          schedule.name,
          scheduleEffect(schedule),
        ),
      );
      if (suggestion.preselectedKey != key) continue;
      final next = scheduleDefaultFor(schedule, suggestion.month);
      if (next != null) defaults[ordinal] = next;
    }
  }
  return (options: options, defaults: defaults, schedules: schedules);
}

/// Adds rule and schedule suggestions for [batchId]'s effective [rows] to
/// [base] (duplicates, manual matches, pairs, warnings) and, when
/// [applyDefaults], writes the defaults.
///
/// Authority: user decision > duplicate default > schedule default > rule
/// default. Duplicate defaults go to untouched or rule-default rows; those
/// rows are then not offered to a schedule. Every other untouched, rule- or
/// schedule-default row gets its schedule default, else its rule default; a
/// stale rule or schedule default with neither resets to
/// `RowDecision.defaultFor`.
Future<ImportSuggestions> addRowDefaults(
  ImportRepository repo,
  String batchId,
  ImportSuggestions base, {
  required RuleRepository rules,
  required String accountId,
  required AccountType? accountType,
  required List<ParsedRow> rows,
  required Map<int, RowDecision> decisions,
  required bool applyDefaults,
}) async {
  final ruleOutcomes = await suggestRuleOutcomes(
    rules,
    rows: rows,
    accountId: accountId,
    accountType: accountType,
    decisions: decisions,
  );
  final schedules = {
    for (final s in await RecurringRepository(
      repo.db,
      clock: repo.clock,
      ids: repo.ids,
    ).schedules())
      s.id: s,
  };
  final duplicateDefaulted = <int>{};
  if (applyDefaults) {
    for (final entry in base.duplicates.entries) {
      final current = decisions[entry.key];
      if (current != null &&
          (isUntouchedDefaultDecision(current) ||
              isRuleDefaultDecision(current) ||
              isScheduleDefaultDecision(current, schedules))) {
        await repo.setDecision(
          batchId,
          entry.key,
          RowDecision(
            action: RowAction.skipDuplicate,
            matchedEntryId: entry.value,
          ),
        );
        duplicateDefaulted.add(entry.key);
      }
    }
  }
  final matches = await _suggestScheduleMatches(
    repo.db,
    clock: repo.clock,
    ids: repo.ids,
    accountId: accountId,
    rows: rows,
    decisions: decisions,
    excluded: duplicateDefaulted,
    schedules: schedules,
  );
  if (applyDefaults) {
    for (final row in rows) {
      final current = decisions[row.ordinal];
      if (current == null || duplicateDefaulted.contains(row.ordinal)) {
        continue;
      }
      final isStaleable =
          isRuleDefaultDecision(current) ||
          isScheduleDefaultDecision(current, matches.schedules);
      if (!isStaleable && !isUntouchedDefaultDecision(current)) continue;
      final next =
          matches.defaults[row.ordinal] ?? ruleOutcomes.defaults[row.ordinal];
      if (next != null) {
        if (next != current) await repo.setDecision(batchId, row.ordinal, next);
      } else if (isStaleable) {
        // A stale default resets after a restage, a rule or schedule change,
        // or an outcome recorded elsewhere for its month.
        await repo.setDecision(
          batchId,
          row.ordinal,
          RowDecision.defaultFor(row),
        );
      }
    }
  }
  final namedScheduleIds = <String>{
    for (final options in matches.options.values)
      for (final option in options) option.scheduleId,
    for (final d in decisions.values)
      if (d.scheduleId != null) d.scheduleId!,
  };
  return ImportSuggestions(
    duplicates: base.duplicates,
    manualMatches: base.manualMatches,
    pairs: base.pairs,
    warnings: base.warnings,
    ruleDefaults: ruleOutcomes.defaults,
    ruleHints: ruleOutcomes.hints,
    ruleNames: ruleOutcomes.names,
    scheduleOptions: matches.options,
    scheduleDefaults: matches.defaults,
    scheduleNames: {
      for (final id in namedScheduleIds)
        if (matches.schedules[id] case final schedule?) id: schedule.name,
    },
  );
}
