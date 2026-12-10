import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../features/income/domain/income_source.dart';
import '../../features/income/domain/salary_detection.dart';
import '../../features/income/services/income_service.dart';
import '../../features/personal/domain/models.dart';
import '../../features/recurring/domain/recurring_detector.dart';
import '../../features/recurring/domain/schedule.dart';
import '../../features/rules/services/learning_service.dart';
import '../../features/rules/services/rule_service.dart';
import '../app_services.dart';
import 'phase_d_providers.dart';

final phaseDActionsProvider = Provider<PhaseDActions>(PhaseDActions.new);

/// Provider-bound actions so widgets never call the services directly; each
/// invalidates what it changed.
final class PhaseDActions {
  PhaseDActions(this._ref);

  final Ref _ref;

  Future<PhaseDServices> get _s => _ref.read(phaseDServicesProvider.future);

  void _invalidateLedgerViews() {
    _ref.invalidate(phaseDRulesProvider);
    _ref.invalidate(phaseDUnknownPayeesProvider);
    _ref.invalidate(phaseDSalarySuggestionsProvider);
    _ref.invalidate(phaseDRecurringSuggestionsProvider);
    _ref.invalidate(phaseDExpectedProvider);
    _ref.invalidate(snapshotProvider);
  }

  void _invalidateSchedules() {
    _ref.invalidate(phaseDSchedulesProvider);
    _ref.invalidate(phaseDExpectedProvider);
    _ref.invalidate(phaseDRecurringSuggestionsProvider);
  }

  void _invalidateSources() {
    _ref.invalidate(phaseDIncomeSourcesProvider);
    _ref.invalidate(phaseDLookupsProvider);
  }

  // Rules.

  Future<void> setRuleEnabled(String id, bool enabled) async {
    await (await _s).rules.setEnabled(id, enabled);
    _ref.invalidate(phaseDRulesProvider);
  }

  Future<void> deleteRule(String id) async {
    await (await _s).rules.delete(id);
    _invalidateLedgerViews();
  }

  /// Dry run of "apply rules to unreviewed entries"; nothing is written.
  Future<RuleApplyPreview> previewApply() async =>
      (await _s).ruleService.previewApplyToUnreviewed();

  /// Applies [preview]; returns the number of entries changed.
  Future<int> apply(RuleApplyPreview preview) async {
    final changed = await (await _s).ruleService.applyToUnreviewed(preview);
    _invalidateLedgerViews();
    return changed;
  }

  // Income sources.

  Future<void> createIncomeSource(String name, IncomeSourceType type) async {
    await (await _s).incomeSources.create(name: name, type: type);
    _invalidateSources();
  }

  Future<void> renameIncomeSource(IncomeSource source, String name) async {
    await (await _s).incomeSources.update(
      source.id,
      name: name,
      type: source.type,
    );
    _invalidateSources();
  }

  Future<void> setIncomeSourceArchived(String id, bool archived) async {
    await (await _s).incomeSources.setArchived(id, archived);
    _invalidateSources();
  }

  // Schedules.

  Future<void> createSchedule({
    required String name,
    required ScheduleType type,
    required int dayOfMonth,
    required String accountId,
    String? counterAccountId,
    String? categoryId,
    String? incomeSourceId,
    String? matchKey,
    required YearMonth startMonth,
    required Money amount,
  }) async {
    await (await _s).schedules.create(
      name: name,
      type: type,
      dayOfMonth: dayOfMonth,
      accountId: accountId,
      counterAccountId: counterAccountId,
      categoryId: categoryId,
      incomeSourceId: incomeSourceId,
      matchKey: matchKey,
      startMonth: startMonth,
      amount: amount,
    );
    _invalidateSchedules();
  }

  /// Pauses or resumes [schedule]; every other field stays.
  Future<void> setScheduleActive(RecurringSchedule schedule, bool active) =>
      _update(schedule, endMonth: schedule.endMonth, active: active);

  /// Sets (or with null clears) the end month of [schedule].
  Future<void> setScheduleEndMonth(
    RecurringSchedule schedule,
    YearMonth? endMonth,
  ) => _update(schedule, endMonth: endMonth, active: schedule.active);

  Future<void> _update(
    RecurringSchedule schedule, {
    required YearMonth? endMonth,
    required bool active,
  }) async {
    await (await _s).schedules.update(
      schedule.id,
      name: schedule.name,
      dayOfMonth: schedule.dayOfMonth,
      categoryId: schedule.categoryId,
      incomeSourceId: schedule.incomeSourceId,
      matchKey: schedule.matchKey,
      amountToleranceBp: schedule.amountToleranceBp,
      endMonth: endMonth,
      active: active,
    );
    _invalidateSchedules();
  }

  // Expected.

  Future<void> skip(String scheduleId, YearMonth month) async {
    await (await _s).schedules.skip(scheduleId, month);
    _invalidateSchedules();
  }

  Future<void> unskip(String scheduleId, YearMonth month) async {
    await (await _s).schedules.unskip(scheduleId, month);
    _invalidateSchedules();
  }

  Future<void> unmatch(String scheduleId, YearMonth month) async {
    await (await _s).schedules.unmatch(scheduleId, month);
    _invalidateSchedules();
    _invalidateLedgerViews();
  }

  Future<void> confirmMatch(
    String scheduleId,
    YearMonth month,
    String entryId,
  ) async {
    await (await _s).recurring.confirmMatch(scheduleId, month, entryId);
    _invalidateSchedules();
    _invalidateLedgerViews();
  }

  // Suggestions.

  Future<SalaryAccepted> acceptSalary(
    SalarySuggestion suggestion, {
    required String sourceName,
    required ScheduleType scheduleType,
    required String categoryId,
    required bool createSchedule,
  }) async {
    final accepted = await (await _s).income.acceptSalary(
      suggestion,
      sourceName: sourceName,
      scheduleType: scheduleType,
      categoryId: categoryId,
      createSchedule: createSchedule,
    );
    _invalidateSources();
    _invalidateSchedules();
    _invalidateLedgerViews();
    return accepted;
  }

  Future<void> declineSalary(SalarySuggestion suggestion) async {
    await (await _s).income.declineSalary(suggestion.payeeKey);
    _ref.invalidate(phaseDSalarySuggestionsProvider);
  }

  Future<void> acceptRecurring(
    RecurringSuggestion suggestion, {
    required String name,
    required ScheduleType type,
    String? categoryId,
  }) async {
    await (await _s).recurring.acceptRecurring(
      suggestion,
      name: name,
      type: type,
      categoryId: categoryId,
    );
    _invalidateSchedules();
  }

  Future<void> dismissRecurring(RecurringSuggestion suggestion) async {
    await (await _s).recurring.dismissRecurring(suggestion);
    _ref.invalidate(phaseDRecurringSuggestionsProvider);
  }

  /// Classifies an unknown-payee group with the screen's [learning] service.
  Future<GroupClassification> classifyGroup(
    LearningService learning,
    UnknownPayee group, {
    required TransactionKind kind,
    String? categoryId,
    String? merchant,
    String? incomeSourceId,
  }) async {
    final result = await learning.classifyGroup(
      group.payeeKey,
      group.direction,
      kind: kind,
      categoryId: categoryId,
      merchant: merchant,
      incomeSourceId: incomeSourceId,
    );
    _invalidateLedgerViews();
    return result;
  }

  /// "Yes" to the learning question; returns the number of entries changed.
  Future<int> acceptLearning(
    LearningService learning,
    LearningQuestion question,
  ) async {
    final changed = await learning.accept(question);
    _invalidateLedgerViews();
    return changed;
  }
}
