import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/data/imported_ledger_writer.dart';
import '../../personal/domain/models.dart';
import '../../rules/domain/payee.dart';
import '../../settings/data/settings_repository.dart';
import '../data/recurring_repository.dart';
import '../domain/expected.dart';
import '../domain/expected_matching.dart';
import '../domain/recurring_detector.dart';
import '../domain/schedule.dart';
import '../domain/schedule_effect.dart';

/// Setting holding the dismissed recurring groups (`recurringGroupKey`).
const String recurringDismissedGroupsKey = 'recurringDismissedGroups';

/// Expected items for a range of months plus the schedules that cannot produce
/// expectations because an account is archived.
final class ExpectedView {
  /// Creates a view; the lists are not copied.
  const ExpectedView({
    required this.items,
    required this.archivedAccountScheduleIds,
  });

  /// Items as `expectedItems` returns them.
  final List<ExpectedItem> items;

  /// Active schedules whose account or counter account is archived, by name
  /// then id.
  final List<String> archivedAccountScheduleIds;
}

/// Combines schedules, outcomes and the clock into the "expected" view.
final class RecurringService {
  /// Creates a service reading through a [RecurringRepository] on [db].
  RecurringService(this.db, {required Clock clock, required IdGenerator ids})
    : _clock = clock,
      _repository = RecurringRepository(db, clock: clock, ids: ids),
      _writer = ImportedLedgerWriter(db, clock: clock, ids: ids),
      _settings = SettingsRepository(db);

  final AppDatabase db;
  final Clock _clock;
  final RecurringRepository _repository;
  final ImportedLedgerWriter _writer;
  final SettingsRepository _settings;

  /// Expected items for [from]..[to] inclusive as of today.
  ///
  /// Schedules on an archived account (or with an archived counter account)
  /// are left out of the items; the active ones are listed by id instead.
  Future<ExpectedView> expected({
    required YearMonth from,
    required YearMonth to,
  }) async {
    final outcomes = await _repository.outcomes(from: from, to: to);
    final schedules = await _repository.schedules();
    final archivedAccounts = {
      for (final account in await db.select(db.accounts).get())
        if (account.archived) account.id,
    };
    final kept = [
      for (final s in schedules)
        if (!archivedAccounts.contains(s.accountId) &&
            !archivedAccounts.contains(s.counterAccountId))
          s,
    ];
    final keptIds = {for (final s in kept) s.id};
    final items = expectedItems(
      schedules: kept,
      outcomes: [
        for (final o in outcomes)
          if (keptIds.contains(o.scheduleId)) o,
      ],
      from: from,
      to: to,
      today: _clock.today(),
    );
    return ExpectedView(
      items: items,
      archivedAccountScheduleIds: [
        for (final s in schedules)
          if (s.active && !keptIds.contains(s.id)) s.id,
      ],
    );
  }

  /// Suggestions pairing pending/overdue items of [from]..[to] with unmatched
  /// ledger entries.
  ///
  /// Candidates are non-derived entries dated from three days before [from]
  /// to seven days after [to], not matched to any schedule and not linked,
  /// except transfers (an EMI's bank leg is a linked transfer). Nothing is
  /// written.
  Future<List<ExpectedMatchSuggestion>> ledgerMatchSuggestions({
    required YearMonth from,
    required YearMonth to,
  }) async {
    final view = await expected(from: from, to: to);
    final x = db.expectedEntries;
    final matched = db.selectOnly(x)
      ..addColumns([x.ledgerEntryId])
      ..where(x.ledgerEntryId.isNotNull());
    final rows =
        await (db.select(db.ledgerEntries)
              ..where(
                (t) =>
                    t.date.isBetweenValues(
                      from.firstDay.addDays(-3).toIso(),
                      to.lastDay.addDays(7).toIso(),
                    ) &
                    t.source.equals('derived').not() &
                    t.id.isNotInQuery(matched) &
                    (t.linkGroupId.isNull() |
                        t.kind.equals(TransactionKind.transfer.name)),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.date),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    final otherLegs = await _otherLegAccounts(rows);
    return suggestExpectedMatches(
      items: view.items,
      schedules: {for (final s in await _repository.schedules()) s.id: s},
      candidates: [
        for (final row in rows)
          // A linked row needs exactly one other leg to name its counter.
          if (row.linkGroupId == null || otherLegs[row.id]?.length == 1)
            MatchCandidate(
              key: row.id,
              accountId: row.accountId,
              date: LocalDate.parse(row.date),
              amount: Money(row.amountPaise),
              direction: EntryDirection.values.byName(row.direction),
              payeeKey: normalizePayee(row.narration),
              linkedCounterAccountId: row.linkGroupId == null
                  ? null
                  : otherLegs[row.id]!.single,
            ),
      ],
    );
  }

  /// For each linked row in [rows], the accounts of the other legs of its
  /// link group (one query); unlinked rows are absent.
  Future<Map<String, List<String>>> _otherLegAccounts(
    List<LedgerRow> rows,
  ) async {
    final groups = {
      for (final row in rows)
        if (row.linkGroupId != null) row.linkGroupId!,
    };
    if (groups.isEmpty) return const {};
    final legs =
        await (db.select(db.ledgerEntries)
              ..where((t) => t.linkGroupId.isIn(groups))
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return {
      for (final row in rows)
        if (row.linkGroupId != null)
          row.id: [
            for (final leg in legs)
              if (leg.linkGroupId == row.linkGroupId && leg.id != row.id)
                leg.accountId,
          ],
    };
  }

  /// User confirms: classify per [scheduleEffect] (imported, unlinked entries
  /// only) and record the match, in one transaction.
  ///
  /// Manual entries keep their classification (they belong to the user), and
  /// so do linked entries (a linked entry is a movement). Any failure leaves
  /// both the entry and the outcomes unchanged.
  Future<void> confirmMatch(
    String scheduleId,
    YearMonth month,
    String entryId,
  ) => db.transaction(() async {
    final schedule = await _repository.byId(scheduleId);
    if (schedule == null) throw StateError('Schedule $scheduleId not found.');
    final entry = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(entryId))).getSingleOrNull();
    if (entry == null) throw StateError('Transaction not found.');
    final groupId = entry.linkGroupId;
    if (groupId != null) {
      final others =
          await (db.select(db.ledgerEntries)..where(
                (t) =>
                    t.linkGroupId.equals(groupId) & t.id.equals(entryId).not(),
              ))
              .get();
      if (entry.kind != TransactionKind.transfer.name ||
          schedule.type != ScheduleType.emi ||
          others.length != 1 ||
          others.single.accountId != schedule.counterAccountId) {
        throw StateError(
          'A linked entry can only match the EMI schedule of its other account.',
        );
      }
    }
    final effect = scheduleEffect(schedule);
    if (effect is ClassifyAs &&
        entry.source == 'import' &&
        entry.linkGroupId == null) {
      await _writer.classifyImported(
        entryId,
        kind: effect.kind,
        categoryId: effect.categoryId,
        incomeSourceId: effect.incomeSourceId,
        merchant: entry.merchant,
        note: entry.note,
        reviewed: true,
      );
    }
    await _repository.recordMatch(scheduleId, month, entryId);
  });

  /// Debits that repeat once a month, over the four months ending with the
  /// last complete month. Nothing is written.
  Future<List<RecurringSuggestion>> recurringSuggestions() async {
    // A half-finished month cannot form a pattern.
    final through = _clock.today().yearMonth.addMonths(-1);
    final from = through.addMonths(-3).firstDay;
    final e = db.ledgerEntries;
    final rows =
        await (db.select(e)
              ..where(
                (t) =>
                    t.direction.equals(EntryDirection.debit.name) &
                    t.date.isBetweenValues(
                      from.toIso(),
                      through.lastDay.toIso(),
                    ),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.date),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    final entries = [
      for (final row in rows)
        DetectorEntry(
          entryId: row.id,
          accountId: row.accountId,
          date: LocalDate.parse(row.date),
          amount: Money(row.amountPaise),
          direction: EntryDirection.values.byName(row.direction),
          kind: TransactionKind.values.byName(row.kind),
          payeeKey: normalizePayee(row.narration),
          narration: row.narration,
        ),
    ];
    final x = db.expectedEntries;
    final matched =
        await (db.selectOnly(x, distinct: true)
              ..addColumns([x.ledgerEntryId])
              ..where(x.ledgerEntryId.isNotNull()))
            .get();
    return detectRecurringPayments(
      entries: entries,
      through: through,
      matchedEntryIds: {for (final r in matched) r.read(x.ledgerEntryId)!},
      scheduledGroupKeys: {
        for (final s in await _repository.schedules())
          if (s.matchKey != null) recurringGroupKey(s.accountId, s.matchKey!),
      },
      dismissedGroupKeys: await _readKeys(
        _settings,
        recurringDismissedGroupsKey,
      ),
    );
  }

  /// "Yes": saves a schedule pre-filled from [suggestion]. [type], [name],
  /// [categoryId] and [counterAccountId] are the caller's; no entries are
  /// classified.
  Future<RecurringSchedule> acceptRecurring(
    RecurringSuggestion suggestion, {
    required String name,
    required ScheduleType type,
    String? categoryId,
    String? counterAccountId,
  }) => _repository.create(
    name: name,
    type: type,
    dayOfMonth: suggestion.dayOfMonth,
    accountId: suggestion.accountId,
    counterAccountId: counterAccountId,
    categoryId: categoryId,
    matchKey: suggestion.payeeKey,
    startMonth: suggestion.firstMonth,
    amount: suggestion.amount,
  );

  /// "Dismiss": remembers the suggestion's group so it is not offered again.
  Future<void> dismissRecurring(RecurringSuggestion suggestion) =>
      db.transaction(
        () => _addKey(
          _settings,
          recurringDismissedGroupsKey,
          recurringGroupKey(suggestion.accountId, suggestion.payeeKey),
        ),
      );
}

/// The string list stored under [key]; a missing key is an empty set.
Future<Set<String>> _readKeys(SettingsRepository settings, String key) async {
  final value = await settings.read(key);
  if (value == null) return {};
  if (value is! List || value.any((item) => item is! String)) {
    throw StateError('Setting $key is unreadable.');
  }
  return value.cast<String>().toSet();
}

/// Adds [item] to the sorted, duplicate-free list stored under [key].
Future<void> _addKey(
  SettingsRepository settings,
  String key,
  String item,
) async {
  final items = await _readKeys(settings, key)
    ..add(item);
  await settings.write(key, items.toList()..sort());
}
