import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import '../../recurring/data/recurring_repository.dart';
import '../../recurring/domain/schedule.dart';
import '../../rules/data/rule_repository.dart';
import '../../rules/domain/payee.dart';
import '../../rules/domain/rule.dart';
import '../../rules/services/rule_service.dart';
import '../../settings/data/settings_repository.dart';
import '../data/income_source_repository.dart';
import '../domain/income_source.dart';
import '../domain/salary_detection.dart';

/// Setting holding the payee keys the user said are not salary.
const String salaryDeclinedPayeesKey = 'salaryDeclinedPayees';

/// What "Yes, this is my salary" created.
final class SalaryAccepted {
  /// Creates the outcome of [IncomeService.acceptSalary].
  const SalaryAccepted({
    required this.source,
    required this.rule,
    required this.schedule,
    required this.entriesClassified,
  });

  /// The new income source.
  final IncomeSource source;

  /// The new manual rule (payee + credit to income).
  final Rule rule;

  /// The new schedule, or `null` when none was asked for.
  final RecurringSchedule? schedule;

  /// Open entries the rule classified right away.
  final int entriesClassified;
}

/// Salary suggestions and their answers (design §5, D-048, D-049).
final class IncomeService {
  /// Creates a service backed by [db]; builds its repositories and services.
  IncomeService(this.db, {required Clock clock, required IdGenerator ids})
    : _clock = clock,
      _sources = IncomeSourceRepository(db, ids: ids),
      _rules = RuleRepository(db, clock: clock, ids: ids),
      _ruleService = RuleService(db, clock: clock, ids: ids),
      _schedules = RecurringRepository(db, clock: clock, ids: ids),
      _settings = SettingsRepository(db);

  /// Database holding the ledger, rules, sources and schedules.
  final AppDatabase db;

  final Clock _clock;
  final IncomeSourceRepository _sources;
  final RuleRepository _rules;
  final RuleService _ruleService;
  final RecurringRepository _schedules;
  final SettingsRepository _settings;

  /// Payers whose credits look like a monthly salary. Nothing is written.
  Future<List<SalarySuggestion>> salarySuggestions() async {
    final today = _clock.today();
    final from = today.yearMonth.addMonths(-4).firstDay;
    final declined = await _readKeys(_settings, salaryDeclinedPayeesKey);
    final e = db.ledgerEntries;
    final a = db.accounts;
    final query = db.select(e).join([innerJoin(a, a.id.equalsExp(e.accountId))])
      ..where(e.date.isBetweenValues(from.toIso(), today.toIso()))
      ..orderBy([OrderingTerm.asc(e.date), OrderingTerm.asc(e.id)]);
    final entries = [
      for (final row in await query.get())
        _salaryEntry(row.readTable(e), row.readTable(a)),
    ];
    return detectSalary(
      entries: entries,
      today: today,
      declinedPayeeKeys: declined,
    );
  }

  /// "Yes": creates the income source, a manual rule applied to the open
  /// entries it wins and, when [createSchedule], a schedule. One transaction.
  ///
  /// [scheduleType] must be [ScheduleType.salary] or [ScheduleType.income].
  Future<SalaryAccepted> acceptSalary(
    SalarySuggestion suggestion, {
    required String sourceName,
    required ScheduleType scheduleType,
    required String categoryId,
    bool createSchedule = true,
  }) async {
    if (scheduleType != ScheduleType.salary &&
        scheduleType != ScheduleType.income) {
      throw ArgumentError('The schedule type must be salary or income.');
    }
    final payeeKey = suggestion.payeeKey;
    final conditions = <RuleCondition>[
      PayeeEquals(payeeKey),
      const DirectionIs(EntryDirection.credit),
    ];
    return db.transaction(() async {
      if (await _rules.byConditions(RuleSource.manual, conditions) != null) {
        throw StateError('A rule for this payer already exists.');
      }
      final source = await _sources.create(
        name: sourceName,
        type: scheduleType == ScheduleType.salary
            ? IncomeSourceType.salary
            : IncomeSourceType.other,
      );
      final rule = await _rules.create(
        name: sourceName,
        source: RuleSource.manual,
        conditions: conditions,
        actions: RuleActions(
          kind: TransactionKind.income,
          categoryId: categoryId,
          incomeSourceId: source.id,
        ),
      );
      final classified = await _ruleService.applyToUnreviewed(
        await _ruleService.previewApplyToUnreviewed(onlyRuleId: rule.id),
      );
      final schedule = createSchedule
          ? await _schedules.create(
              name: sourceName,
              type: scheduleType,
              dayOfMonth: suggestion.dayOfMonth,
              accountId: suggestion.accountId,
              matchKey: payeeKey,
              incomeSourceId: source.id,
              categoryId: categoryId,
              startMonth: suggestion.months.first,
              amount: suggestion.latestAmount,
            )
          : null;
      return SalaryAccepted(
        source: source,
        rule: rule,
        schedule: schedule,
        entriesClassified: classified,
      );
    });
  }

  /// "No": remembers [payeeKey] so it is not suggested again.
  Future<void> declineSalary(String payeeKey) => db.transaction(
    () => _addKey(_settings, salaryDeclinedPayeesKey, payeeKey),
  );

  SalaryEntry _salaryEntry(LedgerRow entry, AccountRow account) => SalaryEntry(
    entryId: entry.id,
    accountId: entry.accountId,
    accountType: AccountType.values.byName(account.type),
    date: LocalDate.parse(entry.date),
    amount: Money(entry.amountPaise),
    direction: EntryDirection.values.byName(entry.direction),
    kind: TransactionKind.values.byName(entry.kind),
    payeeKey: normalizePayee(entry.narration),
    incomeSourceId: entry.incomeSourceId,
  );
}

/// The string list stored under [key]; a missing key is an empty set.
Future<Set<String>> _readKeys(SettingsRepository settings, String key) async {
  final value = await settings.read(key);
  if (value == null) return {};
  if (value is! List || value.any((item) => item is! String)) {
    throw StateError('Setting $key is unreadable.');
  }
  return value.cast<String>().toSet();
}

/// Adds [item] to the sorted, duplicate-free list stored under [key].
Future<void> _addKey(
  SettingsRepository settings,
  String key,
  String item,
) async {
  final items = await _readKeys(settings, key)
    ..add(item);
  await settings.write(key, items.toList()..sort());
}
