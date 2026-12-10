import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import 'investment_codes.dart';

/// D-057 d minimums and the parse-rate rule.
const int minAmfiLatestRows = 5000;
const int minAmfiHistoryRows = 5000;
const int minExchangeRows = 1000;
const int minParsedPercent = 95;

/// Which file layout a [PriceFile] came from.
enum PriceFileKind { amfiLatest, amfiHistory, exchange }

/// Why a price file cannot be used. Codes only; never row data.
enum PriceFileProblem {
  /// No non-blank text at all.
  empty,

  /// The first non-whitespace character is '<'.
  htmlBody,

  /// The first non-blank line is not the exact expected header.
  badHeader,

  /// Used by TASK-080 for an unreadable zip / not exactly one .csv entry.
  badArchive,
  tooFewRows,
  lowParseRate,
  nonPositivePrice,
  futureDate,
  beforeRange,
  afterRange,
  mixedDates,
}

/// Thrown by the parsers for structural problems (empty, htmlBody, badHeader).
final class PriceFileException implements Exception {
  const PriceFileException(this.problem);

  final PriceFileProblem problem;

  @override
  String toString() => 'PriceFileException(${problem.name})';
}

/// One price line. AMFI rows have [amfiCode] and up to two ISINs; exchange
/// rows have [isin] only.
final class PriceRow {
  const PriceRow({
    this.amfiCode,
    this.isin,
    this.isinReinvest,
    required this.date,
    required this.price,
  });

  final String? amfiCode;

  /// AMFI: "ISIN Div Payout/ISIN Growth"; exchange: ISIN.
  final String? isin;

  /// AMFI: "ISIN Div Reinvestment"; exchange: always null.
  final String? isinReinvest;

  /// The row's own NAV / trade date (written as prices.date).
  final LocalDate date;
  final UnitPrice price;

  @override
  bool operator ==(Object other) =>
      other is PriceRow &&
      other.amfiCode == amfiCode &&
      other.isin == isin &&
      other.isinReinvest == isinReinvest &&
      other.date == date &&
      other.price == price;

  @override
  int get hashCode => Object.hash(amfiCode, isin, isinReinvest, date, price);
}

/// A parsed file plus the counters validation needs.
final class PriceFile {
  PriceFile({
    required this.source,
    required this.kind,
    required List<PriceRow> rows,
    required this.dataLines,
    required this.parsedLines,
    required this.naLines,
    required this.ambiguousLines,
  }) : rows = List<PriceRow>.unmodifiable(rows);

  /// amfi / nse / bse (never cas).
  final PriceSource source;
  final PriceFileKind kind;

  /// Unmodifiable copy, file order.
  final List<PriceRow> rows;

  /// Data-shaped lines, excluding N.A. lines.
  final int dataLines;

  /// Data-shaped lines that parsed (before duplicate removal).
  final int parsedLines;

  /// AMFI lines whose NAV is N.A. (skipped, not failures).
  final int naLines;

  /// Parsed lines dropped as conflicting duplicates.
  final int ambiguousLines;

  /// Greatest row date, or null when [rows] is empty.
  LocalDate? get fileDate {
    LocalDate? greatest;
    for (final row in rows) {
      if (greatest == null || row.date.isAfter(greatest)) greatest = row.date;
    }
    return greatest;
  }

  /// Copy with only the rows [keep] accepts; counters unchanged (used by
  /// TASK-080 for the BSE supplement).
  PriceFile retainWhere(bool Function(PriceRow row) keep) =>
      _withRows(rows.where(keep).toList());

  /// ISIN → row for [PriceRow.isin] and [PriceRow.isinReinvest] of every
  /// row; an ISIN found on more than one row is left out. Meant for
  /// amfiLatest, exchange, or a file returned by [latestRowPerScheme].
  Map<String, PriceRow> isinIndex() {
    final found = <String, PriceRow>{};
    final shared = <String>{};
    for (final row in rows) {
      for (final isin in {row.isin, row.isinReinvest}) {
        if (isin == null) continue;
        if (found.containsKey(isin)) {
          shared.add(isin);
        } else {
          found[isin] = row;
        }
      }
    }
    found.removeWhere((isin, _) => shared.contains(isin));
    return found;
  }

  PriceFile _withRows(List<PriceRow> newRows) => PriceFile(
    source: source,
    kind: kind,
    rows: newRows,
    dataLines: dataLines,
    parsedLines: parsedLines,
    naLines: naLines,
    ambiguousLines: ambiguousLines,
  );
}

/// The first problem found, or null when the file may be written.
PriceFileProblem? validatePriceFile(
  PriceFile file, {
  required LocalDate today,
  LocalDate? from,
  LocalDate? to,
}) {
  final minimum = switch (file.kind) {
    PriceFileKind.amfiLatest => minAmfiLatestRows,
    PriceFileKind.amfiHistory => minAmfiHistoryRows,
    PriceFileKind.exchange => minExchangeRows,
  };
  final rows = file.rows;
  if (rows.length < minimum) return PriceFileProblem.tooFewRows;
  if (file.parsedLines * 100 < file.dataLines * minParsedPercent) {
    return PriceFileProblem.lowParseRate;
  }
  if (rows.any((row) => row.price.micro <= 0)) {
    return PriceFileProblem.nonPositivePrice;
  }
  if (rows.any((row) => row.date.isAfter(today))) {
    return PriceFileProblem.futureDate;
  }
  if (from != null && rows.any((row) => row.date.isBefore(from))) {
    return PriceFileProblem.beforeRange;
  }
  if (to != null && rows.any((row) => row.date.isAfter(to))) {
    return PriceFileProblem.afterRange;
  }
  if (file.kind == PriceFileKind.exchange &&
      rows.any((row) => row.date != rows.first.date)) {
    return PriceFileProblem.mixedDates;
  }
  return null;
}

/// For an amfiHistory file: one row per amfiCode, the one with the greatest
/// date. Rows keep the order in which each code first appears; counters
/// unchanged. Throws [ArgumentError] for any other kind.
PriceFile latestRowPerScheme(PriceFile file) {
  if (file.kind != PriceFileKind.amfiHistory) {
    throw ArgumentError('Not an AMFI history file.');
  }
  // Insertion-ordered map: first appearance fixes the position; a later row
  // replaces the kept one only when strictly newer (ties keep file order).
  final latest = <String?, PriceRow>{};
  for (final row in file.rows) {
    final kept = latest[row.amfiCode];
    if (kept == null || row.date.isAfter(kept.date)) {
      latest[row.amfiCode] = row;
    }
  }
  return file._withRows(latest.values.toList());
}
