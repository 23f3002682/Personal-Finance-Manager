import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../domain/cas_evidence.dart';
import '../domain/cas_gates.dart';
import '../domain/investment_codes.dart';
import '../domain/models.dart';
import 'investment_row_mapping.dart';

/// One CAS import batch of the default profile.
///
/// No toString override: the file hash and evidence stay out of logs.
final class CasBatch {
  const CasBatch({
    required this.id,
    required this.fileHash,
    required this.casType,
    required this.periodStart,
    required this.periodEnd,
    required this.status,
    required this.evidenceJson,
    required this.createdAt,
    required this.undoneAt,
  });

  final String id;
  final String fileHash;
  final CasType casType;
  final LocalDate periodStart;
  final LocalDate periodEnd;
  final CasBatchStatus status;
  final String evidenceJson;

  /// UTC.
  final DateTime createdAt;

  /// UTC; set exactly when undone.
  final DateTime? undoneAt;
}

/// The only writer of cas_batches and of investment_txns rows with source `cas` (TASK-084 §3).
///
/// Except [insertCasTxns], every method is one statement and opens no
/// transaction: `CasImportService` owns the transaction. No change logs: the
/// batch row itself is the record and stays as `undone`.
final class CasBatchRepository {
  /// Creates a repository over [database].
  CasBatchRepository({
    required this.database,
    required this.clock,
    required this.ids,
  });

  final AppDatabase database;
  final Clock clock;
  final IdGenerator ids;

  String _now() => clock.nowUtc().toIso8601String();

  /// True when a committed batch of the default profile has [fileHash].
  Future<bool> hasCommitted(String fileHash) async {
    final rows =
        await (database.select(database.casBatches)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    t.fileHash.equals(fileHash) &
                    t.status.equals(CasBatchStatus.committed.wire),
              )
              ..limit(1))
            .get();
    return rows.isNotEmpty;
  }

  /// The default-profile batch with [id], or null.
  Future<CasBatch?> batch(String id) async {
    final row =
        await (database.select(database.casBatches)..where(
              (t) => t.id.equals(id) & t.ownerId.equals(defaultProfileId),
            ))
            .getSingleOrNull();
    return row == null ? null : _batchOf(row);
  }

  /// Default-profile batches, created_at descending, then id descending.
  Future<List<CasBatch>> batches() async {
    final rows =
        await (database.select(database.casBatches)
              ..where((t) => t.ownerId.equals(defaultProfileId))
              ..orderBy([
                (t) => OrderingTerm.desc(t.createdAt),
                (t) => OrderingTerm.desc(t.id),
              ]))
            .get();
    return rows.map(_batchOf).toList();
  }

  /// Inserts a committed batch (evidence '{}', created_at = clock.nowUtc() ISO) and returns its new id.
  Future<String> insertBatch({
    required String fileHash,
    required CasType casType,
    required LocalDate periodStart,
    required LocalDate periodEnd,
  }) async {
    final id = ids.newId();
    await database
        .into(database.casBatches)
        .insert(
          CasBatchesCompanion.insert(
            id: id,
            ownerId: const Value(defaultProfileId),
            fileHash: fileHash,
            casType: casType.wire,
            periodStart: periodStart.toIso(),
            periodEnd: periodEnd.toIso(),
            status: CasBatchStatus.committed.wire,
            evidenceJson: const Value('{}'),
            createdAt: _now(),
          ),
        );
    return id;
  }

  /// Replaces the evidence of an existing batch; unknown id → StateError.
  Future<void> updateEvidence(String batchId, String evidenceJson) async {
    final changed =
        await (database.update(database.casBatches)
              ..where(_ofDefaultProfile(batchId)))
            .write(CasBatchesCompanion(evidenceJson: Value(evidenceJson)));
    _requireOne(changed);
  }

  /// Inserts [rows] for [holdingId] in order (source cas, cas_batch_id, evidence from casTxnEvidenceJson, note '',
  /// created_at = updated_at = now, ids from [ids]); returns the new ids in order. Runs in its own database.transaction (nests).
  Future<List<String>> insertCasTxns({
    required String batchId,
    required String holdingId,
    required List<PlannedCasTxn> rows,
  }) => database.transaction(() async {
    final now = _now();
    final created = <String>[];
    for (final row in rows) {
      final id = ids.newId();
      await database
          .into(database.investmentTxns)
          .insert(
            InvestmentTxnsCompanion.insert(
              id: id,
              holdingId: holdingId,
              date: row.date.toIso(),
              type: row.type.wire,
              unitsMicro: Value(row.units?.micro),
              priceMicro: Value(row.price?.micro),
              amountPaise: Value(row.amount?.paise),
              source: TxnSource.cas.wire,
              casBatchId: Value(batchId),
              evidenceJson: Value(casTxnEvidenceJson(row)),
              note: const Value(''),
              createdAt: now,
              updatedAt: now,
            ),
          );
      created.add(id);
    }
    return created;
  });

  /// The batch's transactions, ordered by holding_id, date, id.
  Future<List<InvestmentTxn>> txnsOfBatch(String batchId) async {
    final rows =
        await (database.select(database.investmentTxns)
              ..where((t) => t.casBatchId.equals(batchId))
              ..orderBy([
                (t) => OrderingTerm.asc(t.holdingId),
                (t) => OrderingTerm.asc(t.date),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(txnFromRow).toList();
  }

  /// True when a cas row of another batch on one of [holdingIds] is dated strictly after [after].
  Future<bool> hasLaterCasTxns({
    required Set<String> holdingIds,
    required String excludingBatchId,
    required LocalDate after,
  }) async {
    if (holdingIds.isEmpty) return false;
    final rows =
        await (database.select(database.investmentTxns)
              ..where(
                (t) =>
                    t.holdingId.isIn(holdingIds) &
                    t.source.equals(TxnSource.cas.wire) &
                    t.casBatchId.equals(excludingBatchId).not() &
                    t.date.isBiggerThanValue(after.toIso()),
              )
              ..limit(1))
            .get();
    return rows.isNotEmpty;
  }

  /// True when another committed batch of the default profile depends on
  /// [batch] on any of [holdingIds] (CAS-1).
  ///
  /// Uses the strict total order `(periodEnd, createdAt, id)` across committed
  /// batches (plus `txn.date > batch.periodEnd` as defense-in-depth) so the
  /// newest batch can always be undone first without deadlocking same-period or
  /// same-timestamp batches, while every later-period or later-committed
  /// overlapping batch blocks undoing an earlier one.
  Future<bool> hasDependentLaterBatch({
    required Set<String> holdingIds,
    required CasBatch batch,
  }) async {
    if (holdingIds.isEmpty) return false;
    final t = database.investmentTxns;
    final b = database.casBatches;
    final maxTxnDate = t.date.max();
    final query = database.selectOnly(t)
      ..addColumns([b.id, b.periodEnd, b.createdAt, maxTxnDate])
      ..join([innerJoin(b, b.id.equalsExp(t.casBatchId))])
      ..where(
        t.holdingId.isIn(holdingIds) &
            t.source.equals(TxnSource.cas.wire) &
            b.ownerId.equals(defaultProfileId) &
            b.status.equals(CasBatchStatus.committed.wire) &
            b.id.equals(batch.id).not(),
      )
      ..groupBy([b.id, b.periodEnd, b.createdAt]);
    final rows = await query.get();
    final batchCreatedAt = batch.createdAt.toUtc();
    for (final row in rows) {
      final otherId = row.read(b.id)!;
      final otherPeriodEnd = LocalDate.parse(row.read(b.periodEnd)!);
      final otherCreatedAt = DateTime.parse(row.read(b.createdAt)!).toUtc();
      final latestTxnDate = LocalDate.parse(row.read(maxTxnDate)!);
      if (latestTxnDate.isAfter(batch.periodEnd)) return true;
      final endCmp = otherPeriodEnd.compareTo(batch.periodEnd);
      if (endCmp > 0) return true;
      if (endCmp == 0) {
        final createdCmp = otherCreatedAt.compareTo(batchCreatedAt);
        if (createdCmp > 0 ||
            (createdCmp == 0 && otherId.compareTo(batch.id) > 0)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Sets ledger_entry_id to NULL on every transaction linked to an entry that
  /// a row of the batch is linked to, so whole link groups are cleared,
  /// manual rows included (TASK-086 §6: a partial group would break the
  /// total rule). The ledger entries stay (design §11).
  Future<void> clearLedgerLinks(String batchId) async {
    await database.customUpdate(
      'UPDATE investment_txns SET ledger_entry_id = NULL '
      'WHERE ledger_entry_id IN (SELECT ledger_entry_id FROM investment_txns '
      'WHERE cas_batch_id = ? AND ledger_entry_id IS NOT NULL)',
      variables: [Variable.withString(batchId)],
      updates: {database.investmentTxns},
      updateKind: UpdateKind.update,
    );
  }

  /// Deletes every transaction of the batch.
  Future<void> deleteBatchTxns(String batchId) async {
    await (database.delete(
      database.investmentTxns,
    )..where((t) => t.casBatchId.equals(batchId))).go();
  }

  /// Sets status undone and undone_at = clock.nowUtc() ISO; unknown id → StateError.
  Future<void> markUndone(String batchId) async {
    final changed =
        await (database.update(
          database.casBatches,
        )..where(_ofDefaultProfile(batchId))).write(
          CasBatchesCompanion(
            status: Value(CasBatchStatus.undone.wire),
            undoneAt: Value(_now()),
          ),
        );
    _requireOne(changed);
  }

  Expression<bool> Function($CasBatchesTable) _ofDefaultProfile(String id) =>
      (t) => t.id.equals(id) & t.ownerId.equals(defaultProfileId);

  // Fixed text: the id is never echoed.
  void _requireOne(int changed) {
    if (changed == 0) throw StateError('CAS batch not found.');
  }

  CasBatch _batchOf(CasBatchRow row) {
    final undoneAt = row.undoneAt;
    return CasBatch(
      id: row.id,
      fileHash: row.fileHash,
      casType: CasType.fromWire(row.casType),
      periodStart: LocalDate.parse(row.periodStart),
      periodEnd: LocalDate.parse(row.periodEnd),
      status: CasBatchStatus.fromWire(row.status),
      evidenceJson: row.evidenceJson,
      createdAt: DateTime.parse(row.createdAt).toUtc(),
      undoneAt: undoneAt == null ? null : DateTime.parse(undoneAt).toUtc(),
    );
  }
}
