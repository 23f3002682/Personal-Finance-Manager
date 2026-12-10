import '../../../core/dates/local_date.dart';
import '../data/investment_repository.dart';
import '../data/price_repository.dart';
import '../domain/investment_errors.dart';
import '../domain/models.dart';
import '../domain/portfolio_value.dart';
import '../domain/valuation.dart';

/// One holding with its instrument and its value on a date.
final class HoldingValuation {
  const HoldingValuation({
    required this.holding,
    required this.instrument,
    required this.value,
  });

  final Holding holding;
  final Instrument instrument;
  final HoldingValue value;
}

/// Every holding's value on [date] and their total.
final class PortfolioValuation {
  const PortfolioValuation({
    required this.date,
    required this.holdings,
    required this.total,
  });

  final LocalDate date;
  final List<HoldingValuation> holdings;
  final PortfolioValue total;
}

/// Loads investment records and stored prices and values them (read-only; no network).
final class ValuationService {
  /// Creates a service over [investments] and [prices].
  ValuationService({
    required InvestmentRepository investments,
    required PriceRepository prices,
  }) : _investments = investments,
       _prices = prices;

  final InvestmentRepository _investments;
  final PriceRepository _prices;

  /// Value of one default-profile holding; unknown id → InvestmentException(notFound).
  Future<HoldingValue> valueHolding(String holdingId, LocalDate date) async {
    final holding = await _investments.holding(holdingId);
    if (holding == null) {
      throw const InvestmentException(InvestmentProblem.notFound);
    }
    final instrument = await _investments.instrument(holding.instrumentId);
    if (instrument == null) throw StateError('Instrument missing.');
    return _value(holding, instrument, date);
  }

  /// Every default-profile holding (repository order, closed ones included as notHeld) and the total
  /// grouped by each holding's instrument category (archived instruments and categories included).
  Future<PortfolioValuation> portfolioOn(LocalDate date) =>
      // One read transaction: every record and price comes from one snapshot.
      _investments.database.transaction(() async {
        final instruments = {
          for (final i in await _investments.instruments()) i.id: i,
        };
        final holdings = await _investments.holdings();
        // Stored price per instrument (a null is cached too), read once.
        final prices = <String, PricePoint?>{};
        final valued = <HoldingValuation>[];
        for (final holding in holdings) {
          final instrument = instruments[holding.instrumentId];
          if (instrument == null) throw StateError('Instrument missing.');
          valued.add(
            HoldingValuation(
              holding: holding,
              instrument: instrument,
              value: await _value(holding, instrument, date, prices: prices),
            ),
          );
        }
        return PortfolioValuation(
          date: date,
          holdings: List.unmodifiable(valued),
          total: totalOf([
            for (final v in valued)
              (categoryId: v.instrument.categoryId, value: v.value),
          ]),
        );
      });

  Future<HoldingValue> _value(
    Holding holding,
    Instrument instrument,
    LocalDate date, {
    Map<String, PricePoint?>? prices,
  }) async {
    final txns = await _investments.transactions(holding.id, onOrBefore: date);
    final valuations = await _investments.valuations(holding.id);
    // Only unit-valued methods have prices; never ask for the others.
    PricePoint? price;
    if (instrument.valuationMethod.usesUnits) {
      if (prices != null && prices.containsKey(instrument.id)) {
        price = prices[instrument.id];
      } else {
        price = await _prices.priceOnOrBefore(instrument.id, date);
        prices?[instrument.id] = price;
      }
    }
    return valueOn(
      date: date,
      instrument: instrument,
      holding: holding,
      txns: txns,
      valuations: valuations,
      price: price,
    );
  }
}
