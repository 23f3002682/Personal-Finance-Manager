import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/common/clock.dart';
import '../../core/common/id_generator.dart';
import '../../core/dates/local_date.dart';
import '../../features/budgets/data/budget_repository.dart';
import '../../features/budgets/services/budget_service.dart';
import '../../features/imports/data/import_repository.dart';
import '../../features/income/data/income_source_repository.dart';
import '../../features/networth/services/networth_change_service.dart';
import '../../features/networth/services/networth_service.dart';
import '../../features/reports/data/report_queries.dart';
import '../../features/reports/domain/balance_sheet.dart';
import '../../features/reports/domain/cash_flow.dart';
import '../../features/reports/domain/income_expenditure.dart';
import '../../features/reports/domain/networth_change.dart';
import '../../features/reports/domain/period.dart';
import '../../features/reports/domain/report_errors.dart';
import '../../features/reports/services/investments_report_service.dart';
import '../../features/reports/services/report_service.dart';
import '../../features/reports/services/spending_service.dart';
import '../../features/settings/data/settings_repository.dart';
import '../app_services.dart';
import '../investments/investments_providers.dart';

/// Report, net-worth and budget services over the app's database and clock.
final class ReportServices {
  /// Builds every report service from [app] and [investments].
  ReportServices(AppServices app, InvestmentServices investments)
    : this._(app, investments, _readOnlyImports(app));

  ReportServices._(
    AppServices app,
    InvestmentServices investments,
    ImportRepository imports,
  ) : clock = app.clock,
      settings = app.settings,
      queries = ReportQueries(app.database),
      budgetRepository = BudgetRepository(app.database) {
    reports = ReportService(queries: queries, imports: imports, clock: clock);
    spending = SpendingService(
      queries: queries,
      reports: reports,
      categories: app.categories,
    );
    netWorth = NetWorthService(
      queries: queries,
      valuation: investments.valuation,
      imports: imports,
      clock: clock,
    );
    netWorthChange = NetWorthChangeService(
      queries: queries,
      reports: reports,
      netWorth: netWorth,
      investments: investments.investments,
      prices: investments.prices,
      valuation: investments.valuation,
      clock: clock,
    );
    investmentsReport = InvestmentsReportService(
      investments: investments.investments,
      valuation: investments.valuation,
      clock: clock,
    );
    budgets = BudgetService(
      budgets: budgetRepository,
      spending: spending,
      categories: app.categories,
    );
  }

  // Only read from: nothing writes ids through it.
  static ImportRepository _readOnlyImports(AppServices app) => ImportRepository(
    app.database,
    clock: app.clock,
    ids: const UuidGenerator(),
  );

  final Clock clock;
  final SettingsRepository settings;
  final ReportQueries queries;
  late final ReportService reports;
  late final SpendingService spending;
  late final NetWorthService netWorth;
  late final NetWorthChangeService netWorthChange;
  late final InvestmentsReportService investmentsReport;
  final BudgetRepository budgetRepository;
  late final BudgetService budgets;
}

/// One instance per app run; Refresh invalidates it to reload every report.
final reportServicesProvider = FutureProvider<ReportServices>(
  (ref) async => ReportServices(
    await ref.watch(servicesProvider.future),
    await ref.watch(investmentServicesProvider.future),
  ),
);

/// Today and the financial-year start month, for the period picker.
typedef ReportSetup = ({LocalDate today, int fyStartMonth});

final reportSetupProvider = FutureProvider.autoDispose<ReportSetup>((
  ref,
) async {
  final s = await ref.watch(reportServicesProvider.future);
  return (
    today: s.clock.today(),
    fyStartMonth: await s.settings.financialYearStartMonth(),
  );
});

/// Id → name maps for report lines; a missing id never shows raw.
final class ReportLookups {
  /// Creates lookups from the four maps.
  ReportLookups({
    required this.accounts,
    required this.categories,
    required this.incomeSources,
    required this.instrumentCategories,
  });

  final Map<String, String> accounts;
  final Map<String, String> categories;
  final Map<String, String> incomeSources;
  final Map<String, String> instrumentCategories;

  String account(String id) => accounts[id] ?? 'Unknown';

  /// A `null` category is shown as `Uncategorized`.
  String category(String? id) =>
      id == null ? 'Uncategorized' : categories[id] ?? 'Unknown';

  String incomeSource(String id) => incomeSources[id] ?? 'Unknown';

  String instrumentCategory(String id) => instrumentCategories[id] ?? 'Unknown';
}

final reportLookupsProvider = FutureProvider.autoDispose<ReportLookups>((
  ref,
) async {
  // Watched first so Refresh reloads the names too.
  await ref.watch(reportServicesProvider.future);
  final app = await ref.watch(servicesProvider.future);
  final investments = await ref.watch(investmentServicesProvider.future);
  return loadReportLookups(app, investments);
});

/// Loads the id → name maps for report lines.
Future<ReportLookups> loadReportLookups(
  AppServices app,
  InvestmentServices investments,
) async {
  final sources = IncomeSourceRepository(
    app.database,
    ids: const UuidGenerator(),
  );
  return ReportLookups(
    accounts: {for (final a in await app.personal.accounts()) a.id: a.name},
    categories: {
      for (final c in await app.categories.categories()) c.id: c.name,
    },
    incomeSources: {for (final s in await sources.list()) s.id: s.name},
    instrumentCategories: {
      for (final c in await investments.investments.categories()) c.id: c.name,
    },
  );
}

/// The Income & Expenditure statement and its savings rate (D-065 e).
typedef IncomeExpenditureView = ({
  IncomeExpenditure statement,
  int? savingsRateBp,
});

final incomeExpenditureProvider = FutureProvider.autoDispose
    .family<IncomeExpenditureView, ReportPeriod>((ref, period) async {
      final s = await ref.watch(reportServicesProvider.future);
      final statement = await s.reports.incomeExpenditure(period);
      return (
        statement: statement,
        savingsRateBp: savingsRateBp(
          saved: statement.saved,
          income: statement.income,
        ),
      );
    });

final balanceSheetProvider = FutureProvider.autoDispose
    .family<BalanceSheet, LocalDate>((ref, date) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.netWorth.at(date);
    });

final cashFlowProvider = FutureProvider.autoDispose
    .family<CashFlow, ReportPeriod>((ref, period) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.reports.cashFlow(period);
    });

/// A fixed, data-free message for a failed report.
String reportErrorMessage(Object error) => switch (error) {
  ReportException(code: ReportErrorCode.overflow) =>
    'Totals are too large to show.',
  _ => 'Could not load this report.',
};
