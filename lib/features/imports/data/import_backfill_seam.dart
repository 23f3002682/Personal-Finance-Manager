part of 'import_repository.dart';

/// The backfill seam of [account] (D-058 b): the day its earliest committed
/// statement starts, when that statement's early rows (D-051b) pulled the
/// opening before it. Null when the opening date is the backfill boundary.
Future<LocalDate?> _backfillSeam(AppDatabase db, AccountRow account) async {
  final minRow = await db
      .customSelect(
        'SELECT MIN(period_start) AS s FROM import_batches '
        "WHERE account_id = ? AND status = 'committed' "
        'AND period_start IS NOT NULL',
        variables: [Variable(account.id)],
      )
      .getSingle();
  final seamRaw = minRow.readNullable<String>('s');
  if (seamRaw == null) return null;
  final seam = LocalDate.parse(seamRaw);
  final openingDate = LocalDate.parse(account.openingDate);
  if (!openingDate.isBefore(seam)) return null;

  // The opening must be exactly what a batch starting on the seam applied;
  // an opening edited since then keeps the old boundary.
  final atSeam =
      await (db.select(db.importBatches)
            ..where(
              (t) =>
                  t.accountId.equals(account.id) &
                  t.status.equals('committed') &
                  t.periodStart.equals(seamRaw),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();
  var appliedHere = false;
  for (final row in atSeam) {
    // An undecodable summary throws, as in `_walkBackOpening`.
    final applied = _decodeBatchEvidence(row.evidenceJson)
        .summary
        ?.appliedOpening;
    if (applied != null &&
        applied.date == openingDate &&
        applied.paise == account.openingPaise) {
      appliedHere = true;
    }
  }
  if (!appliedHere) return null;

  // Every entry before the seam must be an early row of a committed, dated
  // batch of this account; anything else (a manual entry, say) belongs to
  // the opening and keeps the old boundary.
  final beforeRow = await db
      .customSelect(
        'SELECT COUNT(*) AS n FROM ledger_entries '
        'WHERE account_id = ? AND date < ?',
        variables: [Variable(account.id), Variable(seamRaw)],
      )
      .getSingle();
  if (beforeRow.read<int>('n') == 0) return null;
  final otherRow = await db
      .customSelect(
        'SELECT COUNT(*) AS n FROM ledger_entries e '
        'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
        'WHERE e.account_id = ? AND e.date < ? '
        "AND NOT COALESCE(e.source = 'import' AND b.account_id = ? "
        "AND b.status = 'committed' AND b.period_start IS NOT NULL, 0)",
        variables: [
          Variable(account.id),
          Variable(seamRaw),
          Variable(account.id),
        ],
      )
      .getSingle();
  if (otherRow.read<int>('n') != 0) return null;
  return seam;
}
