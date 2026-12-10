import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../../investments/data/investment_repository.dart';
import '../../investments/domain/investment_errors.dart';
import '../../investments/domain/models.dart';
import '../../investments/domain/valuation.dart';
import '../../investments/services/valuation_service.dart';
import '../domain/holding_growth.dart';
import '../domain/investments_report.dart';
import '../domain/report_errors.dart';

/// The investments report and growth series (design §7, D-065 f), computed
/// from the records on every call (nothing is stored or cached).
final class InvestmentsReportService {
  /// Creates the service; both collaborators share one database.
  InvestmentsReportService({
    required InvestmentRepository investments,
    required ValuationService valuation,
    required Clock clock,
  }) : _investments = investments,
       _valuation = valuation,
       _clock = clock;

  final InvestmentRepository _investments;
  final ValuationService _valuation;
  final Clock _clock;

  /// The report on [date]; throws [ArgumentError] when [date] is after today.
  Future<InvestmentsReport> report(LocalDate date) async {
    if (date.isAfter(_clock.today())) {
      throw ArgumentError.value(date, 'date', 'Must not be after today');
    }
    // One snapshot: the nested valuation transaction becomes a savepoint.
    final inputs = await _investments.database.transaction(() async {
      final portfolio = await _portfolioOn(date);
      final classes = {
        for (final c in await _investments.categories()) c.id: c.assetClass,
      };
      return <HoldingInput>[
        for (final v in portfolio.holdings)
          (
            holding: v.holding,
            instrument: v.instrument,
            assetClass:
                classes[v.instrument.categoryId] ??
                (throw StateError('Invalid investment row')),
            value: v.value,
            txns: await _investments.transactions(v.holding.id),
          ),
      ];
    });
    return buildInvestmentsReport(date: date, inputs: inputs);
  }

  /// One holding's value and net invested at each of [growthDates]; an
  /// unknown holding → InvestmentException(notFound).
  Future<List<GrowthPoint>> holdingGrowth(
    String holdingId,
    YearMonth first,
    YearMonth last,
  ) async {
    final dates = growthDates(first, last, _clock.today());
    return _investments.database.transaction(() async {
      if (await _investments.holding(holdingId) == null) {
        throw const InvestmentException(InvestmentProblem.notFound);
      }
      final txns = await _investments.transactions(holdingId);
      return [
        for (final d in dates)
          growthPoint(
            date: d,
            value: await _guard(() => _valuation.valueHolding(holdingId, d)),
            txns: txns,
          ),
      ];
    });
  }

  /// The portfolio's value and net invested at each of [growthDates]; only
  /// holdings held on a date count towards its invested (as in [report]).
  Future<List<GrowthPoint>> portfolioGrowth(
    YearMonth first,
    YearMonth last,
  ) async {
    final dates = growthDates(first, last, _clock.today());
    return _investments.database.transaction(() async {
      final txnsByHolding = <String, List<InvestmentTxn>>{
        for (final h in await _investments.holdings())
          h.id: await _investments.transactions(h.id),
      };
      final points = <GrowthPoint>[];
      for (final d in dates) {
        final portfolio = await _portfolioOn(d);
        points.add(
          portfolioGrowthPoint(
            date: d,
            total: portfolio.total,
            txnsPerHolding: [
              for (final v in portfolio.holdings)
                if (v.value.basis != ValueBasis.notHeld)
                  txnsByHolding[v.holding.id] ?? const [],
            ],
          ),
        );
      }
      return points;
    });
  }

  Future<PortfolioValuation> _portfolioOn(LocalDate date) =>
      _guard(() => _valuation.portfolioOn(date));

  /// Maps a 64-bit [RangeError] to ReportException(overflow) (D-061 1, as in
  /// `NetWorthService`).
  Future<T> _guard<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on RangeError {
      throw const ReportException(ReportErrorCode.overflow);
    }
  }
}
