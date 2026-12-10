import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ai_services.dart';
import 'app_services.dart';
import 'investments/holding_detail_providers.dart';
import 'investments/investments_providers.dart';
import 'phase_d/phase_d_providers.dart';
import 'reports/reports_providers.dart';
import 'tag_providers.dart';

/// Drops every cached provider that holds user data, so a backup restore shows
/// the restored records at once. Services providers stay: they own the open
/// database. Kept in its own file so it can import the feature providers
/// without a circular import through `app_services.dart`.
void invalidateAllUserData(ProviderContainer container) {
  container
    ..invalidate(snapshotProvider)
    ..invalidate(aiClientProvider)
    ..invalidate(aiCallsThisMonthProvider)
    ..invalidate(reportServicesProvider)
    ..invalidate(investmentPortfolioProvider)
    ..invalidate(investmentLookupsProvider)
    ..invalidate(investmentPriceStatusProvider)
    ..invalidate(holdingDetailProvider)
    ..invalidate(importCoverageProvider)
    ..invalidate(bankProfilesProvider)
    ..invalidate(importBatchesProvider)
    ..invalidate(importDraftProvider)
    ..invalidate(importSuggestionsProvider)
    ..invalidate(importEvaluationProvider)
    ..invalidate(rememberedPasswordProvider)
    ..invalidate(phaseDLookupsProvider)
    ..invalidate(phaseDRulesProvider)
    ..invalidate(phaseDIncomeSourcesProvider)
    ..invalidate(phaseDSchedulesProvider)
    ..invalidate(phaseDTodayMonthProvider)
    ..invalidate(phaseDExpectedProvider)
    ..invalidate(phaseDSalarySuggestionsProvider)
    ..invalidate(phaseDRecurringSuggestionsProvider)
    ..invalidate(phaseDUnknownPayeesProvider)
    ..invalidate(tagsProvider)
    ..invalidate(entryTagsProvider);
}
