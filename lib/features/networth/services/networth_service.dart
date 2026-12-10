import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../../imports/data/import_repository.dart';
import '../../investments/services/valuation_service.dart';
import '../../reports/data/report_queries.dart';
import '../../reports/domain/balance_sheet.dart';
import '../../reports/domain/period.dart';
import '../../reports/domain/report_errors.dart';
import '../../reports/services/statement_gaps.dart';

/// Live net worth: balance sheets for any date up to today, computed from
/// the records on every call (nothing is stored or cached).
final class NetWorthService {
  /// Creates the service; all four collaborators share one database.
  NetWorthService({
    required ReportQueries queries,
    required ValuationService valuation,
    required ImportRepository imports,
    required Clock clock,
  }) : _queries = queries,
       _valuation = valuation,
       _imports = imports,
       _clock = clock;

  final ReportQueries _queries;
  final ValuationService _valuation;
  final ImportRepository _imports;
  final Clock _clock;

  /// The balance sheet at the end of [date]; a date after today throws
  /// [ArgumentError].
  Future<BalanceSheet> at(LocalDate date) => _atChecked(date, _clock.today());

  /// The balance sheet at the end of today.
  Future<BalanceSheet> now() {
    final today = _clock.today();
    return _atChecked(today, today);
  }

  /// One sheet per month from [first] to [last], ascending: each dated its
  /// last day, the running month dated today. Throws [ArgumentError] when
  /// [first] is after [last] or [last] is after the current month.
  Future<List<BalanceSheet>> timeline(YearMonth first, YearMonth last) async {
    final today = _clock.today();
    if (first.isAfter(last)) {
      throw ArgumentError.value(first, 'first', 'Must not be after last');
    }
    if (last.isAfter(today.yearMonth)) {
      throw ArgumentError.value(last, 'last', 'Must not be after this month');
    }
    // One snapshot so every month is read from the same state.
    return _queries.snapshot(() async {
      final sheets = <BalanceSheet>[];
      // Counted, not `next`-stepped, so December 9999 needs no later month.
      final count = last.monthsSince(first) + 1;
      for (var i = 0; i < count; i++) {
        final month = first.addMonths(i);
        final date = month == today.yearMonth ? today : month.lastDay;
        sheets.add(await _at(date, today));
      }
      return List.unmodifiable(sheets);
    });
  }

  /// [at] with [today] read once by the caller.
  Future<BalanceSheet> _atChecked(LocalDate date, LocalDate today) async {
    if (date.isAfter(today)) {
      throw ArgumentError.value(date, 'date', 'Must not be after today');
    }
    return _queries.snapshot(() => _at(date, today));
  }

  /// Every read of one sheet; call inside [ReportQueries.snapshot]. [today]
  /// is the caller's single read of the clock.
  Future<BalanceSheet> _at(LocalDate date, LocalDate today) async {
    final balances = await _queries.balances(ReportPeriod.custom(date, date));
    final PortfolioValuation portfolio;
    try {
      portfolio = await _valuation.portfolioOn(date);
    } on RangeError {
      // A portfolio total beyond 64 bits (D-061 (1)).
      throw const ReportException(ReportErrorCode.overflow);
    }
    final month = date.yearMonth;
    // The latest ended statements are the date's month and the one before.
    final firstMonth = month == YearMonth(1, 1) ? month : month.previous;
    final grid = await _imports.coverageGrid(
      firstMonth: firstMonth.firstDay,
      lastMonth: date,
    );
    final gaps = statementGaps(
      grid: grid,
      openingDates: {
        for (final balance in balances) balance.accountId: balance.openingDate,
      },
      today: today,
    );
    return buildBalanceSheet(
      date: date,
      balances: balances,
      portfolio: portfolio.total,
      holdingValues: [for (final h in portfolio.holdings) h.value],
      statementGaps: gaps,
    );
  }
}
