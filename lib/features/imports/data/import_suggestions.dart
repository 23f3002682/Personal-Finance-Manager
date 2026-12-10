import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/data/ledger_validator.dart';
import '../../personal/domain/models.dart';
import '../../rules/data/rule_repository.dart';
import '../domain/duplicate_detection.dart';
import '../domain/import_draft.dart';
import '../domain/pairing.dart';
import '../domain/statement_models.dart';
import 'import_repository.dart';
import 'import_rule_suggestions.dart' show RuleHint;
import 'import_schedule_suggestions.dart';

export 'import_rule_suggestions.dart' show RuleHint;
export 'import_schedule_suggestions.dart' show ScheduleOption;

/// Duplicate, manual-match, cross-account pair, rule and schedule
/// suggestions, and file warnings for one staged import batch.
final class ImportSuggestions {
  /// Creates immutable suggestions for one staged import batch.
  ImportSuggestions({
    Map<int, String> duplicates = const {},
    Map<int, List<String>> manualMatches = const {},
    List<PairSuggestion> pairs = const [],
    List<String> warnings = const [],
    Map<int, RowDecision> ruleDefaults = const {},
    Map<int, RuleHint> ruleHints = const {},
    Map<String, String> ruleNames = const {},
    Map<int, List<ScheduleOption>> scheduleOptions = const {},
    Map<int, RowDecision> scheduleDefaults = const {},
    Map<String, String> scheduleNames = const {},
  }) : duplicates = Map.unmodifiable(duplicates),
       manualMatches = Map.unmodifiable({
         for (final entry in manualMatches.entries)
           entry.key: List<String>.unmodifiable(entry.value),
       }),
       pairs = List.unmodifiable(pairs),
       warnings = List.unmodifiable(warnings),
       ruleDefaults = Map.unmodifiable(ruleDefaults),
       ruleHints = Map.unmodifiable(ruleHints),
       ruleNames = Map.unmodifiable(ruleNames),
       scheduleOptions = Map.unmodifiable({
         for (final entry in scheduleOptions.entries)
           entry.key: List<ScheduleOption>.unmodifiable(entry.value),
       }),
       scheduleDefaults = Map.unmodifiable(scheduleDefaults),
       scheduleNames = Map.unmodifiable(scheduleNames);

  /// Map from row ordinal to the matched existing imported ledger entry ID.
  final Map<int, String> duplicates;

  /// Map from row ordinal to candidate manual ledger entry IDs within 2 days.
  final Map<int, List<String>> manualMatches;

  /// Cross-account transfer and card-payment pair suggestions per row.
  final List<PairSuggestion> pairs;

  /// File-level warnings for this staged batch.
  final List<String> warnings;

  /// Row ordinal to the winning rule's default decision (rules without a
  /// movement hint only).
  final Map<int, RowDecision> ruleDefaults;

  /// Row ordinal to the winning rule's movement hint.
  final Map<int, RuleHint> ruleHints;

  /// Rule id to name for every rule named by these suggestions or by a current
  /// decision. A deleted rule is absent.
  final Map<String, String> ruleNames;

  /// Row ordinal to every pending schedule-month the row fits.
  final Map<int, List<ScheduleOption>> scheduleOptions;

  /// Row ordinal to the default decision of its unique, classifying match.
  final Map<int, RowDecision> scheduleDefaults;

  /// Schedule id to name for every schedule named by these suggestions or by
  /// a current decision. A deleted schedule is absent.
  final Map<String, String> scheduleNames;
}

/// Returns the inclusive date window used to load duplicate evidence and
/// candidate ledger entries for a batch, or `null` when neither statement
/// period boundaries nor any parsed/overridden row date are present.
({LocalDate start, LocalDate end})? suggestionDateRange(
  StatementMetadata metadata,
  List<ParsedRow> effectiveRows,
) {
  final periodStart = metadata.periodStart;
  final periodEnd = metadata.periodEnd;
  if (periodStart != null && periodEnd != null) {
    return (start: periodStart, end: periodEnd);
  }
  LocalDate? minDate;
  LocalDate? maxDate;
  for (final row in effectiveRows) {
    final date = row.date;
    if (date == null) continue;
    if (minDate == null || date.isBefore(minDate)) minDate = date;
    if (maxDate == null || date.isAfter(maxDate)) maxDate = date;
  }
  if (minDate == null || maxDate == null) return null;
  return (start: minDate, end: maxDate);
}

/// Enforces one-claim-per-entry across [rowMatches] and [pairSuggestions] with
/// priority `duplicate -> manual -> pair`, respecting entries already claimed
/// in [decisions] by other rows.
ImportSuggestions resolveSuggestionClaims({
  required List<RowMatch> rowMatches,
  required List<PairSuggestion> pairSuggestions,
  required Map<int, RowDecision> decisions,
  List<String> warnings = const [],
}) {
  final preClaimedOwners = <String, Set<int>>{};
  for (final entry in decisions.entries) {
    final matchedId = entry.value.matchedEntryId;
    if (matchedId != null) {
      preClaimedOwners.putIfAbsent(matchedId, () => {}).add(entry.key);
    }
    final pairId = entry.value.movement?.pairEntryId;
    if (pairId != null) {
      preClaimedOwners.putIfAbsent(pairId, () => {}).add(entry.key);
    }
  }

  bool isClaimedByOtherRow(String entryId, int ordinal) {
    final owners = preClaimedOwners[entryId];
    return owners != null && owners.any((owner) => owner != ordinal);
  }

  final duplicates = <int, String>{};
  final claimedDuplicateIds = <String>{};
  for (final match in rowMatches) {
    final dupId = match.duplicateEntryId;
    if (dupId == null) continue;
    if (isClaimedByOtherRow(dupId, match.ordinal)) continue;
    if (!claimedDuplicateIds.add(dupId)) continue;
    duplicates[match.ordinal] = dupId;
  }

  final manualMatches = <int, List<String>>{};
  final claimedManualIds = <String>{};
  for (final match in rowMatches) {
    if (duplicates.containsKey(match.ordinal)) continue;
    final filtered = [
      for (final entryId in match.manualEntryIds)
        if (!claimedDuplicateIds.contains(entryId) &&
            !isClaimedByOtherRow(entryId, match.ordinal))
          entryId,
    ];
    if (filtered.isNotEmpty) {
      manualMatches[match.ordinal] = filtered;
      claimedManualIds.addAll(filtered);
    }
  }

  final pairs = <PairSuggestion>[];
  for (final suggestion in pairSuggestions) {
    if (duplicates.containsKey(suggestion.ordinal)) continue;
    final filtered = [
      for (final candidate in suggestion.candidates)
        if (!claimedDuplicateIds.contains(candidate.entryId) &&
            !claimedManualIds.contains(candidate.entryId) &&
            !isClaimedByOtherRow(candidate.entryId, suggestion.ordinal))
          candidate,
    ];
    if (filtered.isNotEmpty) {
      pairs.add(
        PairSuggestion(ordinal: suggestion.ordinal, candidates: filtered),
      );
    }
  }

  return ImportSuggestions(
    duplicates: duplicates,
    manualMatches: manualMatches,
    pairs: pairs,
    warnings: warnings,
  );
}

/// Loads bounded duplicate evidence, manual entries, cross-account pair
/// candidates, rule outcomes and schedule matches for [batchId], resolves
/// claim priority, and optionally preselects untouched duplicate rows as
/// `skipDuplicate` and untouched, rule-default or schedule-default rows with
/// the unique schedule match's default, else the winning rule's default.
Future<ImportSuggestions> suggestForBatch(
  ImportRepository repo,
  AppDatabase db,
  String batchId, {
  required RuleRepository rules,
  bool applyDefaults = true,
}) => db.transaction(() async {
  final draft = await repo.draft(batchId);
  final batchRow = await (db.select(
    db.importBatches,
  )..where((t) => t.id.equals(batchId))).getSingle();

  final otherHashBatches =
      await (db.select(db.importBatches)
            ..where(
              (t) =>
                  t.fileHash.equals(batchRow.fileHash) &
                  t.accountId.equals(draft.accountId).not() &
                  t.status.isIn(const ['staged', 'committed']),
            )
            ..orderBy([
              (t) => OrderingTerm.desc(t.createdAt),
              (t) => OrderingTerm.desc(t.id),
            ]))
          .get();
  final warnings = [
    for (final other in otherHashBatches)
      'This file was also imported into another account (batch ${other.id}).',
  ];

  final effectiveRows = effectiveStatement(
    draft.evidence,
    draft.decisions,
  ).rows;
  final range = suggestionDateRange(draft.metadata, effectiveRows);

  final ImportSuggestions suggestions;
  // Set only when some row has a date; rules need it only for such rows.
  AccountType? draftAccountType;
  if (range == null) {
    suggestions = ImportSuggestions(warnings: warnings);
  } else {
    final dupStart = range.start.addDays(-3).toIso();
    final dupEnd = range.end.addDays(3).toIso();
    final overlappingBatches =
        await (db.select(db.importBatches)
              ..where(
                (t) =>
                    t.accountId.equals(draft.accountId) &
                    t.status.equals('committed') &
                    t.periodStart.isNotNull() &
                    t.periodEnd.isNotNull() &
                    t.periodStart.isSmallerOrEqualValue(dupEnd) &
                    t.periodEnd.isBiggerOrEqualValue(dupStart),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.periodStart),
                (t) => OrderingTerm.asc(t.periodEnd),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();

    final imported = <ExistingImportedRow>[];
    final batchIds = [for (final batch in overlappingBatches) batch.id];
    for (var i = 0; i < batchIds.length; i += 500) {
      final chunk = batchIds.sublist(i, (i + 500).clamp(0, batchIds.length));
      final rows =
          await (db.select(db.importRows)
                ..where(
                  (t) => t.batchId.isIn(chunk) & t.ledgerEntryId.isNotNull(),
                )
                ..orderBy([
                  (t) => OrderingTerm.asc(t.batchId),
                  (t) => OrderingTerm.asc(t.ordinal),
                ]))
              .get();
      for (final row in rows) {
        final decoded = jsonDecode(row.evidenceJson);
        if (decoded is! Map) {
          throw const FormatException('Expected object for row evidence_json.');
        }
        final parsed = ParsedRow.fromJson(Map<String, Object?>.from(decoded));
        imported.add(
          ExistingImportedRow(
            entryId: row.ledgerEntryId!,
            accountId: draft.accountId,
            row: parsed,
          ),
        );
      }
    }

    final ledger = await _loadCommittedEntries(
      db,
      whereSql: 'e.account_id = ? AND e.date >= ? AND e.date <= ?',
      variables: [
        Variable(draft.accountId),
        Variable(dupStart),
        Variable(dupEnd),
      ],
    );

    final accountRows = await (db.select(
      db.accounts,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    final accounts = <Account>[];
    final accountLast4 = <String, String>{};
    for (final row in accountRows) {
      final type = AccountType.values.byName(row.type);
      accounts.add(
        Account(
          id: row.id,
          name: row.name,
          type: type,
          openingBalance: Money(row.openingPaise),
          openingDate: LocalDate.parse(row.openingDate),
          archived: row.archived,
        ),
      );
      if (row.numberLast4 != null) {
        accountLast4[row.id] = row.numberLast4!;
      }
      if (row.id == draft.accountId) {
        draftAccountType = type;
      }
    }
    if (draftAccountType == null) {
      throw StateError('Account not found.');
    }

    final pairStart = range.start.addDays(-5).toIso();
    final pairEnd = range.end.addDays(5).toIso();
    final pairCandidates = await _loadCommittedEntries(
      db,
      whereSql: 'e.account_id != ? AND e.date >= ? AND e.date <= ?',
      variables: [
        Variable(draft.accountId),
        Variable(pairStart),
        Variable(pairEnd),
      ],
    );

    final rowMatches = detectRowMatches(
      accountId: draft.accountId,
      rows: effectiveRows,
      imported: imported,
      ledger: ledger,
    );
    final rawPairs = suggestPairs(
      accountId: draft.accountId,
      accountType: draftAccountType,
      rows: effectiveRows,
      decisions: draft.decisions,
      candidates: pairCandidates,
      accounts: accounts,
      accountLast4: accountLast4,
    );

    suggestions = resolveSuggestionClaims(
      rowMatches: rowMatches,
      pairSuggestions: rawPairs,
      decisions: draft.decisions,
      warnings: warnings,
    );
  }

  return addRowDefaults(
    repo,
    batchId,
    suggestions,
    rules: rules,
    accountId: draft.accountId,
    accountType: draftAccountType,
    rows: effectiveRows,
    decisions: draft.decisions,
    applyDefaults: applyDefaults,
  );
});

Future<List<LedgerTransaction>> _loadCommittedEntries(
  AppDatabase db, {
  required String whereSql,
  required List<Variable<Object>> variables,
}) async {
  final rows = await db
      .customSelect(
        'SELECT e.* FROM ledger_entries e '
        'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
        'WHERE $whereSql '
        "AND (e.import_batch_id IS NULL OR b.status = 'committed') "
        'ORDER BY e.date ASC, e.id ASC',
        variables: variables,
        readsFrom: {db.ledgerEntries},
      )
      .map((r) => db.ledgerEntries.map(r.data))
      .get();
  return [for (final row in rows) ledgerEntryFromRow(row)];
}
