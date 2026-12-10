import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/common/clock.dart';
import '../../core/common/id_generator.dart';
import '../../core/database/app_database.dart';
import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../features/income/data/income_source_repository.dart';
import '../../features/income/domain/income_source.dart';
import '../../features/income/domain/salary_detection.dart';
import '../../features/income/services/income_service.dart';
import '../../features/personal/data/category_repository.dart';
import '../../features/personal/data/personal_repository.dart';
import '../../features/personal/domain/models.dart';
import '../../features/recurring/data/recurring_repository.dart';
import '../../features/recurring/domain/expected.dart';
import '../../features/recurring/domain/expected_matching.dart';
import '../../features/recurring/domain/recurring_detector.dart';
import '../../features/recurring/domain/schedule.dart';
import '../../features/recurring/services/recurring_service.dart';
import '../../features/rules/data/rule_repository.dart';
import '../../features/rules/domain/rule.dart';
import '../../features/rules/services/learning_service.dart';
import '../../features/rules/services/rule_service.dart';
import '../app_services.dart';

/// Id generator for Phase D writes: the app's [UuidGenerator]; tests override.
final phaseDIdsProvider = Provider<IdGenerator>((ref) => const UuidGenerator());

/// Phase D repositories and services, built on the app's database and clock.
final class PhaseDServices {
  /// Builds every Phase D service from [app] with [ids].
  PhaseDServices(AppServices app, {required this.ids})
    : database = app.database,
      clock = app.clock,
      personal = app.personal,
      categories = app.categories,
      rules = RuleRepository(app.database, clock: app.clock, ids: ids),
      ruleService = RuleService(app.database, clock: app.clock, ids: ids),
      incomeSources = IncomeSourceRepository(app.database, ids: ids),
      income = IncomeService(app.database, clock: app.clock, ids: ids),
      schedules = RecurringRepository(app.database, clock: app.clock, ids: ids),
      recurring = RecurringService(app.database, clock: app.clock, ids: ids);

  final AppDatabase database;
  final Clock clock;
  final IdGenerator ids;
  final PersonalRepository personal;
  final CategoryRepository categories;
  final RuleRepository rules;
  final RuleService ruleService;
  final IncomeSourceRepository incomeSources;
  final IncomeService income;
  final RecurringRepository schedules;
  final RecurringService recurring;

  /// A new [LearningService]; its "declined" memory lives as long as it does.
  LearningService newLearning() =>
      LearningService(database, clock: clock, ids: ids);
}

final phaseDServicesProvider = FutureProvider<PhaseDServices>((ref) async {
  final app = await ref.watch(servicesProvider.future);
  return PhaseDServices(app, ids: ref.watch(phaseDIdsProvider));
});

/// Accounts, categories and income sources (archived included) for names and
/// pickers.
final class PhaseDLookups {
  /// Creates lookups from full lists.
  const PhaseDLookups({
    required this.accounts,
    required this.categories,
    required this.incomeSources,
  });

  final List<Account> accounts;
  final List<Category> categories;
  final List<IncomeSource> incomeSources;

  /// Name of account [id], or the id when it is unknown.
  String accountName(String id) =>
      accounts.where((a) => a.id == id).firstOrNull?.name ?? id;

  /// Accounts that can be picked for a new schedule.
  List<Account> get openAccounts => [
    for (final a in accounts)
      if (!a.archived) a,
  ];

  /// Unarchived income sources.
  List<IncomeSource> get openIncomeSources => [
    for (final s in incomeSources)
      if (!s.archived) s,
  ];

  /// Unarchived categories of [type].
  List<Category> categoriesOfType(CategoryType type) => [
    for (final c in categories)
      if (!c.archived && c.type == type) c,
  ];

  /// Income categories for salary/income schedules, expense ones otherwise.
  List<Category> categoriesForSchedule(ScheduleType type) => categoriesOfType(
    isIncomeSchedule(type) ? CategoryType.income : CategoryType.expense,
  );
}

/// Whether [type] is a salary or income schedule (a credit with a source).
bool isIncomeSchedule(ScheduleType type) =>
    type == ScheduleType.salary || type == ScheduleType.income;

final phaseDLookupsProvider = FutureProvider<PhaseDLookups>((ref) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  return PhaseDLookups(
    accounts: await s.personal.accounts(),
    categories: await s.categories.categories(),
    incomeSources: await s.incomeSources.list(),
  );
});

/// One rule with its computed hits (null when it has none).
typedef RuleListItem = ({Rule rule, RuleHits? hits});

/// Every rule in repository order with its hits.
final phaseDRulesProvider = FutureProvider<List<RuleListItem>>((ref) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  final rules = await s.rules.all();
  final hits = await s.rules.hits();
  return [for (final rule in rules) (rule: rule, hits: hits[rule.id])];
});

/// Income sources, archived included.
final phaseDIncomeSourcesProvider = FutureProvider<List<IncomeSource>>((
  ref,
) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  return s.incomeSources.list();
});

/// One schedule with the amount that applies this month.
typedef ScheduleListItem = ({RecurringSchedule schedule, Money currentAmount});

/// Every schedule; before its start month the start amount is "current".
final phaseDSchedulesProvider = FutureProvider<List<ScheduleListItem>>((
  ref,
) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  final month = s.clock.today().yearMonth;
  return [
    for (final schedule in await s.schedules.schedules())
      (
        schedule: schedule,
        currentAmount: schedule.amountFor(
          month.isBefore(schedule.startMonth) ? schedule.startMonth : month,
        ),
      ),
  ];
});

/// Today's month from the app clock (the Expected tab's default).
final phaseDTodayMonthProvider = FutureProvider<YearMonth>((ref) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  return s.clock.today().yearMonth;
});

/// One expected item with its schedule's name.
typedef ExpectedRow = ({ExpectedItem item, String scheduleName});

/// One ledger match suggestion with its schedule's name and candidate entries
/// in the suggestion's order.
typedef MatchSuggestionRow = ({
  ExpectedMatchSuggestion suggestion,
  String scheduleName,
  List<LedgerTransaction> candidates,
});

/// The Expected tab's content for one month.
typedef ExpectedMonth = ({
  List<ExpectedRow> items,
  List<MatchSuggestionRow> suggestions,
});

final phaseDExpectedProvider = FutureProvider.family<ExpectedMonth, YearMonth>((
  ref,
  month,
) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  final names = {
    for (final schedule in await s.schedules.schedules())
      schedule.id: schedule.name,
  };
  final view = await s.recurring.expected(from: month, to: month);
  final suggestions = await s.recurring.ledgerMatchSuggestions(
    from: month,
    to: month,
  );
  return (
    items: [
      for (final item in view.items)
        (item: item, scheduleName: names[item.scheduleId] ?? item.scheduleId),
    ],
    suggestions: [
      for (final suggestion in suggestions)
        (
          suggestion: suggestion,
          scheduleName: names[suggestion.scheduleId] ?? suggestion.scheduleId,
          candidates: [
            for (final id in suggestion.candidateKeys)
              await s.personal.entry(id),
          ],
        ),
    ],
  );
});

final phaseDSalarySuggestionsProvider = FutureProvider<List<SalarySuggestion>>((
  ref,
) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  return s.income.salarySuggestions();
});

final phaseDRecurringSuggestionsProvider =
    FutureProvider<List<RecurringSuggestion>>((ref) async {
      final s = await ref.watch(phaseDServicesProvider.future);
      return s.recurring.recurringSuggestions();
    });

/// The "unknown payees" list; reading keeps no memory, so a fresh service.
final phaseDUnknownPayeesProvider = FutureProvider<UnknownPayees>((ref) async {
  final s = await ref.watch(phaseDServicesProvider.future);
  return s.newLearning().unknownPayees();
});

/// The SnackBar text for a failed action (card rule): the message of a
/// [StateError] or [ArgumentError], otherwise a generic line.
String phaseDErrorMessage(Object error) => switch (error) {
  StateError(:final message) => message,
  ArgumentError(:final message) when message != null => '$message',
  _ => 'Something went wrong.',
};
