part of '../backup_service.dart';

// Restore rules of `networth_snapshots` (D-068 a, TASK-118): the SQL checks
// plus the same strict `CloseTotals` parser as `CloseRecordRepository`.

/// Months are `YYYY-MM`, `closed_at` is UTC, the totals parse, are canonical
/// and are dated the month's last day, and each (owner, month) appears once.
void _validateCloseRow(String table, _Row row, Set<String> keys) {
  if (table != 'networth_snapshots') return;
  final month = row['month']! as String;
  _require(_isMonth(month));
  // Mirrors the SQL CHECK: `YearMonth` is years 1–9999, so no year 0000.
  _require(!month.startsWith('0000'));
  _require(_utc(row['closed_at']! as String) != null);
  final raw = row['totals_json']! as String;
  final totals = CloseTotals.tryParse(raw);
  // Canonical bytes only: no duplicate keys or extra whitespace (CL-3).
  _require(
    totals != null &&
        totals.encode() == raw &&
        totals.date == YearMonth.parse(month).lastDay,
  );
  _require(keys.add(_key([row['owner_id'], month])));
}
