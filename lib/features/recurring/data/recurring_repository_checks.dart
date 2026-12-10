part of 'recurring_repository.dart';

/// Reference checks of [RecurringRepository], kept in their own part so the
/// repository file stays small.
extension _RecurringRepositoryChecks on RecurringRepository {
  Future<void> _checkAccounts(RecurringSchedule schedule) async {
    final account = await _account(schedule.accountId);
    if (account == null) throw ArgumentError('Account does not exist.');
    if (account.archived) throw ArgumentError('Account is archived.');
    if (account.type == 'loan') {
      throw ArgumentError('A loan account cannot hold a schedule.');
    }
    final type = schedule.type;
    if ((type == ScheduleType.sip || type == ScheduleType.emi) &&
        !const {'bank', 'cash', 'wallet'}.contains(account.type)) {
      throw ArgumentError('SIP and EMI need a bank, cash or wallet account.');
    }
    if (type == ScheduleType.emi) {
      final counter = await _account(schedule.counterAccountId!);
      if (counter == null) {
        throw ArgumentError('Counter account does not exist.');
      }
      if (counter.archived) {
        throw ArgumentError('Counter account is archived.');
      }
      if (counter.type != 'loan') {
        throw ArgumentError('The counter account of an EMI must be a loan.');
      }
    }
  }

  Future<AccountRow?> _account(String id) =>
      (db.select(db.accounts)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> _checkCategory(RecurringSchedule schedule) async {
    final categoryId = schedule.categoryId;
    if (categoryId == null) return;
    final type = schedule.type;
    if (type == ScheduleType.sip || type == ScheduleType.emi) {
      throw ArgumentError('SIP and EMI schedules have no category.');
    }
    final category = await (db.select(
      db.categories,
    )..where((t) => t.id.equals(categoryId))).getSingleOrNull();
    if (category == null) throw ArgumentError('Category does not exist.');
    if (category.archived) throw ArgumentError('Category is archived.');
    final wanted = (type == ScheduleType.salary || type == ScheduleType.income)
        ? 'income'
        : 'expense';
    if (category.type != wanted) {
      throw ArgumentError('Category type does not fit the schedule type.');
    }
  }

  Future<void> _checkIncomeSource(RecurringSchedule schedule) async {
    final sourceId = schedule.incomeSourceId;
    if (sourceId == null) return;
    final source = await (db.select(
      db.incomeSources,
    )..where((t) => t.id.equals(sourceId))).getSingleOrNull();
    if (source == null) throw ArgumentError('Income source does not exist.');
    if (source.archived) throw ArgumentError('Income source is archived.');
  }

  /// A closed holding is allowed (history); only existence and owner count.
  Future<void> _checkHolding(RecurringSchedule schedule) async {
    final holdingId = schedule.holdingId;
    if (holdingId == null) return;
    final holding =
        await (db.select(db.holdings)..where(
              (t) =>
                  t.id.equals(holdingId) & t.ownerId.equals(defaultProfileId),
            ))
            .getSingleOrNull();
    if (holding == null) throw ArgumentError('Holding does not exist.');
  }

  /// [schedule] with [holdingId] instead of its own; the model validates it.
  RecurringSchedule _withHolding(
    RecurringSchedule schedule,
    String? holdingId,
  ) => RecurringSchedule(
    id: schedule.id,
    name: schedule.name,
    type: schedule.type,
    dayOfMonth: schedule.dayOfMonth,
    accountId: schedule.accountId,
    counterAccountId: schedule.counterAccountId,
    categoryId: schedule.categoryId,
    incomeSourceId: schedule.incomeSourceId,
    holdingId: holdingId,
    matchKey: schedule.matchKey,
    amountToleranceBp: schedule.amountToleranceBp,
    startMonth: schedule.startMonth,
    endMonth: schedule.endMonth,
    active: schedule.active,
    changes: schedule.changes,
  );

  /// Refuses an entry that is missing, derived, or not on the schedule's
  /// account and direction. The message carries no entry text.
  Future<void> _checkMatchEntry(
    RecurringSchedule schedule,
    String entryId,
  ) async {
    final entry = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(entryId))).getSingleOrNull();
    if (entry == null ||
        entry.source == 'derived' ||
        entry.accountId != schedule.accountId ||
        entry.direction != schedule.direction.name) {
      throw ArgumentError('Entry does not fit this schedule.');
    }
  }
}

/// Runs [insert], turning a violation of `expected_one_per_entry` into a
/// [StateError].
Future<void> _guardEntryMatchedOnce(Future<void> Function() insert) async {
  try {
    await insert();
  } on SqliteException catch (e) {
    final unique =
        e.extendedResultCode == 2067 ||
        (e.resultCode == 19 && e.message.contains('UNIQUE'));
    if (unique && e.message.contains('ledger_entry_id')) {
      throw StateError('Entry is already matched to a schedule.');
    }
    rethrow;
  }
}
