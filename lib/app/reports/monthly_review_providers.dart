import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/common/id_generator.dart';
import '../../core/dates/local_date.dart';
import '../../features/ai/data/ai_insight_repository.dart';
import '../../features/recurring/data/recurring_repository.dart';
import '../../features/recurring/services/recurring_service.dart';
import '../../features/reports/domain/insights.dart';
import '../../features/reports/services/ai_monthly_review_service.dart';
import '../../features/reports/services/insight_service.dart';
import '../app_services.dart';
import 'reports_providers.dart';

/// The deterministic monthly insights service; Refresh reloads it because it
/// watches [reportServicesProvider].
final monthlyInsightServiceProvider = FutureProvider<MonthlyInsightService>((
  ref,
) async {
  final s = await ref.watch(reportServicesProvider.future);
  final app = await ref.watch(servicesProvider.future);
  return MonthlyInsightService(
    queries: s.queries,
    reports: s.reports,
    spending: s.spending,
    budgets: s.budgets,
    netWorthChange: s.netWorthChange,
    recurring: RecurringService(
      app.database,
      clock: app.clock,
      ids: const UuidGenerator(),
    ),
    schedules: RecurringRepository(
      app.database,
      clock: app.clock,
      ids: const UuidGenerator(),
    ),
    clock: app.clock,
  );
});

/// The insights of one finished month.
final monthlyInsightsProvider = FutureProvider.autoDispose
    .family<MonthlyInsights, YearMonth>((ref, month) async {
      final service = await ref.watch(monthlyInsightServiceProvider.future);
      return service.month(month);
    });

/// Builds, sends and stores AI monthly reviews (G-02).
final aiMonthlyReviewServiceProvider = FutureProvider<AiMonthlyReviewService>((
  ref,
) async {
  // Watching the report services reloads the stored review on restore and on
  // the Reports Refresh button, like the insights service above.
  await ref.watch(reportServicesProvider.future);
  final app = await ref.watch(servicesProvider.future);
  return AiMonthlyReviewService(
    repository: AiInsightRepository(
      app.database,
      clock: app.clock,
      ids: const UuidGenerator(),
    ),
  );
});

/// The stored AI review of one month, or null.
final storedMonthlyReviewProvider = FutureProvider.autoDispose
    .family<MonthlyReview?, YearMonth>((ref, month) async {
      final service = await ref.watch(aiMonthlyReviewServiceProvider.future);
      return service.stored(month);
    });
