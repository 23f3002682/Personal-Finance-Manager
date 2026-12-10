import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
// Drift's generated `RuleRow` (rules table) would clash with the engine's.
import '../../../core/database/app_database.dart' hide RuleRow;
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/data/imported_ledger_writer.dart';
import '../../personal/data/ledger_validator.dart' show normalizeMerchant;
import '../../personal/domain/models.dart';
import '../data/rule_repository.dart';
import '../domain/rule.dart';
import '../domain/rule_engine.dart' show RuleRow, applyRules, orderRules;

/// One entry whose classification a rule would change.
final class RuleChange {
  /// Creates a change of [entryId] to the result of [ruleId].
  const RuleChange({
    required this.entryId,
    required this.ruleId,
    required this.fromKind,
    required this.toKind,
    this.fromCategoryId,
    this.toCategoryId,
    this.fromMerchant,
    this.toMerchant,
    this.fromIncomeSourceId,
    this.toIncomeSourceId,
  });

  final String entryId;
  final String ruleId;
  final TransactionKind fromKind, toKind;
  final String? fromCategoryId, toCategoryId;
  final String? fromMerchant, toMerchant;
  final String? fromIncomeSourceId, toIncomeSourceId;

  @override
  bool operator ==(Object other) =>
      other is RuleChange &&
      other.entryId == entryId &&
      other.ruleId == ruleId &&
      other.fromKind == fromKind &&
      other.toKind == toKind &&
      other.fromCategoryId == fromCategoryId &&
      other.toCategoryId == toCategoryId &&
      other.fromMerchant == fromMerchant &&
      other.toMerchant == toMerchant &&
      other.fromIncomeSourceId == fromIncomeSourceId &&
      other.toIncomeSourceId == toIncomeSourceId;

  @override
  int get hashCode => Object.hash(
    entryId,
    ruleId,
    fromKind,
    toKind,
    fromCategoryId,
    toCategoryId,
    fromMerchant,
    toMerchant,
    fromIncomeSourceId,
    toIncomeSourceId,
  );
}

/// Dry run of "apply rules to unreviewed entries".
final class RuleApplyPreview {
  /// Creates a preview; [changes] must already be in entry date, id order.
  RuleApplyPreview({
    required List<RuleChange> changes,
    required this.movementHints,
    required this.blocked,
    this.onlyRuleId,
    this.usedUnsavedRule = false,
  }) : changes = List<RuleChange>.unmodifiable(changes);

  /// Entries that would change, ordered by entry date, then entry id.
  final List<RuleChange> changes;

  /// Open entries whose winning rule only hints a movement.
  final int movementHints;

  /// Open entries left alone because of linked returns.
  final int blocked;

  /// The rule filter this preview was made with.
  final String? onlyRuleId;

  /// True when made with an unsaved rule; such a preview cannot be applied.
  final bool usedUnsavedRule;
}

/// Previews and applies rules to unreviewed imported entries (D-048).
final class RuleService {
  /// Creates a service backed by [db]; builds its repository and writer.
  RuleService(this.db, {required Clock clock, required IdGenerator ids})
    : _rules = RuleRepository(db, clock: clock, ids: ids),
      _writer = ImportedLedgerWriter(db, clock: clock, ids: ids);

  /// Database holding rules and ledger entries.
  final AppDatabase db;

  final RuleRepository _rules;
  final ImportedLedgerWriter _writer;

  /// [withRule]: an unsaved rule added to the enabled rules for this preview
  /// only (replacing a stored rule with the same id), used by the learning
  /// question. [onlyRuleId]: keep only changes whose target ruleId is this
  /// id; the counts then cover only open entries whose winning rule is this
  /// id.
  Future<RuleApplyPreview> previewApplyToUnreviewed({
    Rule? withRule,
    String? onlyRuleId,
  }) async {
    var rules = await _rules.enabledInOrder();
    if (withRule != null) {
      rules = orderRules([
        ...rules.where((r) => r.id != withRule.id),
        withRule,
      ]);
    }
    return _compute(
      rules,
      onlyRuleId: onlyRuleId,
      usedUnsavedRule: withRule != null,
    );
  }

  /// Recomputes the preview inside one transaction; throws
  /// `StateError('Entries changed since the preview; preview again.')` and
  /// writes nothing when the recomputed changes differ from
  /// [RuleApplyPreview.changes]. Returns the number of entries written.
  Future<int> applyToUnreviewed(RuleApplyPreview preview) {
    if (preview.usedUnsavedRule) {
      throw ArgumentError('Save the rule before applying it.');
    }
    return db.transaction(() async {
      final fresh = await _compute(
        await _rules.enabledInOrder(),
        onlyRuleId: preview.onlyRuleId,
        usedUnsavedRule: false,
      );
      if (!_sameChanges(fresh.changes, preview.changes)) {
        throw StateError('Entries changed since the preview; preview again.');
      }
      for (final change in fresh.changes) {
        await _writer.applyRuleClassification(
          change.entryId,
          ruleId: change.ruleId,
          kind: change.toKind,
          categoryId: change.toCategoryId,
          merchant: change.toMerchant,
          incomeSourceId: change.toIncomeSourceId,
        );
      }
      return fresh.changes.length;
    });
  }

  Future<RuleApplyPreview> _compute(
    List<Rule> ordered, {
    required String? onlyRuleId,
    required bool usedUnsavedRule,
  }) async {
    final context = await _rules.ruleContext();
    final withReturns = await _entriesWithReturns();
    final changes = <RuleChange>[];
    var movementHints = 0;
    var blocked = 0;
    for (final (row, accountType) in await _openEntries()) {
      final outcome = applyRules(
        ordered,
        RuleRow(
          date: LocalDate.parse(row.date),
          amount: Money(row.amountPaise),
          direction: EntryDirection.values.byName(row.direction),
          accountId: row.accountId,
          accountType: accountType,
          narration: row.narration,
        ),
        context,
      );
      final ruleId = outcome.ruleId;
      if (ruleId == null) continue;
      if (onlyRuleId != null && ruleId != onlyRuleId) continue;
      if (outcome.movementHint != null) {
        movementHints++;
        continue;
      }
      final fromKind = TransactionKind.values.byName(row.kind);
      final toKind = outcome.kind ?? TransactionKind.unclassified;
      final toMerchant = normalizeMerchant(outcome.merchant) ?? row.merchant;
      if (fromKind == toKind &&
          row.categoryId == outcome.categoryId &&
          row.merchant == toMerchant &&
          row.incomeSourceId == outcome.incomeSourceId &&
          row.ruleId == ruleId) {
        continue;
      }
      if (toKind != TransactionKind.expense && withReturns.contains(row.id)) {
        blocked++;
        continue;
      }
      changes.add(
        RuleChange(
          entryId: row.id,
          ruleId: ruleId,
          fromKind: fromKind,
          toKind: toKind,
          fromCategoryId: row.categoryId,
          toCategoryId: outcome.categoryId,
          fromMerchant: row.merchant,
          toMerchant: toMerchant,
          fromIncomeSourceId: row.incomeSourceId,
          toIncomeSourceId: outcome.incomeSourceId,
        ),
      );
    }
    return RuleApplyPreview(
      changes: changes,
      movementHints: movementHints,
      blocked: blocked,
      onlyRuleId: onlyRuleId,
      usedUnsavedRule: usedUnsavedRule,
    );
  }

  /// Entries open to rules (TASK-047 decision 3) with their account type,
  /// ordered by date, then id. The set matches `_isOpenToRules`: no entry
  /// linked to an investment transaction (TASK-086, D-062 b).
  Future<List<(LedgerRow, AccountType)>> _openEntries() async {
    final e = db.ledgerEntries;
    final a = db.accounts;
    final b = db.importBatches;
    final t = db.investmentTxns;
    final linked = db.selectOnly(t)
      ..addColumns([t.id])
      ..where(t.ledgerEntryId.equalsExp(e.id));
    final query =
        db.select(e).join([
            innerJoin(a, a.id.equalsExp(e.accountId)),
            innerJoin(b, b.id.equalsExp(e.importBatchId)),
          ])
          ..where(
            e.source.equals('import') &
                e.reviewed.equals(false) &
                e.linkGroupId.isNull() &
                (e.kind.equals(TransactionKind.unclassified.name) |
                    e.ruleId.isNotNull()) &
                a.archived.equals(false) &
                b.status.equals('committed') &
                notExistsQuery(linked),
          )
          ..orderBy([OrderingTerm.asc(e.date), OrderingTerm.asc(e.id)]);
    final rows = await query.get();
    return [
      for (final r in rows)
        (r.readTable(e), AccountType.values.byName(r.readTable(a).type)),
    ];
  }

  /// Ids of entries that a refund or reimbursement points at.
  Future<Set<String>> _entriesWithReturns() async {
    final e = db.ledgerEntries;
    final rows =
        await (db.selectOnly(e, distinct: true)
              ..addColumns([e.originalTransactionId])
              ..where(e.originalTransactionId.isNotNull()))
            .get();
    return {for (final r in rows) r.read(e.originalTransactionId)!};
  }
}

bool _sameChanges(List<RuleChange> a, List<RuleChange> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
