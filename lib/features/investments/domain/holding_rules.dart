/// The record rules for one holding's complete record set. They mirror the
/// backup restore rules 1–4 and 7 (TASK-069 §5), so the app never writes
/// what a restore would reject. Links to ledger entries are not checked here:
/// the link rule is per ledger entry (`ledger_links.dart`, TASK-086). Pure Dart.
library;

import 'holding_position.dart';
import 'investment_codes.dart';
import 'investment_errors.dart';
import 'models.dart';

/// Throws [InvestmentException] for the first rule [holding]'s complete record set
/// breaks; returns normally when the set may be stored. Run on the set AFTER a proposed change.
void checkHoldingRecords({
  required Instrument instrument,
  required Holding holding,
  required Iterable<InvestmentTxn> txns,
  required Iterable<Valuation> valuations,
}) {
  final method = instrument.valuationMethod;

  // 1. The holding belongs to this instrument.
  if (holding.instrumentId != instrument.id) {
    throw const InvestmentException(InvestmentProblem.wrongHolding);
  }

  // 2. Terms fit the method (restore rule 1).
  final terms = holdingTermsProblem(
    method: method,
    rateBp: holding.rateBp,
    compounding: holding.compounding,
    payout: holding.payout,
    maturityDate: holding.maturityDate,
  );
  if (terms != null) {
    throw InvestmentException(InvestmentProblem.invalidTerms, terms: terms);
  }

  // 3. Each transaction, in (date, id) order (restore rules 2 and 3).
  final sortedTxns = txns.toList()
    ..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.id.compareTo(b.id);
    });
  for (final t in sortedTxns) {
    if (t.holdingId != holding.id) {
      throw const InvestmentException(InvestmentProblem.wrongHolding);
    }
    final shape = txnShapeProblem(
      method: method,
      type: t.type,
      unitsMicro: t.units?.micro,
      priceMicro: t.price?.micro,
      amountPaise: t.amount?.paise,
    );
    if (shape != null) {
      throw InvestmentException(
        InvestmentProblem.invalidTxnShape,
        shape: shape,
        date: t.date,
      );
    }
    if (t.date.isBefore(holding.openedOn)) {
      throw InvestmentException(
        InvestmentProblem.dateBeforeOpened,
        date: t.date,
      );
    }
  }

  // 4. Units never negative at the end of any date (restore rule 4).
  if (method.usesUnits) {
    final negativeOn = firstNegativeUnitsDate(
      sortedTxns.map(
        (t) => (date: t.date, type: t.type, unitsMicro: t.units?.micro),
      ),
    );
    if (negativeOn != null) {
      throw InvestmentException(
        InvestmentProblem.unitsNegative,
        date: negativeOn,
        units: unitsOn(sortedTxns, negativeOn),
      );
    }
  }

  // 5. Each valuation, in (date, id) order (restore rules 3 and 7, plus the
  //    UNIQUE (holding_id, date) constraint).
  final sortedValuations = valuations.toList()
    ..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.id.compareTo(b.id);
    });
  for (var i = 0; i < sortedValuations.length; i++) {
    final v = sortedValuations[i];
    if (v.holdingId != holding.id) {
      throw const InvestmentException(InvestmentProblem.wrongHolding);
    }
    if (method != ValuationMethod.manual) {
      throw const InvestmentException(InvestmentProblem.valuationNotManual);
    }
    if (v.date.isBefore(holding.openedOn)) {
      throw InvestmentException(
        InvestmentProblem.dateBeforeOpened,
        date: v.date,
      );
    }
    if (i > 0 && sortedValuations[i - 1].date == v.date) {
      throw InvestmentException(
        InvestmentProblem.duplicateValuationDate,
        date: v.date,
      );
    }
  }
}
