import '../../personal/domain/models.dart';
import 'statement_models.dart';

final class ExistingImportedRow {
  const ExistingImportedRow({
    required this.entryId,
    required this.accountId,
    required this.row,
  });

  final String entryId, accountId;
  final ParsedRow row;
}

final class RowMatch {
  RowMatch({
    required this.ordinal,
    this.duplicateEntryId,
    List<String> manualEntryIds = const [],
    required this.explanation,
  }) : manualEntryIds = List.unmodifiable(manualEntryIds);

  final int ordinal;
  final String? duplicateEntryId;
  final List<String> manualEntryIds;
  final String explanation;
}

/// Identifies existing occurrences, never merging, deleting or editing a leg.
/// Strong matches are reserved before weak ones so input order cannot let a
/// reference-free row steal the only evidence for a later referenced row.
List<RowMatch> detectRowMatches({
  required String accountId,
  required List<ParsedRow> rows,
  required List<ExistingImportedRow> imported,
  required List<LedgerTransaction> ledger,
}) {
  final entries = {for (final entry in ledger) entry.id: entry};
  final evidence =
      imported.where((item) => item.accountId == accountId).toList()
        ..sort((a, b) {
          final id = a.entryId.compareTo(b.entryId);
          if (id != 0) return id;
          return a.row.ordinal.compareTo(b.row.ordinal);
        });

  // A reference reused for different financial identities is ambiguous, not a
  // reason to suppress new money. Include stale source evidence in this guard.
  final referenceIdentities = <String, Set<String>>{};
  void recordReference(ParsedRow row) {
    final reference = _reference(row);
    if (!row.isValid || reference.isEmpty) return;
    referenceIdentities.putIfAbsent(reference, () => {}).add(_identity(row));
  }

  for (final item in evidence) {
    recordReference(item.row);
  }
  for (final row in rows) {
    recordReference(row);
  }
  final ambiguousReferences = referenceIdentities.entries
      .where((entry) => entry.value.length > 1)
      .map((entry) => entry.key)
      .toSet();

  bool agreesWithLedger(ExistingImportedRow item) {
    final entry = entries[item.entryId];
    return item.row.isValid &&
        entry != null &&
        entry.source != 'manual' &&
        entry.accountId == accountId &&
        entry.date == item.row.date &&
        entry.amount == item.row.amount &&
        entry.direction == item.row.direction;
  }

  final entryReferences = <String, Set<String>>{};
  for (final item in evidence) {
    if (item.row.isValid && _reference(item.row).isNotEmpty) {
      entryReferences
          .putIfAbsent(item.entryId, () => {})
          .add(_reference(item.row));
    }
  }
  final ambiguousEntryIds = entryReferences.entries
      .where(
        (entry) =>
            entry.value.length > 1 ||
            entry.value.any(ambiguousReferences.contains),
      )
      .map((entry) => entry.key)
      .toSet();
  final eligible = evidence
      .where(
        (item) =>
            agreesWithLedger(item) && !ambiguousEntryIds.contains(item.entryId),
      )
      .toList();
  final duplicates = <int, String>{};
  final levels = <int, String>{};
  final used = <String>{};

  bool safeReference(ParsedRow row) =>
      !ambiguousReferences.contains(_reference(row));

  for (var index = 0; index < rows.length; index++) {
    final row = rows[index];
    if (!row.isValid || !safeReference(row) || _reference(row).isEmpty) {
      continue;
    }
    for (final item in eligible) {
      if (used.contains(item.entryId) || !safeReference(item.row)) continue;
      if (_sameFinancials(row, item.row) &&
          _reference(row) == _reference(item.row)) {
        duplicates[index] = item.entryId;
        levels[index] =
            'strong account/reference/date/amount/direction identity';
        used.add(item.entryId);
        break;
      }
    }
  }

  for (var index = 0; index < rows.length; index++) {
    final row = rows[index];
    if (!row.isValid || !safeReference(row) || duplicates.containsKey(index)) {
      continue;
    }
    final narration = _narration(row.narration);
    if (narration.isEmpty) continue;
    for (final item in eligible) {
      if (used.contains(item.entryId) || !safeReference(item.row)) continue;
      final currentReference = _reference(row);
      final knownReferences = entryReferences[item.entryId] ?? const <String>{};
      if (currentReference.isNotEmpty &&
          knownReferences.any((reference) => reference != currentReference)) {
        continue;
      }
      if (_sameFinancials(row, item.row) &&
          narration == _narration(item.row.narration)) {
        duplicates[index] = item.entryId;
        levels[index] =
            'overlap date/amount/direction and original narration occurrence';
        used.add(item.entryId);
        break;
      }
    }
  }

  final sortedLedger = [...entries.values]
    ..sort((a, b) => a.id.compareTo(b.id));
  return List.unmodifiable(
    List.generate(rows.length, (index) {
      final row = rows[index];
      if (!row.isValid) {
        return RowMatch(
          ordinal: row.ordinal,
          explanation: 'Invalid row; no duplicate or match suggestions made.',
        );
      }
      final duplicate = duplicates[index];
      if (duplicate != null) {
        return RowMatch(
          ordinal: row.ordinal,
          duplicateEntryId: duplicate,
          explanation:
              'Duplicate of "$duplicate": ${levels[index]}; one distinct existing entry consumed.',
        );
      }
      final manual = <String>[];
      for (final entry in sortedLedger) {
        final isManual =
            entry.source == 'manual' && entry.importBatchId == null;
        final isDerived = entry.source == 'derived';
        if ((isManual || isDerived) &&
            entry.accountId == accountId &&
            entry.direction == row.direction &&
            entry.amount == row.amount &&
            entry.date.differenceInDays(row.date!).abs() <= 2) {
          manual.add(entry.id);
        }
      }
      final explanations = <String>[];
      if (!safeReference(row) ||
          evidence.any(
            (item) =>
                _sameFinancials(row, item.row) &&
                ambiguousEntryIds.contains(item.entryId),
          )) {
        explanations.add(
          'Ambiguous reused reference or conflicting imported evidence; no automatic duplicate.',
        );
      } else {
        final stale = evidence.any(
          (item) => _sameFinancials(row, item.row) && !agreesWithLedger(item),
        );
        explanations.add(
          stale
              ? 'No automatic duplicate: source evidence is missing from or disagrees with the current imported ledger entry.'
              : 'No unused, unambiguous imported occurrence matched.',
        );
      }
      if (manual.isNotEmpty) {
        explanations.add(
          'Possible manual or derived entries within 2 days; user confirmation required, never auto-deleted.',
        );
      }
      return RowMatch(
        ordinal: row.ordinal,
        manualEntryIds: manual,
        explanation: explanations.join(' '),
      );
    }),
  );
}

String _reference(ParsedRow row) => (row.reference ?? '').trim().toLowerCase();

// Deliberately more conservative than payee normalization: do not erase any
// original reference/merchant digits or punctuation when suppressing money.
String _narration(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String _identity(ParsedRow row) =>
    '${row.date?.toIso()}|${row.amount?.paise}|${row.direction?.name}';

bool _sameFinancials(ParsedRow a, ParsedRow b) =>
    a.isValid &&
    b.isValid &&
    a.date == b.date &&
    a.amount == b.amount &&
    a.direction == b.direction;
