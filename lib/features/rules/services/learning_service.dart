import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/money/money.dart';
import '../../personal/data/imported_ledger_writer.dart';
import '../../personal/domain/models.dart';
import '../data/rule_repository.dart';
import '../domain/learning.dart';
import '../domain/payee.dart';
import '../domain/rule.dart';
import 'rule_service.dart';

/// The "Always do this for this payee?" question after a manual classification.
final class LearningQuestion {
  /// Creates a question about [proposal] for entries of [direction].
  const LearningQuestion({
    required this.proposal,
    required this.direction,
    required this.existingRuleId,
    required this.wouldChange,
  });

  /// The rule that "Yes" would save.
  final RuleProposal proposal;

  /// Direction of the classified entry (also a condition of [proposal]).
  final EntryDirection direction;

  /// A learned rule with the same conditions; the question is then "update
  /// the existing rule?".
  final String? existingRuleId;

  /// Dry run: open entries whose result this rule would change.
  final int wouldChange;
}

/// One group of the "unknown payees" list.
final class UnknownPayee {
  /// Creates a group of [count] entries totalling [total].
  const UnknownPayee({
    required this.payeeKey,
    required this.direction,
    required this.count,
    required this.total,
    required this.sampleNarration,
  });

  /// `normalizePayee(narration)` shared by the group's entries.
  final String payeeKey;

  /// Direction shared by the group's entries.
  final EntryDirection direction;

  /// Number of entries in the group.
  final int count;

  /// Sum of the group's amounts.
  final Money total;

  /// Narration of the group's latest entry (by date, then id).
  final String sampleNarration;
}

/// The "unknown payees" list: unclassified, unreviewed imported entries.
final class UnknownPayees {
  /// Creates the list; [groups] must already be in display order.
  UnknownPayees({
    required List<UnknownPayee> groups,
    required this.withoutPayee,
  }) : groups = List<UnknownPayee>.unmodifiable(groups);

  /// Groups ordered by total, count, payee key (descending, descending,
  /// ascending), then debit before credit.
  final List<UnknownPayee> groups;

  /// Open unclassified entries whose payee key is empty.
  final int withoutPayee;
}

/// Outcome of [LearningService.classifyGroup].
final class GroupClassification {
  /// Creates an outcome of [classified] entries and an optional [question].
  const GroupClassification({required this.classified, this.question});

  /// Number of entries classified.
  final int classified;

  /// The question to ask next, or `null`.
  final LearningQuestion? question;
}

/// Turns the user's classifications into learned rules (design §4.5, D-048).
final class LearningService {
  /// Creates a service backed by [db]; builds its repository, rule service
  /// and writer.
  LearningService(this.db, {required Clock clock, required IdGenerator ids})
    : _rules = RuleRepository(db, clock: clock, ids: ids),
      _service = RuleService(db, clock: clock, ids: ids),
      _writer = ImportedLedgerWriter(db, clock: clock, ids: ids);

  /// Id of the unsaved rule used for the dry run of a new learned rule.
  static const String candidateRuleId = 'learning.candidate';

  /// Database holding rules and ledger entries.
  final AppDatabase db;

  final RuleRepository _rules;
  final RuleService _service;
  final ImportedLedgerWriter _writer;

  /// Payee key and direction pairs the user said "No" to.
  final Set<(String, EntryDirection)> _declined = {};

  /// Classifies one imported entry as the user chose (user authority), then
  /// returns the question to ask, or null.
  Future<LearningQuestion?> classifyEntry(
    String entryId, {
    required TransactionKind kind,
    String? categoryId,
    String? merchant,
    String? incomeSourceId,
    String note = '',
  }) async {
    categoryId = _blankToNull(categoryId);
    merchant = _blankToNull(merchant);
    incomeSourceId = _blankToNull(incomeSourceId);
    await _writer.classifyImported(
      entryId,
      kind: kind,
      categoryId: categoryId,
      merchant: merchant,
      incomeSourceId: incomeSourceId,
      note: note,
      reviewed: true,
    );
    final stored = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(entryId))).getSingle();
    return _question(
      narration: stored.narration,
      direction: EntryDirection.values.byName(stored.direction),
      kind: kind,
      categoryId: categoryId,
      merchant: merchant,
      incomeSourceId: incomeSourceId,
    );
  }

  /// Unclassified, unreviewed imported entries grouped by (payee key,
  /// direction); largest total first.
  Future<UnknownPayees> unknownPayees() async {
    final groups = <(String, EntryDirection), _Group>{};
    var withoutPayee = 0;
    // Rows come by date, then id, so the last one seen is the latest.
    for (final row in await _openUnclassified()) {
      final key = normalizePayee(row.narration);
      if (key.isEmpty) {
        withoutPayee++;
        continue;
      }
      final direction = EntryDirection.values.byName(row.direction);
      final group = groups.putIfAbsent((key, direction), _Group.new);
      group.count++;
      group.total += Money(row.amountPaise);
      group.sampleNarration = row.narration;
    }
    final list = [
      for (final MapEntry(key: (key, direction), value: group)
          in groups.entries)
        UnknownPayee(
          payeeKey: key,
          direction: direction,
          count: group.count,
          total: group.total,
          sampleNarration: group.sampleNarration,
        ),
    ]..sort(_byDisplayOrder);
    return UnknownPayees(groups: list, withoutPayee: withoutPayee);
  }

  /// Classifies every entry still in the group (user authority, one
  /// transaction) and returns the question, or null.
  Future<GroupClassification> classifyGroup(
    String payeeKey,
    EntryDirection direction, {
    required TransactionKind kind,
    String? categoryId,
    String? merchant,
    String? incomeSourceId,
  }) async {
    categoryId = _blankToNull(categoryId);
    merchant = _blankToNull(merchant);
    incomeSourceId = _blankToNull(incomeSourceId);
    // An empty key would sweep up every open entry without a payee.
    if (payeeKey.trim().isEmpty) {
      throw ArgumentError('Payee key must not be blank.');
    }
    final classified = await db.transaction(() async {
      final rows = [
        for (final row in await _openUnclassified(direction: direction))
          if (normalizePayee(row.narration) == payeeKey) row,
      ];
      for (final row in rows) {
        await _writer.classifyImported(
          row.id,
          kind: kind,
          categoryId: categoryId,
          merchant: merchant,
          incomeSourceId: incomeSourceId,
          note: row.note,
          reviewed: true,
        );
      }
      return rows;
    });
    if (classified.isEmpty) return const GroupClassification(classified: 0);
    final question = await _question(
      narration: classified.first.narration,
      direction: direction,
      kind: kind,
      categoryId: categoryId,
      merchant: merchant,
      incomeSourceId: incomeSourceId,
    );
    return GroupClassification(
      classified: classified.length,
      question: question,
    );
  }

  /// "Yes": saves the learned rule (create or update) and applies it to the
  /// entries it now wins. Returns the number of entries changed.
  Future<int> accept(LearningQuestion question) async {
    final proposal = question.proposal;
    final existingId = question.existingRuleId;
    final Rule rule;
    if (existingId == null) {
      rule = await _rules.create(
        name: proposal.suggestedName,
        source: RuleSource.learned,
        conditions: proposal.conditions,
        actions: proposal.actions,
      );
    } else {
      final existing = await _rules.byId(existingId);
      if (existing == null) throw StateError('Rule $existingId not found.');
      rule = await _rules.update(
        existingId,
        name: existing.name,
        priority: existing.priority,
        conditions: existing.conditions,
        actions: proposal.actions,
      );
      // "Always do this" switches a disabled learned rule back on.
      if (!existing.enabled) await _rules.setEnabled(existingId, true);
    }
    try {
      return await _applyRule(rule.id);
    } on StateError {
      // The entries changed between preview and apply; try once more.
      return _applyRule(rule.id);
    }
  }

  /// "No": this payee key + direction is not asked about again for the
  /// lifetime of this service object.
  void decline(LearningQuestion question) {
    _declined.add((question.proposal.payeeKey, question.direction));
  }

  Future<int> _applyRule(String ruleId) async => _service.applyToUnreviewed(
    await _service.previewApplyToUnreviewed(onlyRuleId: ruleId),
  );

  /// Builds the question for one classification (card decision 3).
  Future<LearningQuestion?> _question({
    required String narration,
    required EntryDirection direction,
    required TransactionKind kind,
    required String? categoryId,
    required String? merchant,
    required String? incomeSourceId,
  }) async {
    final result = proposeRule(
      narration: narration,
      direction: direction,
      kind: kind,
      categoryId: _blankToNull(categoryId),
      merchant: _blankToNull(merchant),
      incomeSourceId: _blankToNull(incomeSourceId),
    );
    if (result is! RuleProposal) return null;
    if (_declined.contains((result.payeeKey, direction))) return null;
    // The user's own rule outranks anything learned.
    final manual = await _rules.byConditions(
      RuleSource.manual,
      result.conditions,
    );
    if (manual != null) return null;
    final learned = await _rules.byConditions(
      RuleSource.learned,
      result.conditions,
    );
    // A disabled learned rule with equal actions still asks: "Yes" turns it
    // back on.
    if (learned != null &&
        learned.enabled &&
        learned.actions == result.actions) {
      return null;
    }
    final candidate = Rule(
      id: learned?.id ?? candidateRuleId,
      name: result.suggestedName,
      source: RuleSource.learned,
      priority: 0,
      conditions: result.conditions,
      actions: result.actions,
    );
    final preview = await _service.previewApplyToUnreviewed(
      withRule: candidate,
      onlyRuleId: candidate.id,
    );
    return LearningQuestion(
      proposal: result,
      direction: direction,
      existingRuleId: learned?.id,
      wouldChange: preview.changes.length,
    );
  }

  /// Unclassified entries open to rules (TASK-047 decision 3), optionally of
  /// one [direction], ordered by date, then id.
  Future<List<LedgerRow>> _openUnclassified({EntryDirection? direction}) async {
    final e = db.ledgerEntries;
    final a = db.accounts;
    final b = db.importBatches;
    var filter =
        e.source.equals('import') &
        e.reviewed.equals(false) &
        e.linkGroupId.isNull() &
        e.kind.equals(TransactionKind.unclassified.name) &
        a.archived.equals(false) &
        b.status.equals('committed');
    if (direction != null) filter &= e.direction.equals(direction.name);
    final query =
        db.select(e).join([
            innerJoin(a, a.id.equalsExp(e.accountId)),
            innerJoin(b, b.id.equalsExp(e.importBatchId)),
          ])
          ..where(filter)
          ..orderBy([OrderingTerm.asc(e.date), OrderingTerm.asc(e.id)]);
    return [for (final r in await query.get()) r.readTable(e)];
  }
}

final class _Group {
  int count = 0;
  Money total = Money.zero;
  String sampleNarration = '';
}

String? _blankToNull(String? value) =>
    value == null || value.trim().isEmpty ? null : value;

int _byDisplayOrder(UnknownPayee a, UnknownPayee b) {
  final total = b.total.compareTo(a.total);
  if (total != 0) return total;
  final count = b.count.compareTo(a.count);
  if (count != 0) return count;
  final key = a.payeeKey.compareTo(b.payeeKey);
  if (key != 0) return key;
  return a.direction.index.compareTo(b.direction.index);
}
