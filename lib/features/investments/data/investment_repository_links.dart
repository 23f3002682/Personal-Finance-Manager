part of 'investment_repository.dart';

// Bodies of the ledger-link methods (TASK-086, design §10). Every function
// here runs inside the `database.transaction` that the public method on
// [InvestmentRepository] opens; all checks run before the first write.

/// The default-profile ledger row with [entryId], or `notFound`.
Future<LedgerRow> _requireOwnEntry(AppDatabase db, String entryId) async {
  final row =
      await (db.select(db.ledgerEntries)..where(
            (t) => t.id.equals(entryId) & t.ownerId.equals(defaultProfileId),
          ))
          .getSingleOrNull();
  if (row == null) throw _refuse(InvestmentProblem.notFound);
  return row;
}

/// Transaction rows linked to [entryId], by date then id.
Future<List<InvestmentTxnRow>> _linkedRows(AppDatabase db, String entryId) =>
    (db.select(db.investmentTxns)
          ..where((t) => t.ledgerEntryId.equals(entryId))
          ..orderBy([
            (t) => OrderingTerm.asc(t.date),
            (t) => OrderingTerm.asc(t.id),
          ]))
        .get();

Future<void> _linkLedgerEntry(
  InvestmentRepository repo,
  String entryId,
  List<String> txnIds,
) async {
  final db = repo.database;
  // 1. The id list.
  if (txnIds.isEmpty) {
    throw const InvestmentException(
      InvestmentProblem.ledgerLink,
      link: LinkProblem.noTransactions,
    );
  }
  if (txnIds.toSet().length != txnIds.length) {
    throw ArgumentError('Transaction ids must be distinct.');
  }

  // 2. The entry and its account.
  final entry = await _requireOwnEntry(db, entryId);
  final account = await (db.select(
    db.accounts,
  )..where((t) => t.id.equals(entry.accountId))).getSingleOrNull();
  if (account == null) throw _refuse(InvestmentProblem.notFound);

  // 3. A group is linked in one step.
  if ((await _linkedRows(db, entryId)).isNotEmpty) {
    throw _refuse(InvestmentProblem.entryLinked);
  }

  // 4. Each transaction, in the given order.
  final rows = <InvestmentTxnRow>[];
  for (final id in txnIds) {
    final row = await (db.select(
      db.investmentTxns,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || await repo._holdingRow(row.holdingId) == null) {
      throw _refuse(InvestmentProblem.notFound);
    }
    if (row.ledgerEntryId != null) throw _refuse(InvestmentProblem.txnLinked);
    rows.add(row);
  }

  // 5. The link rule on the whole group.
  final problem = ledgerLinkProblem(
    LinkEntryFacts(
      date: LocalDate.parse(entry.date),
      amount: Money(entry.amountPaise),
      direction: EntryDirection.values.byName(entry.direction),
      kind: TransactionKind.values.byName(entry.kind),
      accountType: AccountType.values.byName(account.type),
    ),
    [
      for (final row in rows)
        LinkTxnFacts(
          date: LocalDate.parse(row.date),
          type: InvestmentTxnType.fromWire(row.type),
          amount: row.amountPaise == null ? null : Money(row.amountPaise!),
        ),
    ],
  );
  if (problem != null) {
    throw InvestmentException(InvestmentProblem.ledgerLink, link: problem);
  }

  // 6. Writes, by id.
  final now = repo._now();
  for (final row in rows.toList()..sort((a, b) => a.id.compareTo(b.id))) {
    await _audit(repo, 'investment_txn', row.id, 'link', row.toJson());
    await (db.update(
      db.investmentTxns,
    )..where((t) => t.id.equals(row.id))).write(
      InvestmentTxnsCompanion(
        ledgerEntryId: Value(entryId),
        updatedAt: Value(now),
      ),
    );
  }
}

Future<void> _unlinkLedgerEntry(
  InvestmentRepository repo,
  String entryId,
) async {
  final db = repo.database;
  await _requireOwnEntry(db, entryId);
  final rows = await _linkedRows(db, entryId);
  if (rows.isEmpty) throw _refuse(InvestmentProblem.notFound);
  final now = repo._now();
  for (final row in rows.toList()..sort((a, b) => a.id.compareTo(b.id))) {
    await _audit(repo, 'investment_txn', row.id, 'unlink', row.toJson());
    await (db.update(
      db.investmentTxns,
    )..where((t) => t.id.equals(row.id))).write(
      InvestmentTxnsCompanion(
        ledgerEntryId: const Value(null),
        updatedAt: Value(now),
      ),
    );
  }
}

Future<List<InvestmentTxn>> _linkedTransactions(
  AppDatabase db,
  String entryId,
) async => (await _linkedRows(db, entryId)).map(txnFromRow).toList();
