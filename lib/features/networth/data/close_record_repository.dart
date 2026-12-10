import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../domain/close_record.dart';

/// Close records of the default profile (D-068 a). Written only by
/// `CloseService`; no delete in v1 (re-closing replaces).
final class CloseRecordRepository {
  /// Creates the repository on [database].
  CloseRecordRepository(this.database);

  /// The database.
  final AppDatabase database;

  /// The record of [month], if it was closed.
  Future<CloseRecord?> record(YearMonth month) async {
    final query = database.select(database.netWorthSnapshots)
      ..where(
        (t) =>
            t.ownerId.equals(defaultProfileId) & t.month.equals(month.toIso()),
      );
    final row = await query.getSingleOrNull();
    return row == null ? null : _toRecord(row);
  }

  /// Records from [from] to [to] inclusive (either end open), by month.
  Future<List<CloseRecord>> records({YearMonth? from, YearMonth? to}) async {
    final query = database.select(database.netWorthSnapshots)
      ..where((t) {
        var where = t.ownerId.equals(defaultProfileId);
        if (from != null) {
          where = where & t.month.isBiggerOrEqualValue(from.toIso());
        }
        if (to != null) {
          where = where & t.month.isSmallerOrEqualValue(to.toIso());
        }
        return where;
      })
      ..orderBy([(t) => OrderingTerm.asc(t.month)]);
    return [for (final row in await query.get()) _toRecord(row)];
  }

  /// Inserts or replaces the record of its month.
  Future<void> put(CloseRecord record) => putAll([record]);

  /// Inserts or replaces every record, all or nothing (one transaction).
  Future<void> putAll(List<CloseRecord> records) async {
    final encoded = [for (final record in records) _checkWritable(record)];
    await database.transaction(() async {
      for (final (i, record) in records.indexed) {
        await database
            .into(database.netWorthSnapshots)
            .insert(
              NetWorthSnapshotsCompanion.insert(
                month: record.month.toIso(),
                totalsJson: encoded[i],
                closedAt: record.closedAt.toIso8601String(),
              ),
              mode: InsertMode.insertOrReplace,
            );
      }
    });
  }
}

/// Checks [record] reads back as written; returns its `totals_json`.
String _checkWritable(CloseRecord record) {
  final closedAt = record.closedAt;
  if (!closedAt.isUtc) throw ArgumentError('closedAt must be UTC.');
  // Outside 1–9999 the ISO text gains a sign and never reads back (CL-2).
  if (closedAt.year < 1 || closedAt.year > 9999) {
    throw ArgumentError('closedAt year out of range.');
  }
  if (record.totals.date != record.month.lastDay) {
    throw ArgumentError('Totals must be dated the month\'s last day.');
  }
  final encoded = record.totals.encode();
  if (CloseTotals.tryParse(encoded) == null) {
    throw ArgumentError('Invalid close totals.');
  }
  return encoded;
}

CloseRecord _toRecord(NetWorthSnapshotRow row) {
  final month = _tryMonth(row.month);
  final totals = CloseTotals.tryParse(row.totalsJson);
  final closedAt = DateTime.tryParse(row.closedAt);
  if (month == null ||
      totals == null ||
      totals.date != month.lastDay ||
      closedAt == null ||
      !closedAt.isUtc ||
      closedAt.toIso8601String() != row.closedAt) {
    throw StateError('Invalid close record.');
  }
  return CloseRecord(month: month, totals: totals, closedAt: closedAt);
}

YearMonth? _tryMonth(String text) {
  try {
    return YearMonth.parse(text);
  } on FormatException {
    return null;
  }
}
