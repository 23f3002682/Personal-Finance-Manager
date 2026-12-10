import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../domain/expected.dart';
import '../domain/schedule.dart';

part 'recurring_repository_checks.dart';

/// Maximum inclusive range length of [RecurringRepository.outcomes] (the domain
/// limit of `expectedItems`).
const _maxRangeMonths = 120;

/// Persistence boundary for recurring schedules, their amount history and the
/// outcomes (matched or skipped) of single schedule-months.
///
/// Schedules are settings, like rules: no change-log rows are written.
final class RecurringRepository {
  /// Creates a [RecurringRepository] backed by [db].
  RecurringRepository(this.db, {required this.clock, required this.ids});

  final AppDatabase db;
  final Clock clock;
  final IdGenerator ids;

  /// All schedules of the default profile with their amount history, ordered by
  /// name then id.
  Future<List<RecurringSchedule>> schedules() async {
    final rows =
        await (db.select(db.recurringSchedules)
              ..where((t) => t.ownerId.equals(defaultProfileId))
              ..orderBy([
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    final changes = <String, List<ScheduleChangeRow>>{};
    for (final change in await db.select(db.scheduleChanges).get()) {
      (changes[change.scheduleId] ??= []).add(change);
    }
    return [for (final row in rows) _fromRow(row, changes[row.id] ?? const [])];
  }

  /// The schedule with [id], or `null` if it does not exist.
  Future<RecurringSchedule?> byId(String id) async {
    final row = await (db.select(
      db.recurringSchedules,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return _fromRow(row, await _changeRows(id));
  }

  /// Creates a schedule and its first amount change in one transaction.
  Future<RecurringSchedule> create({
    required String name,
    required ScheduleType type,
    required int dayOfMonth,
    required String accountId,
    String? counterAccountId,
    String? categoryId,
    String? incomeSourceId,
    String? holdingId,
    String? matchKey,
    int? amountToleranceBp,
    required YearMonth startMonth,
    YearMonth? endMonth,
    required Money amount,
  }) => db.transaction(() async {
    final schedule = RecurringSchedule(
      id: ids.newId(),
      name: name,
      type: type,
      dayOfMonth: dayOfMonth,
      accountId: accountId,
      counterAccountId: counterAccountId,
      categoryId: categoryId,
      incomeSourceId: incomeSourceId,
      holdingId: holdingId,
      matchKey: matchKey,
      amountToleranceBp: amountToleranceBp,
      startMonth: startMonth,
      endMonth: endMonth,
      changes: [ScheduleChange(effectiveMonth: startMonth, amount: amount)],
    );
    await _checkAccounts(schedule);
    await _checkCategory(schedule);
    await _checkIncomeSource(schedule);
    await _checkHolding(schedule);
    final now = clock.nowUtc().toIso8601String();
    await db
        .into(db.recurringSchedules)
        .insert(
          RecurringSchedulesCompanion.insert(
            id: schedule.id,
            type: type.name,
            name: schedule.name,
            dayOfMonth: dayOfMonth,
            accountId: accountId,
            counterAccountId: Value(counterAccountId),
            categoryId: Value(categoryId),
            incomeSourceId: Value(incomeSourceId),
            holdingId: Value(holdingId),
            matchKey: Value(schedule.matchKey),
            amountToleranceBp: Value(schedule.amountToleranceBp),
            startMonth: startMonth.toString(),
            endMonth: Value(endMonth?.toString()),
            active: const Value(true),
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db
        .into(db.scheduleChanges)
        .insert(
          ScheduleChangesCompanion.insert(
            scheduleId: schedule.id,
            effectiveMonth: startMonth.toString(),
            amountPaise: amount.paise,
          ),
        );
    return schedule;
  });

  /// Edits the fields a schedule may change after creation. Type, account,
  /// counter account and start month never change.
  Future<RecurringSchedule> update(
    String id, {
    required String name,
    required int dayOfMonth,
    String? categoryId,
    String? incomeSourceId,
    String? matchKey,
    required int amountToleranceBp,
    YearMonth? endMonth,
    required bool active,
  }) => db.transaction(() async {
    final current = await _require(id);
    final updated = RecurringSchedule(
      id: current.id,
      name: name,
      type: current.type,
      dayOfMonth: dayOfMonth,
      accountId: current.accountId,
      counterAccountId: current.counterAccountId,
      categoryId: categoryId,
      incomeSourceId: incomeSourceId,
      holdingId: current.holdingId,
      matchKey: matchKey,
      amountToleranceBp: amountToleranceBp,
      startMonth: current.startMonth,
      endMonth: endMonth,
      active: active,
      changes: current.changes,
    );
    // Only a changed reference is re-checked, so a schedule whose category was
    // archived later can still be renamed or ended.
    if (categoryId != current.categoryId) await _checkCategory(updated);
    if (incomeSourceId != current.incomeSourceId) {
      await _checkIncomeSource(updated);
    }
    if (endMonth != null) {
      final later =
          await (db.select(db.expectedEntries)
                ..where(
                  (t) =>
                      t.scheduleId.equals(id) &
                      t.month.isBiggerThanValue(endMonth.toString()),
                )
                ..limit(1))
              .get();
      if (later.isNotEmpty) {
        throw StateError('Outcomes exist after the new end month.');
      }
    }
    await (db.update(
      db.recurringSchedules,
    )..where((t) => t.id.equals(id))).write(
      RecurringSchedulesCompanion(
        name: Value(updated.name),
        dayOfMonth: Value(dayOfMonth),
        categoryId: Value(categoryId),
        incomeSourceId: Value(incomeSourceId),
        matchKey: Value(updated.matchKey),
        amountToleranceBp: Value(amountToleranceBp),
        endMonth: Value(endMonth?.toString()),
        active: Value(active),
        updatedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
    return updated;
  });

  /// Sets the holding a SIP schedule buys, or clears it with null.
  Future<RecurringSchedule> setHolding(String id, String? holdingId) =>
      db.transaction(() async {
        // The model refuses a holding on any type but SIP.
        final updated = _withHolding(await _require(id), holdingId);
        await _checkHolding(updated);
        await (db.update(db.recurringSchedules)..where((t) => t.id.equals(id)))
            .write(RecurringSchedulesCompanion(holdingId: Value(holdingId)));
        await _touch(id);
        return updated;
      });

  /// Sets the amount from [month] on (insert or replace the change at that
  /// month).
  Future<void> setAmountFrom(String id, YearMonth month, Money amount) =>
      db.transaction(() async {
        final schedule = await _require(id);
        if (!schedule.coversMonth(month)) {
          throw ArgumentError('Month is outside the schedule.');
        }
        // Validates that the amount is positive.
        final change = ScheduleChange(effectiveMonth: month, amount: amount);
        await db
            .into(db.scheduleChanges)
            .insertOnConflictUpdate(
              ScheduleChangesCompanion.insert(
                scheduleId: id,
                effectiveMonth: month.toString(),
                amountPaise: change.amount.paise,
              ),
            );
        await _touch(id);
      });

  /// Removes the change at [month]; the change at the start month cannot be
  /// removed.
  Future<void> removeAmountChange(String id, YearMonth month) => db.transaction(
    () async {
      final schedule = await _require(id);
      if (month == schedule.startMonth) {
        throw ArgumentError('The amount at the start month cannot be removed.');
      }
      final removed =
          await (db.delete(db.scheduleChanges)..where(
                (t) =>
                    t.scheduleId.equals(id) &
                    t.effectiveMonth.equals(month.toString()),
              ))
              .go();
      if (removed == 0) {
        throw StateError('Schedule $id has no amount change at that month.');
      }
      await _touch(id);
    },
  );

  /// Outcomes of all schedules within [from]..[to] inclusive, matched amounts
  /// read from the ledger.
  Future<List<ExpectedOutcome>> outcomes({
    required YearMonth from,
    required YearMonth to,
  }) async {
    if (from.isAfter(to)) {
      throw ArgumentError('Range start month must not be after end month.');
    }
    if (to.monthsSince(from) + 1 > _maxRangeMonths) {
      throw ArgumentError('Range must not exceed $_maxRangeMonths months.');
    }
    final query =
        db.select(db.expectedEntries).join([
            innerJoin(
              db.recurringSchedules,
              db.recurringSchedules.id.equalsExp(db.expectedEntries.scheduleId),
            ),
            leftOuterJoin(
              db.ledgerEntries,
              db.ledgerEntries.id.equalsExp(db.expectedEntries.ledgerEntryId),
            ),
          ])
          ..where(
            db.recurringSchedules.ownerId.equals(defaultProfileId) &
                db.expectedEntries.month.isBetweenValues(
                  from.toString(),
                  to.toString(),
                ),
          )
          ..orderBy([
            OrderingTerm.asc(db.expectedEntries.month),
            OrderingTerm.asc(db.expectedEntries.scheduleId),
          ]);
    final result = <ExpectedOutcome>[];
    for (final row in await query.get()) {
      final outcome = row.readTable(db.expectedEntries);
      final entryId = outcome.ledgerEntryId;
      final ledger = row.readTableOrNull(db.ledgerEntries);
      if (entryId != null && ledger == null) {
        // The FK has no delete action, so this cannot happen.
        throw StateError(
          'Outcome of schedule ${outcome.scheduleId} is broken.',
        );
      }
      result.add(
        ExpectedOutcome(
          scheduleId: outcome.scheduleId,
          month: YearMonth.parse(outcome.month),
          ledgerEntryId: entryId,
          matchedAmount: ledger == null ? null : Money(ledger.amountPaise),
        ),
      );
    }
    return result;
  }

  /// Marks [month] of an active schedule as skipped.
  Future<void> skip(String scheduleId, YearMonth month) =>
      db.transaction(() async {
        final schedule = await _require(scheduleId);
        if (!schedule.coversMonth(month)) {
          throw ArgumentError('Month is outside the schedule.');
        }
        if (!schedule.active) {
          throw ArgumentError('A paused schedule cannot skip a month.');
        }
        if (await _outcomeRow(scheduleId, month) != null) {
          throw StateError('This month already has an outcome.');
        }
        await db
            .into(db.expectedEntries)
            .insert(
              ExpectedEntriesCompanion.insert(
                id: ids.newId(),
                scheduleId: scheduleId,
                month: month.toString(),
                status: 'skipped',
                createdAt: clock.nowUtc().toIso8601String(),
              ),
            );
      });

  /// Records that ledger entry [entryId] pays [month] of schedule [scheduleId].
  ///
  /// A paused schedule's covered months can still be matched. The entry must
  /// be a non-derived entry on the schedule's account and direction, and not
  /// matched elsewhere. The entry itself is not changed.
  Future<void> recordMatch(
    String scheduleId,
    YearMonth month,
    String entryId,
  ) => db.transaction(() async {
    final schedule = await _require(scheduleId);
    if (!schedule.coversMonth(month)) {
      throw ArgumentError('Month is outside the schedule.');
    }
    if (await _outcomeRow(scheduleId, month) != null) {
      throw StateError('This month already has an outcome.');
    }
    await _checkMatchEntry(schedule, entryId);
    await _guardEntryMatchedOnce(
      () => db
          .into(db.expectedEntries)
          .insert(
            ExpectedEntriesCompanion.insert(
              id: ids.newId(),
              scheduleId: scheduleId,
              month: month.toString(),
              status: 'matched',
              ledgerEntryId: Value(entryId),
              createdAt: clock.nowUtc().toIso8601String(),
            ),
          ),
    );
  });

  /// Removes the skip of [month].
  Future<void> unskip(String scheduleId, YearMonth month) =>
      _deleteOutcome(scheduleId, month, 'skipped');

  /// Deletes a matched outcome; the entry keeps its classification.
  Future<void> unmatch(String scheduleId, YearMonth month) =>
      _deleteOutcome(scheduleId, month, 'matched');

  Future<void> _deleteOutcome(
    String scheduleId,
    YearMonth month,
    String status,
  ) => db.transaction(() async {
    await _require(scheduleId);
    final removed =
        await (db.delete(db.expectedEntries)..where(
              (t) =>
                  t.scheduleId.equals(scheduleId) &
                  t.month.equals(month.toString()) &
                  t.status.equals(status),
            ))
            .go();
    if (removed == 0) {
      throw StateError('Schedule $scheduleId has no $status outcome there.');
    }
  });

  Future<ExpectedEntryRow?> _outcomeRow(String scheduleId, YearMonth month) =>
      (db.select(db.expectedEntries)..where(
            (t) =>
                t.scheduleId.equals(scheduleId) &
                t.month.equals(month.toString()),
          ))
          .getSingleOrNull();

  Future<RecurringSchedule> _require(String id) async {
    final schedule = await byId(id);
    if (schedule == null) throw StateError('Schedule $id not found.');
    return schedule;
  }

  Future<void> _touch(String id) =>
      (db.update(db.recurringSchedules)..where((t) => t.id.equals(id))).write(
        RecurringSchedulesCompanion(
          updatedAt: Value(clock.nowUtc().toIso8601String()),
        ),
      );

  Future<List<ScheduleChangeRow>> _changeRows(String id) => (db.select(
    db.scheduleChanges,
  )..where((t) => t.scheduleId.equals(id))).get();

  RecurringSchedule _fromRow(
    RecurringScheduleRow row,
    List<ScheduleChangeRow> changes,
  ) {
    try {
      return RecurringSchedule(
        id: row.id,
        name: row.name,
        type: ScheduleType.values.byName(row.type),
        dayOfMonth: row.dayOfMonth,
        accountId: row.accountId,
        counterAccountId: row.counterAccountId,
        categoryId: row.categoryId,
        incomeSourceId: row.incomeSourceId,
        holdingId: row.holdingId,
        matchKey: row.matchKey,
        amountToleranceBp: row.amountToleranceBp,
        startMonth: YearMonth.parse(row.startMonth),
        endMonth: row.endMonth == null ? null : YearMonth.parse(row.endMonth!),
        active: row.active,
        changes: [
          for (final change in changes)
            ScheduleChange(
              effectiveMonth: YearMonth.parse(change.effectiveMonth),
              amount: Money(change.amountPaise),
            ),
        ],
      );
    } on Object {
      // Never include the row's text: names and keys are personal data.
      throw StateError('Schedule ${row.id} is unreadable.');
    }
  }
}
