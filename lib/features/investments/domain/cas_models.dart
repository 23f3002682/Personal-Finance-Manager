/// The output contract of a CAMS/KFintech detailed CAS parser (RTA only,
/// TASK-083 §1). Plain immutable values; the constructors check only
/// programmer invariants, so a parser bug blocks a scheme in the gates
/// instead of crashing. Pure Dart: no Flutter, Drift or I/O.
///
/// No `toString` overrides: folios, names, ISINs and row text are sensitive
/// (D-055 h).
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import 'investment_codes.dart';

// Messages are fixed: the input is never echoed (AGENTS.md §5).
void _requireSourceLine(int sourceLine) {
  if (sourceLine < 1) throw ArgumentError('sourceLine must be at least 1.');
}

void _requireIgnoredLines(int ignoredLines) {
  if (ignoredLines < 0) {
    throw ArgumentError('ignoredLines must not be negative.');
  }
}

/// A problem the parser found and could not turn into a row (design §9.2: fail closed).
enum CasParseProblem { unrecognisedDescription, unparsedLine }

/// One blocking parser finding inside a scheme block. [sourceLine] ≥ 1 (1-based line of the extracted text).
final class CasParseIssue {
  CasParseIssue(this.problem, {required this.sourceLine}) {
    _requireSourceLine(sourceLine);
  }

  final CasParseProblem problem;
  final int sourceLine;
}

/// One transaction row as printed, already in the app's shape (magnitudes positive, the type gives the sign).
final class ParsedCasTxn {
  ParsedCasTxn({
    required this.date,
    required this.type,
    this.units,
    this.price,
    this.amount,
    this.balanceAfter,
    required this.sourceLine,
    required this.rawText,
  }) {
    _requireSourceLine(sourceLine);
  }

  final LocalDate date;
  final InvestmentTxnType type;
  final Units? units;
  final UnitPrice? price;
  final Money? amount;

  /// The printed running unit balance after this row, when the statement prints one.
  final Units? balanceAfter;

  /// 1-based line of the extracted text; ≥ 1.
  final int sourceLine;

  /// The original row text (evidence, AGENTS §4.6). Sensitive: never logged, never in toString.
  final String rawText;
}

/// One scheme (fund) inside a folio.
final class ParsedCasScheme {
  ParsedCasScheme({
    required this.name,
    this.isin,
    required this.openingUnits,
    required this.closingUnits,
    required List<ParsedCasTxn> txns,
    this.navDate,
    this.nav,
    this.valuation,
    List<CasParseIssue> issues = const [],
    this.ignoredLines = 0,
  }) : txns = List.unmodifiable(txns),
       issues = List.unmodifiable(issues) {
    _requireIgnoredLines(ignoredLines);
  }

  final String name;
  final String? isin;
  final Units openingUnits;
  final Units closingUnits;

  /// File order; unmodifiable copy.
  final List<ParsedCasTxn> txns;
  final LocalDate? navDate;
  final UnitPrice? nav;
  final Money? valuation;

  /// Unmodifiable copy.
  final List<CasParseIssue> issues;

  /// Information lines without units that were ignored (address/nominee changes, …), counted only.
  final int ignoredLines;
}

/// One folio of one AMC.
final class ParsedCasFolio {
  ParsedCasFolio({
    required this.folio,
    required this.amc,
    required List<ParsedCasScheme> schemes,
  }) : schemes = List.unmodifiable(schemes);

  final String folio;
  final String amc;

  /// Unmodifiable copy.
  final List<ParsedCasScheme> schemes;
}

/// A parsed CAMS/KFintech detailed CAS (RTA only).
final class ParsedCas {
  ParsedCas({
    required this.periodStart,
    required this.periodEnd,
    required List<ParsedCasFolio> folios,
    required this.parserVersion,
    this.ignoredLines = 0,
  }) : folios = List.unmodifiable(folios) {
    if (periodEnd.isBefore(periodStart)) {
      throw ArgumentError('periodEnd must not be before periodStart.');
    }
    if (parserVersion.trim().isEmpty) {
      throw ArgumentError('parserVersion must not be blank.');
    }
    _requireIgnoredLines(ignoredLines);
  }

  final LocalDate periodStart;
  final LocalDate periodEnd;

  /// Unmodifiable copy.
  final List<ParsedCasFolio> folios;

  /// Non-blank (stored on the batch by TASK-084).
  final String parserVersion;

  /// ≥ 0, lines outside any scheme block.
  final int ignoredLines;
}
