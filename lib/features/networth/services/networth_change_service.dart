import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../investments/data/investment_repository.dart';
import '../../investments/data/price_repository.dart';
import '../../investments/domain/investment_codes.dart';
import '../../investments/services/valuation_service.dart';
import '../../reports/data/report_queries.dart';
import '../../reports/domain/facts.dart';
import '../../reports/domain/networth_change.dart';
import '../../reports/domain/period.dart';
import '../../reports/services/report_service.dart';
import 'networth_service.dart';

/// The net-worth change split of a period (design §4.5), computed from the
/// records on every call (nothing is stored or cached).
final class NetWorthChangeService {
  /// Creates the service; every collaborator shares one database.
  NetWorthChangeService({
    required ReportQueries queries,
    required ReportService reports,
    required NetWorthService netWorth,
    required InvestmentRepository investments,
    required PriceRepository prices,
    required ValuationService valuation,
    required Clock clock,
  }) : _queries = queries,
       _reports = reports,
       _netWorth = netWorth,
       _investments = investments,
       _prices = prices,
       _valuation = valuation,
       _clock = clock;

  final ReportQueries _queries;
  final ReportService _reports;
  final NetWorthService _netWorth;
  final InvestmentRepository _investments;
  final PriceRepository _prices;
  final ValuationService _valuation;
  final Clock _clock;

  /// The split of [period]; throws [ArgumentError] when the period ends
  /// after today or starts on 0001-01-01.
  Future<NetWorthChange> change(ReportPeriod period) async {
    if (period.to.isAfter(_clock.today())) {
      throw ArgumentError.value(period, 'period', 'Must not end after today');
    }
    if (period.from == LocalDate(1, 1, 1)) {
      throw ArgumentError.value(period, 'period', 'Must not start in 0001');
    }
    // One snapshot: nested service calls become savepoints.
    return _queries.snapshot(() async {
      final opening = await _netWorth.at(period.from.addDays(-1));
      final closing = await _netWorth.at(period.to);
      final incomeExpenditure = await _reports.incomeExpenditure(period);
      final balanceChange = await _reports.balanceChange(period);
      final balances = await _queries.balances(period);
      final flows = await _holdingFlows(period);
      return buildNetWorthChange(
        period: period,
        opening: opening,
        closing: closing,
        incomeExpenditure: incomeExpenditure,
        balanceChange: balanceChange,
        balances: balances,
        capitalFlows: flows.capitalFlows,
        addedWithoutCost: flows.addedWithoutCost,
      );
    });
  }

  /// Capital flows and no-cost additions of every holding inside [period].
  Future<({Money capitalFlows, Money? addedWithoutCost})> _holdingFlows(
    ReportPeriod period,
  ) async {
    final instruments = {
      for (final i in await _investments.instruments()) i.id: i,
    };
    final flows = <Money>[];
    final additions = <Money>[];
    var unknown = false;
    for (final holding in await _investments.holdings()) {
      final instrument = instruments[holding.instrumentId];
      if (instrument == null) throw StateError('Instrument missing.');
      final usesUnits = instrument.valuationMethod.usesUnits;
      final valuedDates = <LocalDate>{};
      final txns = await _investments.transactions(
        holding.id,
        onOrBefore: period.to,
      );
      for (final txn in txns) {
        if (txn.date.isBefore(period.from)) continue;
        flows.add(capitalFlowOf(txn));
        if (!isAddedWithoutCost(txn)) continue;
        final Money? value;
        if (usesUnits) {
          final stored = await _prices.priceOnOrBefore(instrument.id, txn.date);
          value = unitAdditionValue(txn, stored?.price ?? txn.price);
        } else {
          if (txn.type != InvestmentTxnType.opening) {
            throw StateError('Invalid investment row');
          }
          // The value on a date already holds every addition of that date.
          if (!valuedDates.add(txn.date)) continue;
          value = (await _valuation.valueHolding(holding.id, txn.date)).value;
        }
        if (value == null) {
          unknown = true;
        } else {
          additions.add(value);
        }
      }
    }
    return (
      capitalFlows: reportSum(flows),
      addedWithoutCost: unknown ? null : reportSum(additions),
    );
  }
}
