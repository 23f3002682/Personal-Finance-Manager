import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import 'investment_codes.dart';
import 'ledger_links.dart';

/// Why an investment record was refused. Codes only; never carries text, names or numbers in toString.
enum InvestmentProblem {
  // Value rules (models.dart)
  blankId,
  blankName,
  invalidIsin,
  invalidAmfiCode,
  invalidSymbol,
  invalidAccountRef,
  closedBeforeOpened,
  maturityNotAfterOpened,
  invalidTerms,
  invalidTxnShape,
  invalidSource,
  negativeValue,
  // Record rules (holding_rules.dart)
  wrongHolding,
  dateBeforeOpened,
  unitsNegative,
  valuationNotManual,
  duplicateValuationDate,
  // Repository rules (TASK-071)
  notFound,
  archivedCategory,
  archivedInstrument,
  duplicateIsin,
  duplicateAmfiCode,
  duplicateHolding,
  instrumentInUse,
  holdingHasRecords,
  casRowReadOnly,
  immutableField,
  // Ledger links (TASK-086)
  ledgerLink,
  entryLinked,
  txnLinked,
}

/// An investment record was refused for [problem].
final class InvestmentException implements Exception {
  const InvestmentException(
    this.problem, {
    this.shape,
    this.terms,
    this.date,
    this.units,
    this.link,
  });

  final InvestmentProblem problem;

  /// Set when [problem] is invalidTxnShape.
  final TxnShapeProblem? shape;

  /// Set when [problem] is invalidTerms.
  final HoldingTermsProblem? terms;

  /// The offending date for dateBeforeOpened, unitsNegative, invalidTxnShape, duplicateValuationDate (for the UI; never in toString).
  final LocalDate? date;

  /// For unitsNegative: the (negative) units held at the end of [date] (for the UI; never in toString).
  final Units? units;

  /// Set when [problem] is ledgerLink.
  final LinkProblem? link;

  @override
  String toString() =>
      'InvestmentException(${problem.name}'
      '${shape == null ? '' : ', ${shape!.name}'}${terms == null ? '' : ', ${terms!.name}'}'
      '${link == null ? '' : ', ${link!.name}'})';
}
