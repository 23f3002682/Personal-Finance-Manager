/// Pure planning for the price refresh (design §8.3, D-057): which
/// instruments each feed must price today and on past month-ends, the
/// latest-fetch skip rule, row matching and the day-to-day move flag.
/// Pure Dart: no Flutter, Drift, I/O or clock; integer arithmetic only.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import 'holding_position.dart';
import 'investment_codes.dart';
import 'investment_constants.dart';
import 'models.dart';
import 'price_file.dart';
import 'price_refresh_records.dart';

const String amfiFeedId = 'amfi';
const String exchangeFeedId = 'exchange';

/// Latest-fetch skip window (design §8.3).
const Duration priceSkipWindow = Duration(hours: 12);

/// Month-ends backfilled per feed per refresh run ("a few per run", design §8.3).
const int maxBackfillDatesPerRun = 3;

/// Days before a month-end that still count as that month-end's price (= the feeds' lookback, D-057 b/c).
const int monthEndPriceWindowDays = 7; // window [M − 6, M]

/// The feed that prices [instrument]: nav with an ISIN or AMFI code → amfi; price with an ISIN → exchange; else null.
String? feedIdFor(Instrument instrument) =>
    switch (instrument.valuationMethod) {
      ValuationMethod.nav
          when instrument.isin != null || instrument.amfiCode != null =>
        amfiFeedId,
      ValuationMethod.price when instrument.isin != null => exchangeFeedId,
      _ => null,
    };

/// One holding and all its transactions, as loaded by the service.
typedef HoldingRecords = ({Holding holding, List<InvestmentTxn> txns});

/// Held at the end of [date]: open per valuation rule 1 (openedOn ≤ date, and closedOn null or after date) and unitsOn(txns, date) > 0.
bool holdsUnitsOn(HoldingRecords records, LocalDate date) {
  final holding = records.holding;
  final closedOn = holding.closedOn;
  if (date.isBefore(holding.openedOn)) return false;
  if (closedOn != null && !closedOn.isAfter(date)) return false;
  return unitsOn(records.txns, date).isPositive;
}

/// Instruments of [feedId] held on [date] by at least one holding; sorted by id.
List<Instrument> neededOn({
  required String feedId,
  required List<Instrument> instruments,
  required List<HoldingRecords> holdings,
  required LocalDate date,
}) {
  final byInstrument = _holdingsByInstrument(holdings);
  return [
    for (final instrument in _ofFeed(feedId, instruments))
      if (_heldOn(byInstrument[instrument.id], date)) instrument,
  ];
}

/// One past month-end and the ids of the feed's instruments held on it.
typedef HeldMonthEnd = ({LocalDate monthEnd, List<String> instrumentIds});

/// Every month-end strictly before [today], from the month of the earliest transaction of any holding of the feed's
/// instruments, on which at least one is held; newest first.
List<HeldMonthEnd> heldMonthEnds({
  required String feedId,
  required List<Instrument> instruments,
  required List<HoldingRecords> holdings,
  required LocalDate today,
}) {
  final feedInstruments = _ofFeed(feedId, instruments);
  final byInstrument = _holdingsByInstrument(holdings);
  LocalDate? earliest;
  for (final instrument in feedInstruments) {
    for (final records
        in byInstrument[instrument.id] ?? const <HoldingRecords>[]) {
      for (final t in records.txns) {
        if (earliest == null || t.date.isBefore(earliest)) earliest = t.date;
      }
    }
  }
  if (earliest == null) return const [];
  // Today's own month-end is never strictly before today, so the last
  // candidate is the previous month's.
  final first = earliest.yearMonth;
  final result = <HeldMonthEnd>[];
  for (
    var month = today.yearMonth.previous;
    !month.isBefore(first);
    month = month.previous
  ) {
    final monthEnd = month.lastDay;
    final ids = [
      for (final instrument in feedInstruments)
        if (_heldOn(byInstrument[instrument.id], monthEnd)) instrument.id,
    ];
    if (ids.isNotEmpty) result.add((monthEnd: monthEnd, instrumentIds: ids));
  }
  return result;
}

/// A month-end to backfill and the instruments still lacking a price for it (ids sorted).
typedef BackfillTarget = ({LocalDate monthEnd, List<String> instrumentIds});

/// Newest-first targets, at most [limit]: for each held month-end M, the held instruments that have no stored price
/// dated in [M − 6, M] and are not listed in misses[M]; month-ends with none left are skipped.
List<BackfillTarget> backfillTargets({
  required List<HeldMonthEnd> held,
  required Map<String, List<LocalDate>> storedDates,
  required Map<LocalDate, Set<String>> misses,
  int limit = maxBackfillDatesPerRun,
}) {
  final newestFirst = [...held]
    ..sort((a, b) => b.monthEnd.compareTo(a.monthEnd));
  final result = <BackfillTarget>[];
  for (final month in newestFirst) {
    if (result.length >= limit) break;
    final monthEnd = month.monthEnd;
    final windowStart = monthEnd.addDays(-(monthEndPriceWindowDays - 1));
    final missed = misses[monthEnd] ?? const <String>{};
    final lacking = [
      for (final id in month.instrumentIds)
        if (!missed.contains(id) &&
            !(storedDates[id] ?? const <LocalDate>[]).any(
              (d) => !d.isBefore(windowStart) && !d.isAfter(monthEnd),
            ))
          id,
    ]..sort();
    if (lacking.isNotEmpty) {
      result.add((monthEnd: monthEnd, instrumentIds: lacking));
    }
  }
  return result;
}

/// Mon–Fri on or before [today] (Sat/Sun → the Friday before).
LocalDate latestBusinessDay(LocalDate today) => switch (today.weekday) {
  DateTime.saturday => today.addDays(-1),
  DateTime.sunday => today.addDays(-2),
  _ => today,
};

/// True when the latest fetch for a feed may be skipped (design §8.3, made concrete).
bool shouldSkipLatest({
  required FeedSuccess? lastOk,
  required DateTime nowUtc,
  required LocalDate today,
  required Set<String> neededNowIds,
}) {
  if (lastOk == null) return false;
  if (!lastOk.instrumentIds.toSet().containsAll(neededNowIds)) return false;
  final age = nowUtc.difference(lastOk.atUtc);
  // A negative age (clock moved back) never counts as recent.
  final recent = !age.isNegative && age < priceSkipWindow;
  final noNewerDay = !lastOk.fileDate.isBefore(latestBusinessDay(today));
  return recent || noNewerDay;
}

/// One instrument matched to a row of a downloaded file.
typedef PriceMatch = ({String instrumentId, PriceRow row, PriceSource source});

/// What [matchRows] found for the wanted instruments.
final class MatchResult {
  MatchResult({
    required List<PriceMatch> matches,
    required List<String> missingIds,
    required List<String> conflictIds,
    required List<({String instrumentId, String amfiCode})> codeFills,
  }) : matches = List.unmodifiable(matches),
       missingIds = List.unmodifiable(missingIds),
       conflictIds = List.unmodifiable(conflictIds),
       codeFills = List.unmodifiable(codeFills);

  /// In wanted order.
  final List<PriceMatch> matches;

  /// Wanted, found in no file.
  final List<String> missingIds;

  /// AMFI: ISIN found, but the row's code ≠ the stored amfiCode.
  final List<String> conflictIds;

  /// Matched by ISIN, stored amfiCode null, row has a code.
  final List<({String instrumentId, String amfiCode})> codeFills;
}

/// Matches [wanted] instruments of [feedId] against [files] (searched in order; the first file with a match wins).
MatchResult matchRows({
  required String feedId,
  required List<Instrument> wanted,
  required List<PriceFile> files,
}) {
  for (final instrument in wanted) {
    if (feedIdFor(instrument) != feedId) {
      throw ArgumentError('Instrument is not priced by this feed.');
    }
  }
  final isinIndexes = [for (final file in files) file.isinIndex()];
  List<Map<String, PriceRow>>? codeIndexes;
  final matches = <PriceMatch>[];
  final missing = <String>[];
  final conflicts = <String>[];
  final fills = <({String instrumentId, String amfiCode})>[];

  for (final instrument in wanted) {
    final isin = instrument.isin;
    final storedCode = instrument.amfiCode;
    var settled = false;
    for (var i = 0; i < files.length && !settled; i++) {
      final PriceRow? row;
      if (isin != null) {
        // An instrument with an ISIN is never matched by its AMFI code.
        row = isinIndexes[i][isin];
      } else {
        codeIndexes ??= [for (final file in files) _codeIndex(file)];
        row = codeIndexes[i][storedCode];
      }
      if (row == null) continue;
      settled = true;
      if (feedId == amfiFeedId &&
          isin != null &&
          storedCode != null &&
          row.amfiCode != storedCode) {
        conflicts.add(instrument.id);
        continue;
      }
      matches.add((
        instrumentId: instrument.id,
        row: row,
        source: files[i].source,
      ));
      final rowCode = row.amfiCode;
      if (feedId == amfiFeedId && storedCode == null && rowCode != null) {
        fills.add((instrumentId: instrument.id, amfiCode: rowCode));
      }
    }
    if (!settled) missing.add(instrument.id);
  }
  return MatchResult(
    matches: matches,
    missingIds: missing,
    conflictIds: conflicts,
    codeFills: fills,
  );
}

/// A stored day-to-day move above priceMoveFlagBp (design §8.3): shown to the user, never blocks the write.
typedef PriceMove = ({
  String instrumentId,
  LocalDate fromDate,
  UnitPrice from,
  LocalDate toDate,
  UnitPrice to,
});

/// |next − previous| × 10000 > previous × priceMoveFlagBp, computed in BigInt (exactly 20% is not flagged).
bool isFlaggedMove(UnitPrice previous, UnitPrice next) {
  if (previous.micro <= 0) {
    throw ArgumentError('Previous price must be positive.');
  }
  final before = BigInt.from(previous.micro);
  final change = (BigInt.from(next.micro) - before).abs();
  return change * BigInt.from(10000) > before * BigInt.from(priceMoveFlagBp);
}

List<Instrument> _ofFeed(String feedId, List<Instrument> instruments) =>
    instruments.where((i) => feedIdFor(i) == feedId).toList()
      ..sort((a, b) => a.id.compareTo(b.id));

Map<String, List<HoldingRecords>> _holdingsByInstrument(
  List<HoldingRecords> holdings,
) {
  final result = <String, List<HoldingRecords>>{};
  for (final records in holdings) {
    (result[records.holding.instrumentId] ??= []).add(records);
  }
  return result;
}

bool _heldOn(List<HoldingRecords>? holdings, LocalDate date) =>
    holdings != null && holdings.any((r) => holdsUnitsOn(r, date));

/// AMFI code → row; a code on more than one row of the file is left out.
Map<String, PriceRow> _codeIndex(PriceFile file) {
  final found = <String, PriceRow>{};
  final shared = <String>{};
  for (final row in file.rows) {
    final code = row.amfiCode;
    if (code == null) continue;
    if (found.containsKey(code)) {
      shared.add(code);
    } else {
      found[code] = row;
    }
  }
  found.removeWhere((code, _) => shared.contains(code));
  return found;
}
