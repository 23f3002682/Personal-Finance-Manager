/// The price refresh state kept in `app_settings` as JSON (design §8.3,
/// D-036 diagnostics). Re-downloadable cache state: a malformed record is
/// read as absent, never an error. Records hold only UTC times, dates,
/// counts, codes and internal instrument ids.
/// Pure Dart: no Flutter, Drift or I/O.
library;

import '../../../core/dates/local_date.dart';
import 'price_feed.dart';
import 'price_file.dart';

/// `app_settings` key of the latest attempt of [feedId].
String lastAttemptKey(String feedId) => 'prices.$feedId.last';

/// `app_settings` key of the last successful latest-step fetch of [feedId].
String lastOkKey(String feedId) => 'prices.$feedId.lastOk';

/// `app_settings` key of the backfill misses of [feedId].
String backfillMissesKey(String feedId) => 'prices.$feedId.backfillMisses';

/// All three keys of every feed id, for the restore rule (D-055 c).
List<String> priceStateKeys(Iterable<String> feedIds) => [
  for (final feedId in feedIds) ...[
    lastAttemptKey(feedId),
    lastOkKey(feedId),
    backfillMissesKey(feedId),
  ],
];

const String _okResult = 'ok';

/// Result of the latest latest-step attempt (diagnostics, D-036). Never content: codes, dates, counts only.
final class FeedAttempt {
  const FeedAttempt({
    required this.atUtc,
    required this.result,
    this.problem,
    this.fileDate,
    required this.rowsWritten,
  });

  /// UTC.
  final DateTime atUtc;

  /// 'ok' or a [PriceFeedError] name.
  final String result;

  /// A [PriceFileProblem] name, only with 'invalid'.
  final String? problem;
  final LocalDate? fileDate;
  final int rowsWritten;

  /// {"atUtc", "result", "problem", "fileDate", "rowsWritten"}.
  Map<String, Object?> toJson() => {
    'atUtc': _utcText(atUtc),
    'result': result,
    'problem': problem,
    'fileDate': fileDate?.toIso(),
    'rowsWritten': rowsWritten,
  };

  /// The record, or null for null or any malformed shape.
  static FeedAttempt? fromJson(Object? json) {
    if (!_hasExactKeys(json, const {
      'atUtc',
      'result',
      'problem',
      'fileDate',
      'rowsWritten',
    })) {
      return null;
    }
    final map = json! as Map;
    final atUtc = _readUtc(map['atUtc']);
    final result = map['result'];
    final problem = map['problem'];
    final fileDate = map['fileDate'];
    final rowsWritten = map['rowsWritten'];
    if (atUtc == null || !_isCount(rowsWritten)) return null;
    if (result is! String || !_resultNames.contains(result)) return null;
    if (problem != null) {
      if (problem is! String || !_problemNames.contains(problem)) return null;
      if (result != PriceFeedError.invalid.name) return null;
    }
    LocalDate? date;
    if (fileDate != null) {
      date = _readDate(fileDate);
      if (date == null) return null;
    }
    return FeedAttempt(
      atUtc: atUtc,
      result: result,
      problem: problem as String?,
      fileDate: date,
      rowsWritten: rowsWritten as int,
    );
  }
}

/// The last successful latest-step fetch (skip rule + stale badge).
final class FeedSuccess {
  const FeedSuccess({
    required this.atUtc,
    required this.fileDate,
    required this.rowsWritten,
    required this.instrumentIds,
  });

  /// UTC.
  final DateTime atUtc;
  final LocalDate fileDate;
  final int rowsWritten;

  /// Sorted, the needed-now set the fetch covered.
  final List<String> instrumentIds;

  /// {"atUtc", "fileDate", "rowsWritten", "instrumentIds": [...]}.
  Map<String, Object?> toJson() => {
    'atUtc': _utcText(atUtc),
    'fileDate': fileDate.toIso(),
    'rowsWritten': rowsWritten,
    'instrumentIds': [...instrumentIds]..sort(),
  };

  /// The record, or null for null or any malformed shape.
  static FeedSuccess? fromJson(Object? json) {
    if (!_hasExactKeys(json, const {
      'atUtc',
      'fileDate',
      'rowsWritten',
      'instrumentIds',
    })) {
      return null;
    }
    final map = json! as Map;
    final atUtc = _readUtc(map['atUtc']);
    final fileDate = _readDate(map['fileDate']);
    final rowsWritten = map['rowsWritten'];
    final ids = _readIds(map['instrumentIds']);
    if (atUtc == null || fileDate == null || ids == null) return null;
    if (!_isCount(rowsWritten)) return null;
    return FeedSuccess(
      atUtc: atUtc,
      fileDate: fileDate,
      rowsWritten: rowsWritten as int,
      instrumentIds: ids,
    );
  }
}

/// month-end → instrument ids (JSON object: {"YYYY-MM-DD": ["id", ...]}, keys and ids sorted on write).
Map<String, Object?> backfillMissesToJson(Map<LocalDate, Set<String>> misses) {
  final monthEnds = misses.keys.toList()..sort();
  return {
    for (final monthEnd in monthEnds)
      monthEnd.toIso(): misses[monthEnd]!.toList()..sort(),
  };
}

/// The misses, or an empty map for null or any malformed shape.
Map<LocalDate, Set<String>> backfillMissesFromJson(Object? json) {
  if (json is! Map) return {};
  final result = <LocalDate, Set<String>>{};
  for (final entry in json.entries) {
    final monthEnd = _readDate(entry.key);
    final ids = _readIds(entry.value);
    if (monthEnd == null || ids == null) return {};
    result[monthEnd] = ids.toSet();
  }
  return result;
}

final Set<String> _resultNames = {
  _okResult,
  for (final e in PriceFeedError.values) e.name,
};

final Set<String> _problemNames = {
  for (final p in PriceFileProblem.values) p.name,
};

String _utcText(DateTime time) => time.toUtc().toIso8601String();

bool _hasExactKeys(Object? json, Set<String> keys) =>
    json is Map &&
    json.length == keys.length &&
    keys.every((key) => json.containsKey(key));

/// A UTC ISO-8601 time ending in 'Z'; null otherwise (an offset is not UTC).
DateTime? _readUtc(Object? value) {
  if (value is! String || !value.endsWith('Z')) return null;
  final parsed = DateTime.tryParse(value);
  return parsed != null && parsed.isUtc ? parsed : null;
}

LocalDate? _readDate(Object? value) =>
    value is String ? LocalDate.tryParse(value) : null;

bool _isCount(Object? value) => value is int && value >= 0;

/// A JSON list of strings, sorted; null when not one.
List<String>? _readIds(Object? value) {
  if (value is! List) return null;
  final ids = <String>[];
  for (final id in value) {
    if (id is! String) return null;
    ids.add(id);
  }
  return ids..sort();
}
