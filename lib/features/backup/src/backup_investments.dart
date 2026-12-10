part of '../backup_service.dart';

// Restore rules of the investment tables (D-055, TASK-069). They reuse the
// shape rules of `investment_codes.dart` that the investment repository will
// also apply; dangling ids are already rejected by `PRAGMA foreign_key_check`.

/// The cross-row investment rules. No row value ever reaches an error.
Future<void> _investmentBusinessRules(AppDatabase db) async {
  try {
    await _checkInvestments(db);
  } on ArgumentError {
    // Unknown codes (`fromWire`) and out-of-range dates carry fixed texts;
    // the backup still reports only its own category.
    _fail(BackupError.invalidData);
  } on FormatException {
    // `LocalDate.parse` echoes its input: never let it escape.
    _fail(BackupError.invalidData);
  }
}

Future<void> _checkInvestments(AppDatabase db) async {
  // SQLite trim() strips only ASCII space, whereas Dart constructors trim
  // tabs/newlines/NBSP too; check Dart trim rules here (E-01).
  for (final row in await db.select(db.instrumentCategories).get()) {
    _require(row.name.trim().isNotEmpty);
  }
  final instrumentMethods = <String, ValuationMethod>{};
  for (final row in await db.select(db.instruments).get()) {
    _require(row.name.trim().isNotEmpty);
    if (row.symbol != null) {
      _require(
        row.symbol!.trim().isNotEmpty && row.symbol == row.symbol!.trim(),
      );
    }
    instrumentMethods[row.id] = ValuationMethod.fromWire(row.valuationMethod);
  }
  final holdings = {
    for (final row in await db.select(db.holdings).get()) row.id: row,
  };
  final methods = <String, ValuationMethod>{};

  // A SIP schedule's holding (TASK-087) belongs to the schedule's profile.
  for (final schedule in await db.select(db.recurringSchedules).get()) {
    final holdingId = schedule.holdingId;
    if (holdingId == null) continue;
    _require(holdings[holdingId] != null);
    _require(holdings[holdingId]!.ownerId == schedule.ownerId);
  }

  // 1. Holding terms fit the instrument's valuation method.
  for (final holding in holdings.values) {
    _require(holding.accountRef == holding.accountRef.trim());
    final method = instrumentMethods[holding.instrumentId];
    _require(method != null);
    methods[holding.id] = method!;
    _require(
      holdingTermsProblem(
            method: method,
            rateBp: holding.rateBp,
            compounding: holding.compounding == null
                ? null
                : Compounding.fromWire(holding.compounding!),
            payout: holding.payout == null
                ? null
                : FdPayout.fromWire(holding.payout!),
            maturityDate: holding.maturityDate == null
                ? null
                : LocalDate.parse(holding.maturityDate!),
          ) ==
          null,
    );
  }

  final batches = {
    for (final row in await db.select(db.casBatches).get()) row.id: row,
  };
  for (final batch in batches.values) {
    // 9. Evidence the CAS commit wrote; undo never rewrites it (TASK-090).
    _require(CasBatchEvidence.tryParse(batch.evidenceJson) != null);
    if (batch.undoneAt != null) {
      _require(!_utc(batch.undoneAt!)!.isBefore(_utc(batch.createdAt)!));
    }
  }
  // Row order does not matter: every check is per row, and
  // `firstNegativeUnitsDate` sums each date's movements together.
  final movements = <String, List<UnitMovement>>{};
  final linkGroups = <String, List<InvestmentTxnRow>>{};
  final txnOwners = <String, String>{};
  for (final txn in await db.select(db.investmentTxns).get()) {
    final holding = holdings[txn.holdingId];
    _require(holding != null);
    final method = methods[txn.holdingId]!;
    final type = InvestmentTxnType.fromWire(txn.type);
    // 2. Transaction shape fits the holding's valuation method.
    _require(
      txnShapeProblem(
            method: method,
            type: type,
            unitsMicro: txn.unitsMicro,
            priceMicro: txn.priceMicro,
            amountPaise: txn.amountPaise,
          ) ==
          null,
    );
    // 3. Not before the holding was opened (no upper bound: a payout can
    // follow a closure).
    final date = LocalDate.parse(txn.date);
    _require(!date.isBefore(LocalDate.parse(holding!.openedOn)));
    if (method.usesUnits) {
      (movements[txn.holdingId] ??= []).add((
        date: date,
        type: type,
        unitsMicro: txn.unitsMicro,
      ));
    }
    // 5. A CAS row belongs to a live batch of the holding's own profile.
    if (txn.casBatchId != null) {
      final batch = batches[txn.casBatchId];
      _require(
        batch != null &&
            CasBatchStatus.fromWire(batch.status) == CasBatchStatus.committed &&
            batch.ownerId == holding.ownerId,
      );
    }
    // 5. ...and its evidence is exactly what the CAS commit writes; `manual`
    // rows' evidence is not checked.
    if (TxnSource.fromWire(txn.source) == TxnSource.cas) {
      _require(isCasTxnEvidenceJson(txn.evidenceJson, type: type));
    }
    // 6. Ledger links: collected here, checked per entry below.
    if (txn.ledgerEntryId != null) {
      (linkGroups[txn.ledgerEntryId!] ??= []).add(txn);
      txnOwners[txn.id] = holding.ownerId;
    }
  }

  // 6. Each linked entry with its whole group passes the link rule (design
  // §10, `ledgerLinkProblem`, the same check `linkLedgerEntry` runs), and
  // every linked transaction's holding has the entry's owner.
  if (linkGroups.isNotEmpty) {
    final entries = {
      for (final row
          in await db
              .customSelect(
                'SELECT e.id, e.date, e.amount_paise, e.direction, e.kind, '
                'e.owner_id, a.type FROM ledger_entries e '
                'JOIN accounts a ON a.id = e.account_id '
                'WHERE e.id IN (SELECT ledger_entry_id FROM investment_txns '
                'WHERE ledger_entry_id IS NOT NULL)',
              )
              .get())
        row.read<String>('id'): row,
    };
    for (final MapEntry(key: entryId, value: group) in linkGroups.entries) {
      final entry = entries[entryId];
      _require(entry != null);
      final owner = entry!.read<String>('owner_id');
      _require(group.every((t) => txnOwners[t.id] == owner));
      group.sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        return byDate != 0 ? byDate : a.id.compareTo(b.id);
      });
      _require(
        ledgerLinkProblem(
              LinkEntryFacts(
                date: LocalDate.parse(entry.read<String>('date')),
                amount: Money(entry.read<int>('amount_paise')),
                direction: EntryDirection.values.byName(
                  entry.read<String>('direction'),
                ),
                kind: TransactionKind.values.byName(entry.read<String>('kind')),
                accountType: AccountType.values.byName(
                  entry.read<String>('type'),
                ),
              ),
              [
                for (final t in group)
                  LinkTxnFacts(
                    date: LocalDate.parse(t.date),
                    type: InvestmentTxnType.fromWire(t.type),
                    amount: t.amountPaise == null
                        ? null
                        : Money(t.amountPaise!),
                  ),
              ],
            ) ==
            null,
      );
    }
  }

  // 4. Units never negative at the end of any date.
  for (final holdingMovements in movements.values) {
    _require(firstNegativeUnitsDate(holdingMovements) == null);
  }

  // 3 and 7. Valuations: on or after opening, and only for `manual` holdings.
  for (final valuation in await db.select(db.valuations).get()) {
    final holding = holdings[valuation.holdingId];
    _require(holding != null);
    _require(
      !LocalDate.parse(valuation.date)
          .isBefore(LocalDate.parse(holding!.openedOn)),
    );
    _require(methods[valuation.holdingId] == ValuationMethod.manual);
  }
}
