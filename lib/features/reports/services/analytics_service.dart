import '../../../core/dates/local_date.dart';
import '../../recurring/data/recurring_repository.dart';
import '../../recurring/services/recurring_service.dart';
import '../data/report_queries.dart';
import '../domain/income_analysis.dart';
import '../domain/period.dart';
import '../domain/sip_tracker.dart';
import 'report_service.dart';

/// Income analysis and the SIP tracker (design §7), computed from the records
/// on every call; read-only.
final class AnalyticsService {
  /// Creates the service; every collaborator shares one database.
  AnalyticsService({
    required ReportQueries queries,
    required ReportService reports,
    required RecurringService recurring,
    required RecurringRepository schedules,
  }) : _queries = queries,
       _reports = reports,
       _recurring = recurring,
       _schedules = schedules;

  final ReportQueries _queries;
  final ReportService _reports;
  final RecurringService _recurring;
  final RecurringRepository _schedules;

  /// Income of [period] by source and month.
  Future<IncomeAnalysis> income(ReportPeriod period) =>
      _queries.snapshot(() async {
        final facts = await _queries.facts(period);
        // Flags only: an unrelated expenditure overflow must not fail income.
        final flags = await _reports.flags(period);
        return buildIncomeAnalysis(facts, flags);
      });

  /// The SIP schedules' months from [from] to [to]; range errors from the
  /// recurring service propagate unchanged.
  Future<SipTracker> sips(YearMonth from, YearMonth to) =>
      _queries.snapshot(() async {
        final schedules = await _schedules.schedules();
        final view = await _recurring.expected(from: from, to: to);
        return buildSipTracker(
          from: from,
          to: to,
          schedules: schedules,
          items: view.items,
          archivedAccountScheduleIds: view.archivedAccountScheduleIds,
        );
      });
}
