import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../budgets/services/budget_service.dart';
import '../../networth/services/networth_change_service.dart';
import '../../recurring/data/recurring_repository.dart';
import '../../recurring/domain/expected.dart';
import '../../recurring/services/recurring_service.dart';
import '../data/report_queries.dart';
import '../domain/insight_rules.dart';
import '../domain/insight_thresholds.dart';
import '../domain/insights.dart';
import '../domain/networth_change.dart';
import '../domain/period.dart';
import 'report_service.dart';
import 'spending_service.dart';

/// The deterministic insights of a finished month (design §6.6, D-067 a);
/// every collaborator uses the same database.
final class MonthlyInsightService {
  /// Creates the service.
  MonthlyInsightService({
    required ReportQueries queries,
    required ReportService reports,
    required SpendingService spending,
    required BudgetService budgets,
    required NetWorthChangeService netWorthChange,
    required RecurringService recurring,
    required RecurringRepository schedules,
    required Clock clock,
  }) : _queries = queries,
       _reports = reports,
       _spending = spending,
       _budgets = budgets,
       _netWorthChange = netWorthChange,
       _recurring = recurring,
       _schedules = schedules,
       _clock = clock;

  final ReportQueries _queries;
  final ReportService _reports;
  final SpendingService _spending;
  final BudgetService _budgets;
  final NetWorthChangeService _netWorthChange;
  final RecurringService _recurring;
  final RecurringRepository _schedules;
  final Clock _clock;

  /// The insights of [month]; read-only, never writes. Throws [ArgumentError]
  /// when [month] is before year 2 or its last day is after today.
  Future<MonthlyInsights> month(YearMonth month) async {
    if (month.year < 2 || month.lastDay.isAfter(_clock.today())) {
      throw ArgumentError('Month is not finished');
    }
    final period = ReportPeriod.month(month);
    final previous = [
      for (var i = 1; i <= insightAverageMonths; i++) month.addMonths(-i),
    ];
    return _queries.snapshot(() async {
      final spending = await _spending.byCategory(period);
      final previousSpending = [
        for (final m in previous)
          await _spending.byCategory(ReportPeriod.month(m)),
      ];
      final merchants = await _spending.byMerchant(period);
      final seenBefore = await _queries.merchantsBefore(month.firstDay);
      final expenses = await _queries.expenses(
        month.addMonths(-largeTransactionMedianMonths).firstDay,
        month.lastDay,
      );
      final budget = await _budgets.month(month);
      final rate = await _savingsRate(month);
      final previousRates = [for (final m in previous) await _savingsRate(m)];
      final change = await _netWorthChange.change(period);
      final first = await _queries.firstEntryDate();
      final recurring = await _recurringDifferences(month);
      return buildMonthlyInsights(
        InsightInputs(
          month: month,
          firstEntryMonth: first?.yearMonth,
          spending: spending,
          previousSpending: previousSpending,
          merchants: merchants,
          merchantsSeenBefore: seenBefore,
          expenses: expenses,
          budget: budget,
          savingsRateBp: rate,
          previousSavingsRatesBp: previousRates,
          netWorthChange: change,
          recurring: recurring,
          // Statement flags merged with the valuation flags (F15-1).
          flags: change.flags,
        ),
      );
    });
  }

  Future<int?> _savingsRate(YearMonth month) async {
    final ie = await _reports.incomeExpenditure(ReportPeriod.month(month));
    return savingsRateBp(saved: ie.saved, income: ie.income);
  }

  Future<List<RecurringDifference>> _recurringDifferences(
    YearMonth month,
  ) async {
    final view = await _recurring.expected(from: month, to: month);
    final outcomes = await _schedules.outcomes(from: month, to: month);
    final names = {
      for (final schedule in await _schedules.schedules())
        schedule.id: schedule.name,
    };
    return [
      for (final item in view.items)
        if (item.status == ExpectedStatus.matched && item.amountDiffers)
          RecurringDifference(
            scheduleId: item.scheduleId,
            scheduleName: names[item.scheduleId] ?? _invalid(),
            expected: item.amount,
            actual: _matchedAmount(outcomes, item),
          ),
    ];
  }
}

Never _invalid() => throw StateError('Invalid recurring outcome');

Money _matchedAmount(List<ExpectedOutcome> outcomes, ExpectedItem item) {
  for (final outcome in outcomes) {
    if (outcome.scheduleId == item.scheduleId && outcome.month == item.month) {
      return outcome.matchedAmount ?? _invalid();
    }
  }
  _invalid();
}
