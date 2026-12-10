part of 'personal_repository.dart';

/// Schedule- and import-match guard of [PersonalRepository], kept in its own
/// part so the repository file stays small.
extension _PersonalRepositorySchedule on PersonalRepository {
  /// Refuses an edit that moves a matched entry to another account or
  /// direction: a matched outcome must stay on its schedule's account and
  /// direction, and an import row's matched entry on its batch's account.
  /// Other edits of a matched entry are allowed.
  Future<void> _requireUnmatchedIfMoved(
    LedgerRow old,
    String accountId,
    EntryDirection direction,
  ) async {
    if (old.accountId == accountId && old.direction == direction.name) return;
    final outcomes =
        await (database.select(database.expectedEntries)
              ..where((t) => t.ledgerEntryId.equals(old.id))
              ..limit(1))
            .get();
    if (outcomes.isNotEmpty) {
      throw StateError('Unmatch this entry from its schedule first.');
    }
    // An import row's claim must stay on its batch's account (TASK-076, the
    // backup restore rule). Undone batches have already released theirs.
    final claims =
        await (database.select(database.importRows)
              ..where((t) => t.matchedEntryId.equals(old.id))
              ..limit(1))
            .get();
    if (claims.isNotEmpty) {
      throw StateError(
        'This entry is matched by an import. Change that import row or undo '
        'the import first.',
      );
    }
  }

  /// Refuses an edit of a linked entry that changes a fact the investment link
  /// rule checked (account, date, amount, direction, kind; TASK-086).
  /// Category, income source, narration, merchant and note may change.
  Future<void> _requireUnlinkedIfLinkFactsChange(
    LedgerRow old, {
    required String accountId,
    required LocalDate date,
    required Money amount,
    required EntryDirection direction,
    required TransactionKind kind,
  }) async {
    if (old.accountId == accountId &&
        old.date == date.toIso() &&
        old.amountPaise == amount.paise &&
        old.direction == direction.name &&
        old.kind == kind.name) {
      return;
    }
    if (await _validator.hasInvestmentLinks([old.id])) {
      throw StateError(
        'This entry is linked to an investment transaction. Unlink it first.',
      );
    }
  }
}
