import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../core/money/quantity.dart';
import '../../features/investments/domain/holding_position.dart';
import '../../features/investments/domain/investment_errors.dart';
import '../../features/investments/domain/models.dart';
import '../../features/investments/domain/valuation.dart';
import '../../features/investments/domain/xirr.dart';
import 'investments_providers.dart';

/// Everything the holding detail screen shows, calculated by the merged
/// domain functions (nothing is calculated in widgets).
final class HoldingDetail {
  const HoldingDetail({
    required this.today,
    required this.holding,
    required this.instrument,
    required this.category,
    required this.txns,
    required this.valuations,
    required this.value,
    required this.units,
    required this.costComplete,
    required this.invested,
    required this.gain,
    required this.absoluteReturnBp,
    required this.paidIn,
    required this.xirr,
  });

  final LocalDate today;
  final Holding holding;
  final Instrument instrument;
  final InstrumentCategory? category;

  /// Repository order: date, then id.
  final List<InvestmentTxn> txns;
  final List<Valuation> valuations;
  final HoldingValue value;

  /// Null for methods without units.
  final Units? units;
  final bool costComplete;

  /// Null when the cost is incomplete.
  final Money? invested;

  /// Value − invested; null when either is unknown.
  final Money? gain;
  final int? absoluteReturnBp;

  /// The base of [absoluteReturnBp]: all money paid in (before anything was
  /// received back); null exactly when [absoluteReturnBp] is null.
  final Money? paidIn;
  final XirrResult xirr;
}

/// The detail of one holding valued today.
final holdingDetailProvider = FutureProvider.family<HoldingDetail, String>((
  ref,
  holdingId,
) async {
  final s = await ref.watch(investmentServicesProvider.future);
  final today = s.clock.today();
  final holding = await s.investments.holding(holdingId);
  if (holding == null) {
    throw const InvestmentException(InvestmentProblem.notFound);
  }
  final instrument = await s.investments.instrument(holding.instrumentId);
  if (instrument == null) {
    throw const InvestmentException(InvestmentProblem.notFound);
  }
  final txns = await s.investments.transactions(holdingId);
  final valuations = await s.investments.valuations(holdingId);
  final value = await s.valuation.valueHolding(holdingId, today);

  final flows = cashFlows(txns, onOrBefore: today);
  final costComplete = isCostComplete(txns);
  final invested = costComplete ? netInvested(txns, onOrBefore: today) : null;
  final currentValue = value.value;
  return HoldingDetail(
    today: today,
    holding: holding,
    instrument: instrument,
    category: await s.investments.category(instrument.categoryId),
    txns: txns,
    valuations: valuations,
    value: value,
    units: instrument.valuationMethod.usesUnits ? unitsOn(txns, today) : null,
    costComplete: costComplete,
    invested: invested,
    gain: invested != null && currentValue != null
        ? currentValue - invested
        : null,
    absoluteReturnBp: costComplete
        ? absoluteReturnBp(flows: flows, finalValue: currentValue, asOf: today)
        : null,
    paidIn: costComplete
        ? absoluteReturnPaidIn(
            flows: flows,
            finalValue: currentValue,
            asOf: today,
          )
        : null,
    xirr: xirr(
      flows: flows,
      finalValue: currentValue,
      asOf: today,
      costComplete: costComplete,
    ),
  );
});
