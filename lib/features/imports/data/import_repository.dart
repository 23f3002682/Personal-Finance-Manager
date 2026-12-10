import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/data/change_log_writer.dart';
import '../../personal/data/imported_ledger_writer.dart';
import '../../personal/data/ledger_validator.dart';
import '../../personal/domain/models.dart';
import '../../recurring/data/recurring_repository.dart';
import '../domain/ai_extraction.dart';
import '../domain/import_draft.dart';
import '../domain/import_gate.dart';
import '../domain/statement_models.dart';
import '../services/coverage.dart';

part 'import_backfill_seam.dart';
part 'import_batch_queries.dart';
part 'import_repository_commit.dart';
part 'import_repository_drafts.dart';
part 'import_repository_undo.dart';
part 'import_snapshot.dart';

/// Throws [FormatException] when [raw] is not a valid import batch `evidence_json` (backup restore, P2-7).
void checkBatchEvidenceJson(String raw) => _decodeBatchEvidence(raw);

/// Thrown when undoing an import batch would discard classifications,
/// entry attachment links or schedule matches unless the caller passes
/// `confirmLoss: true`.
final class UndoNeedsConfirmation implements Exception {
  /// Creates an exception carrying only affected entry counts.
  const UndoNeedsConfirmation({
    required this.attachments,
    required this.classified,
    this.scheduleMatches = 0,
    this.tagged = 0,
  });

  /// Number of entries in the batch with at least one attachment link.
  final int attachments;

  /// Number of entries in the batch that are classified or reviewed.
  final int classified;

  /// Number of recurring-schedule months matched to entries of the batch.
  final int scheduleMatches;

  /// Number of entries in the batch carrying at least one tag.
  final int tagged;

  @override
  String toString() =>
      'UndoNeedsConfirmation(attachments: $attachments, classified: $classified, '
      'scheduleMatches: $scheduleMatches, tagged: $tagged)';
}

/// Row counts grouped by review action for one import batch.
final class ImportRowCounts {
  /// Creates immutable per-action row counts.
  const ImportRowCounts({
    this.create = 0,
    this.skipDuplicate = 0,
    this.adoptExisting = 0,
    this.skipUser = 0,
  });

  final int create;
  final int skipDuplicate;
  final int adoptExisting;
  final int skipUser;

  /// Total number of rows across all actions.
  int get total => create + skipDuplicate + adoptExisting + skipUser;

  @override
  bool operator ==(Object other) =>
      other is ImportRowCounts &&
      other.create == create &&
      other.skipDuplicate == skipDuplicate &&
      other.adoptExisting == adoptExisting &&
      other.skipUser == skipUser;

  @override
  int get hashCode =>
      Object.hash(create, skipDuplicate, adoptExisting, skipUser);
}

/// Persistent lifecycle manager for `import_batches` and `import_rows`.
final class ImportRepository {
  /// Creates an [ImportRepository] backed by [db] with deterministic
  /// [clock] and [ids].
  ImportRepository(this.db, {required this.clock, required this.ids})
    : _writer = ImportedLedgerWriter(db, clock: clock, ids: ids),
      _validator = LedgerValidator(db);

  final AppDatabase db;
  final Clock clock;
  final IdGenerator ids;
  final ImportedLedgerWriter _writer;
  final LedgerValidator _validator;

  /// Verifies that [accountId] exists, is active, and fits [statementType]
  /// (D-051f).
  Future<void> requireAccountFitsStatementType({
    required String accountId,
    required StatementType statementType,
  }) async {
    final account = await _validator.requireAccount(accountId);
    if (account.archived) throw StateError('Account is archived.');
    final accountType = AccountType.values.byName(account.type);
    final expectedStatementType = switch (accountType) {
      AccountType.creditCard => StatementType.creditCard,
      AccountType.bank ||
      AccountType.cash ||
      AccountType.wallet ||
      AccountType.loan => StatementType.bank,
    };
    if (statementType != expectedStatementType) {
      throw StateError('This statement type does not fit the account.');
    }
  }

  /// Stages a parsed [statement] as a persistent draft and returns its batch ID.
  /// [ai] is written into the batch evidence only when non-null.
  Future<String> stage({
    required String accountId,
    required String fileHash,
    required String sourceName,
    required StatementType statementType,
    String? profileId,
    required ParsedStatement statement,
    AiEvidence? ai,
  }) => db.transaction(() async {
    if (fileHash.trim().isEmpty) {
      throw ArgumentError('File hash must not be blank.');
    }
    await requireAccountFitsStatementType(
      accountId: accountId,
      statementType: statementType,
    );
    if (profileId != null) {
      final profile = await (db.select(
        db.bankProfiles,
      )..where((t) => t.id.equals(profileId))).getSingleOrNull();
      if (profile == null) throw StateError('Bank profile not found.');
    }

    final batchId = ids.newId();
    final nowIso = clock.nowUtc().toIso8601String();
    try {
      await db
          .into(db.importBatches)
          .insert(
            ImportBatchesCompanion.insert(
              id: batchId,
              accountId: accountId,
              fileHash: fileHash,
              parserId: Value(statement.parserId),
              status: const Value('staged'),
              periodStart: Value(statement.metadata.periodStart?.toIso()),
              periodEnd: Value(statement.metadata.periodEnd?.toIso()),
              evidenceJson: Value(_encodeBatchEvidence(statement, ai: ai)),
              createdAt: nowIso,
              profileId: Value(profileId),
              sourceName: Value(sourceName),
              statementType: Value(statementType.name),
              openingPaise: Value(statement.metadata.openingBalance?.paise),
              closingPaise: Value(statement.metadata.closingBalance?.paise),
              reconcileStatus: const Value('pending'),
            ),
          );
    } on SqliteException catch (e) {
      if (_isUniqueViolation(e)) {
        await _throwUniqueStageError(accountId, fileHash);
      }
      rethrow;
    }

    await _insertImportRows(
      db,
      ids: ids,
      batchId: batchId,
      statement: statement,
    );
    return batchId;
  });

  /// Replaces all staged rows and metadata on [batchId], resetting decisions.
  Future<void> restage(String batchId, ParsedStatement statement) =>
      db.transaction(() async {
        final batch = await _requireBatch(
          db,
          batchId,
          expectedStatus: 'staged',
        );
        // The AI provenance belongs to the document, not to one parse.
        final ai = _decodeBatchEvidence(batch.evidenceJson).ai;
        await (db.delete(
          db.importRows,
        )..where((t) => t.batchId.equals(batchId))).go();
        await (db.update(
          db.importBatches,
        )..where((t) => t.id.equals(batchId))).write(
          ImportBatchesCompanion(
            parserId: Value(statement.parserId),
            periodStart: Value(statement.metadata.periodStart?.toIso()),
            periodEnd: Value(statement.metadata.periodEnd?.toIso()),
            openingPaise: Value(statement.metadata.openingBalance?.paise),
            closingPaise: Value(statement.metadata.closingBalance?.paise),
            evidenceJson: Value(_encodeBatchEvidence(statement, ai: ai)),
          ),
        );
        await _insertImportRows(
          db,
          ids: ids,
          batchId: batchId,
          statement: statement,
        );
      });

  /// Validates and persists one staged row [decision] at [ordinal].
  Future<void> setDecision(
    String batchId,
    int ordinal,
    RowDecision decision,
  ) => db.transaction(() async {
    final batch = await _requireBatch(db, batchId, expectedStatus: 'staged');
    final row =
        await (db.select(db.importRows)..where(
              (t) => t.batchId.equals(batchId) & t.ordinal.equals(ordinal),
            ))
            .getSingleOrNull();
    if (row == null) throw StateError('Import row not found.');

    final rawRow = _decodeRowEvidence(row.evidenceJson);
    final effectiveRow = effectiveStatement(
      ParsedStatement(
        parserId: batch.parserId ?? 'staged',
        metadata: const StatementMetadata(),
        rows: [rawRow],
      ),
      {ordinal: decision},
    ).rows.single;

    await _validateRowDecision(
      db,
      _validator,
      RecurringRepository(db, clock: clock, ids: ids),
      batch: batch,
      ordinal: ordinal,
      decision: decision,
      effectiveRow: effectiveRow,
    );

    await (db.update(db.importRows)..where((t) => t.id.equals(row.id))).write(
      ImportRowsCompanion(
        decisionJson: Value(jsonEncode(decision.toJson())),
        matchedEntryId: Value(decision.matchedEntryId),
      ),
    );
  });

  /// Deletes a staged draft batch and its cascading rows.
  Future<void> discard(String batchId) => db.transaction(() async {
    await _requireBatch(db, batchId, expectedStatus: 'staged');
    await (db.delete(
      db.importBatches,
    )..where((t) => t.id.equals(batchId))).go();
  });

  /// Builds a committed-ledger [LedgerSnapshot] for [batchId], or `null` when
  /// the statement period boundaries are missing.
  Future<LedgerSnapshot?> snapshot(String batchId) => db.transaction(() async {
    final batch = await _requireBatch(db, batchId);
    return _buildSnapshot(db, _validator, batch);
  });

  /// Evaluates Gate 1 and Gate 2 against current DB state for [batchId].
  Future<GateOutcome> evaluate(
    String batchId, {
    bool setOpeningFromStatement = false,
    bool acceptIncomplete = false,
  }) => db.transaction(() async {
    final batch = await _requireBatch(db, batchId);
    return _evaluateInDb(
      db,
      _validator,
      batch,
      setOpeningFromStatement: setOpeningFromStatement,
      acceptIncomplete: acceptIncomplete,
    );
  });

  /// Atomically commits a staged batch after re-evaluating gates and decisions.
  Future<void> commit(
    String batchId, {
    bool setOpeningFromStatement = false,
    bool acceptIncomplete = false,
    Future<void> Function(String step)? faultHook,
  }) => db.transaction(
    () => _commitBatch(
      db,
      clock: clock,
      ids: ids,
      writer: _writer,
      validator: _validator,
      batchId: batchId,
      setOpeningFromStatement: setOpeningFromStatement,
      acceptIncomplete: acceptIncomplete,
      faultHook: faultHook,
    ),
  );

  /// Atomically undoes a committed batch, deleting only what it created.
  Future<void> undo(String batchId, {bool confirmLoss = false}) =>
      db.transaction(
        () => _undoBatch(
          db,
          clock: clock,
          ids: ids,
          writer: _writer,
          validator: _validator,
          batchId: batchId,
          confirmLoss: confirmLoss,
        ),
      );

  /// Permanently removes an `undone` batch and its rows.
  Future<void> deletePermanently(String batchId) => db.transaction(() async {
    await _requireBatch(db, batchId, expectedStatus: 'undone');
    await (db.delete(
      db.importBatches,
    )..where((t) => t.id.equals(batchId))).go();
  });

  /// Lists import batches for [accountId], newest first.
  Future<List<ImportBatchSummary>> batches(String accountId) =>
      db.transaction(() => _listBatches(db, accountId));

  /// Statement coverage of the non-archived statement-tracked accounts for the
  /// months from [firstMonth] to [lastMonth]; only committed batches count.
  Future<CoverageGrid> coverageGrid({
    required LocalDate firstMonth,
    required LocalDate lastMonth,
  }) => _coverageGrid(db, firstMonth: firstMonth, lastMonth: lastMonth);

  /// Returns up to [limit] distinct PDF profile IDs most recently used by [accountId].
  Future<List<String>> recentPdfProfileIds(
    String accountId, {
    int limit = 3,
  }) async {
    if (limit <= 0) return const [];
    final rows = await db
        .customSelect(
          'SELECT b.profile_id AS profile_id '
          'FROM import_batches b '
          'JOIN bank_profiles p ON p.id = b.profile_id '
          "WHERE b.account_id = ? AND p.source_format = 'pdf' "
          'ORDER BY b.created_at DESC, b.id DESC',
          variables: [Variable(accountId)],
        )
        .get();
    final seen = <String>{};
    final result = <String>[];
    for (final row in rows) {
      final id = row.read<String>('profile_id');
      if (seen.add(id)) {
        result.add(id);
        if (result.length >= limit) break;
      }
    }
    return result;
  }

  /// Loads the full staged (or historical) draft for [batchId].
  Future<StagedDraft> draft(String batchId) => db.transaction(() async {
    final batch = await _requireBatch(db, batchId);
    return _loadDraft(db, batch);
  });

  Future<Never> _throwUniqueStageError(
    String accountId,
    String fileHash,
  ) async {
    final liveSameHash =
        await (db.select(db.importBatches)
              ..where(
                (t) =>
                    t.accountId.equals(accountId) &
                    t.fileHash.equals(fileHash) &
                    t.status.isIn(const ['staged', 'committed']),
              )
              ..limit(1))
            .getSingleOrNull();
    if (liveSameHash != null) {
      throw StateError(
        'This file is already imported or staged for this account '
        '(batch ${liveSameHash.id}).',
      );
    }
    final openDraft =
        await (db.select(db.importBatches)
              ..where(
                (t) =>
                    t.accountId.equals(accountId) & t.status.equals('staged'),
              )
              ..limit(1))
            .getSingleOrNull();
    if (openDraft != null) {
      throw StateError(
        'Finish or discard the open draft for this account first.',
      );
    }
    throw StateError('Unable to stage duplicate import draft.');
  }
}

bool _isUniqueViolation(SqliteException e) =>
    e.extendedResultCode == 2067 ||
    (e.resultCode == 19 && e.message.contains('UNIQUE'));
