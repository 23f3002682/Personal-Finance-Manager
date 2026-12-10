/// Evidence JSON of CAS imports (TASK-084 §1): one `investment_txns` row and
/// one `cas_batches` row. Pure Dart: no Flutter, Drift or I/O.
///
/// The batch evidence holds only counts, indexes, codes and internal ids:
/// never a folio, ISIN, scheme name or amount (design §11 "Logging").
library;

import 'dart:convert';

import '../../../core/dates/local_date.dart';
import 'cas_gates.dart';
import 'investment_codes.dart';

/// investment_txns.evidence_json of one CAS row: `{"line":<sourceLine>,"raw":"<rawText>"}`; derived opening: `{"derived":"opening"}`.
String casTxnEvidenceJson(PlannedCasTxn row) {
  final line = row.sourceLine;
  if (line == null) return jsonEncode(const {'derived': 'opening'});
  final raw = row.rawText;
  // A file row without its text would store no evidence (AGENTS.md §4.6).
  if (raw == null) throw ArgumentError('A CAS file row needs its raw text.');
  return jsonEncode({'line': line, 'raw': raw});
}

/// True when [json] is exactly what [casTxnEvidenceJson] writes for a row of [type]. Never throws.
bool isCasTxnEvidenceJson(String json, {required InvestmentTxnType type}) {
  try {
    final decoded = jsonDecode(json);
    if (type == InvestmentTxnType.opening) {
      return _string(_object(decoded, const ['derived'])['derived']) ==
          'opening';
    }
    final map = _object(decoded, const ['line', 'raw']);
    _string(map['raw']);
    // A file row's line is 1-based (`ParsedCasTxn.sourceLine`); _count also
    // rejects a non-integer such as 1.0.
    return _count(map['line']) >= 1;
  } on FormatException {
    return false;
  } on _Malformed {
    return false;
  }
}

const int _evidenceVersion = 1;

// Every key of the batch evidence, in output order.
const List<String> _batchKeys = [
  'version',
  'parser',
  'ready',
  'nothingToDo',
  'blocked',
  'blockedSchemes',
  'txnsCreated',
  'duplicatesSkipped',
  'ignoredLines',
  'createdInstrumentIds',
  'createdHoldingIds',
  'insertedPrices',
];

const List<String> _blockedKeys = ['folio', 'scheme', 'issue'];
const List<String> _priceKeys = ['instrumentId', 'date'];

final Set<String> _issueNames = {for (final c in CasIssueCode.values) c.name};

/// cas_batches.evidence_json (design §5: counts, gate figures, parser version) plus what undo needs.
final class CasBatchEvidence {
  const CasBatchEvidence({
    required this.parserVersion,
    required this.ready,
    required this.nothingToDo,
    required this.blocked,
    required this.blockedSchemes,
    required this.txnsCreated,
    required this.duplicatesSkipped,
    required this.ignoredLines,
    required this.createdInstrumentIds,
    required this.createdHoldingIds,
    required this.insertedPrices,
  });

  final String parserVersion;
  final int ready;
  final int nothingToDo;
  final int blocked;

  /// issue = first CasIssueCode name.
  final List<({int folio, int scheme, String issue})> blockedSchemes;
  final int txnsCreated;
  final int duplicatesSkipped;
  final int ignoredLines;

  /// Creation order.
  final List<String> createdInstrumentIds;

  /// Creation order.
  final List<String> createdHoldingIds;

  /// Insertion order.
  final List<({String instrumentId, LocalDate date})> insertedPrices;

  /// Version-1 JSON, keys in the documented order.
  String toJsonString() => jsonEncode({
    'version': _evidenceVersion,
    'parser': parserVersion,
    'ready': ready,
    'nothingToDo': nothingToDo,
    'blocked': blocked,
    'blockedSchemes': [
      for (final b in blockedSchemes)
        {'folio': b.folio, 'scheme': b.scheme, 'issue': b.issue},
    ],
    'txnsCreated': txnsCreated,
    'duplicatesSkipped': duplicatesSkipped,
    'ignoredLines': ignoredLines,
    'createdInstrumentIds': createdInstrumentIds,
    'createdHoldingIds': createdHoldingIds,
    'insertedPrices': [
      for (final p in insertedPrices)
        {'instrumentId': p.instrumentId, 'date': p.date.toIso()},
    ],
  });

  /// Null for anything that is not exactly the shape below (not JSON, not an object, version != 1, missing or extra key,
  /// wrong type, negative count, bad date). Never throws.
  static CasBatchEvidence? tryParse(String json) {
    try {
      return _parse(jsonDecode(json));
    } on FormatException {
      return null;
    } on _Malformed {
      return null;
    }
  }

  static CasBatchEvidence _parse(Object? decoded) {
    final map = _object(decoded, _batchKeys);
    // _count first: 1.0 == 1 in Dart, but a non-integer is the wrong type.
    if (_count(map['version']) != _evidenceVersion) throw const _Malformed();
    return CasBatchEvidence(
      parserVersion: _string(map['parser']),
      ready: _count(map['ready']),
      nothingToDo: _count(map['nothingToDo']),
      blocked: _count(map['blocked']),
      blockedSchemes: [
        for (final item in _list(map['blockedSchemes']))
          _blockedScheme(_object(item, _blockedKeys)),
      ],
      txnsCreated: _count(map['txnsCreated']),
      duplicatesSkipped: _count(map['duplicatesSkipped']),
      ignoredLines: _count(map['ignoredLines']),
      createdInstrumentIds: [
        for (final id in _list(map['createdInstrumentIds'])) _string(id),
      ],
      createdHoldingIds: [
        for (final id in _list(map['createdHoldingIds'])) _string(id),
      ],
      insertedPrices: [
        for (final item in _list(map['insertedPrices']))
          _insertedPrice(_object(item, _priceKeys)),
      ],
    );
  }

  static ({int folio, int scheme, String issue}) _blockedScheme(
    Map<String, Object?> map,
  ) {
    final issue = _string(map['issue']);
    if (!_issueNames.contains(issue)) throw const _Malformed();
    return (
      folio: _count(map['folio']),
      scheme: _count(map['scheme']),
      issue: issue,
    );
  }

  static ({String instrumentId, LocalDate date}) _insertedPrice(
    Map<String, Object?> map,
  ) {
    final date = LocalDate.tryParse(_string(map['date']));
    if (date == null) throw const _Malformed();
    return (instrumentId: _string(map['instrumentId']), date: date);
  }
}

/// Thrown inside [CasBatchEvidence.tryParse] and [isCasTxnEvidenceJson] only; never escapes.
final class _Malformed implements Exception {
  const _Malformed();
}

/// [value] as an object with exactly [keys].
Map<String, Object?> _object(Object? value, List<String> keys) {
  if (value is! Map<String, Object?>) throw const _Malformed();
  if (value.length != keys.length || !keys.every(value.containsKey)) {
    throw const _Malformed();
  }
  return value;
}

List<Object?> _list(Object? value) {
  if (value is! List<Object?>) throw const _Malformed();
  return value;
}

String _string(Object? value) {
  if (value is! String) throw const _Malformed();
  return value;
}

int _count(Object? value) {
  if (value is! int || value < 0) throw const _Malformed();
  return value;
}
