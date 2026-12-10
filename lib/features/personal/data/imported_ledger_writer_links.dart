part of 'imported_ledger_writer.dart';

/// Pair-linking write path of [ImportedLedgerWriter], kept in its own part so
/// the writer file stays small.
extension ImportedLedgerWriterLinks on ImportedLedgerWriter {
  /// Pairs two unclassified imported entries (<= 7 days apart), returning link ID.
  Future<String> linkPair({
    required String debitEntryId,
    required String creditEntryId,
    required TransactionKind kind,
  }) => db.transaction(() async {
    LedgerValidator.checkKindMovement(kind, movement: true);
    if (debitEntryId == creditEntryId) {
      throw ArgumentError('Choose two different entries.');
    }
    final debit = await _requireLinkableImport(debitEntryId);
    final credit = await _requireLinkableImport(creditEntryId);
    if (await _validator.hasInboundReturns([debit.id, credit.id])) {
      throw StateError('Entries with linked returns cannot be paired.');
    }
    if (debit.direction != EntryDirection.debit.name ||
        credit.direction != EntryDirection.credit.name) {
      throw ArgumentError(
        'Pair requires one debit entry and one credit entry.',
      );
    }
    if (debit.accountId == credit.accountId) {
      throw ArgumentError('Choose different accounts.');
    }
    if (debit.amountPaise != credit.amountPaise) {
      throw ArgumentError('Paired entries must have equal amounts.');
    }
    final days = LocalDate.parse(debit.date)
        .differenceInDays(LocalDate.parse(credit.date))
        .abs();
    if (days > 7) {
      throw ArgumentError('Paired entries must be at most 7 days apart.');
    }
    await _validator.requireMovementAccounts(
      debit.accountId,
      credit.accountId,
      kind,
    );

    final linkId = ids.newId();
    final now = clock.nowUtc();
    await _insertLink(linkId, kind);
    await _setLink(debit, kind, linkId, now);
    await _setLink(credit, kind, linkId, now);
    return linkId;
  });
}
