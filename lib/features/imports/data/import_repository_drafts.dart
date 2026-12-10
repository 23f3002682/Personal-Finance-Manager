part of 'import_repository.dart';

/// Summary metadata for one persisted import batch.
final class ImportBatchSummary {
  /// Creates an immutable import batch summary for listing UIs.
  const ImportBatchSummary({
    required this.id,
    required this.accountId,
    required this.status,
    required this.reconcileStatus,
    this.period,
    required this.sourceName,
    required this.statementType,
    this.openingBalance,
    this.closingBalance,
    required this.counts,
    required this.createdAt,
    this.committedAt,
    this.undoneAt,
  });

  final String id;
  final String accountId;
  final String status;
  final String reconcileStatus;
  final ({LocalDate start, LocalDate end})? period;
  final String sourceName;
  final StatementType statementType;
  final Money? openingBalance;
  final Money? closingBalance;
  final ImportRowCounts counts;
  final DateTime createdAt;
  final DateTime? committedAt;
  final DateTime? undoneAt;
}

/// Staged (or historical) import batch payload loaded for review and gating.
final class StagedDraft {
  /// Creates an immutable staged draft view from persisted evidence and decisions.
  StagedDraft({
    required this.batchId,
    required this.accountId,
    required this.status,
    required this.reconcileStatus,
    required this.sourceName,
    required this.statementType,
    this.profileId,
    required this.evidence,
    required Map<int, RowDecision> decisions,
    required this.createdAt,
    this.ai,
  }) : decisions = Map.unmodifiable(decisions);

  final String batchId;
  final String accountId;
  final String status;
  final String reconcileStatus;
  final String sourceName;
  final StatementType statementType;
  final String? profileId;
  final ParsedStatement evidence;
  final Map<int, RowDecision> decisions;
  final DateTime createdAt;

  /// Provenance when the layout came from an accepted AI proposal.
  final AiEvidence? ai;

  /// Parsed statement metadata shortcut.
  StatementMetadata get metadata => evidence.metadata;

  /// Parsed card due details shortcut, if present.
  CardDueInfo? get cardDue => evidence.cardDue;

  /// Parsed evidence rows in statement order.
  List<ParsedRow> get rows => evidence.rows;
}
