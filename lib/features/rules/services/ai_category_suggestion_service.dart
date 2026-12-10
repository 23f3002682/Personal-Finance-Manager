import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/money/money.dart';
import '../../ai/domain/ai_client.dart';
import '../../personal/domain/models.dart';
import '../data/rule_repository.dart';
import '../domain/category_suggestion.dart';
import '../domain/learning.dart';
import '../domain/payee.dart';
import '../domain/rule.dart';
import 'learning_service.dart';

/// A committed import the debug screen can ask about.
final class SuggestionBatch {
  /// Creates a batch summary; never carries the file name.
  const SuggestionBatch({
    required this.id,
    required this.accountName,
    required this.periodStart,
    required this.periodEnd,
    required this.committedAt,
  });

  /// The import batch id.
  final String id;

  /// Name of the batch's account.
  final String accountName;

  /// 'YYYY-MM-DD' as stored, or null.
  final String? periodStart;

  /// 'YYYY-MM-DD' as stored, or null.
  final String? periodEnd;

  /// UTC ISO text as stored.
  final String committedAt;
}

/// G-01: one batched AI category suggestion per import; the user confirms each (D-049).
final class AiCategorySuggestionService {
  /// Creates the service backed by [db]; builds its learning service and
  /// rule repository.
  AiCategorySuggestionService(
    this.db, {
    required Clock clock,
    required IdGenerator ids,
  }) : _learning = LearningService(db, clock: clock, ids: ids),
       _rules = RuleRepository(db, clock: clock, ids: ids);

  /// Database holding imports, entries, categories and rules.
  final AppDatabase db;

  final LearningService _learning;
  final RuleRepository _rules;

  static const int _maxBatches = 20;

  /// Committed, not undone imports, newest `committed_at` first, then id ascending; at most 20.
  Future<List<SuggestionBatch>> recentBatches() async {
    final b = db.importBatches;
    final a = db.accounts;
    // Only these columns are read: the import file name may hold account numbers.
    final query =
        db.selectOnly(b).join([innerJoin(a, a.id.equalsExp(b.accountId))])
          ..addColumns([
            b.id,
            a.name,
            b.periodStart,
            b.periodEnd,
            b.committedAt,
          ])
          ..where(b.status.equals('committed') & b.undoneAt.isNull())
          ..orderBy([OrderingTerm.desc(b.committedAt), OrderingTerm.asc(b.id)])
          ..limit(_maxBatches);
    return [
      for (final row in await query.get())
        SuggestionBatch(
          id: row.read(b.id)!,
          accountName: row.read(a.name)!,
          periodStart: row.read(b.periodStart),
          periodEnd: row.read(b.periodEnd),
          committedAt: row.read(b.committedAt)!,
        ),
    ];
  }

  /// Reads the batch's open unknown debit payees and the expense categories
  /// and builds the request (TASK-064). Pure read; never calls AI.
  Future<CategorySuggestionRequest?> prepare(String importBatchId) async {
    final batch = await (db.select(
      db.importBatches,
    )..where((t) => t.id.equals(importBatchId))).getSingleOrNull();
    if (batch == null) throw StateError('Import not found.');
    if (batch.status != 'committed' || batch.undoneAt != null) {
      throw StateError('Import is not committed.');
    }
    final account = await (db.select(
      db.accounts,
    )..where((t) => t.id.equals(batch.accountId))).getSingle();
    final cardSpend = account.type == AccountType.creditCard.name;

    final groups = <String, _Group>{};
    for (final row in await _openDebits(importBatchId)) {
      final key = normalizePayee(row.narration);
      if (key.isEmpty) continue;
      final group = groups.putIfAbsent(key, _Group.new);
      group.count++;
      group.total += Money(row.amountPaise);
    }
    final ordered = groups.entries.toList()..sort(_byTotalCountKey);
    final candidates = [
      for (final entry in ordered)
        SuggestionCandidate(payeeKey: entry.key, cardSpend: cardSpend),
    ];

    final c = db.categories;
    final categoryRows =
        await (db.select(c)
              ..where(
                (t) =>
                    t.type.equals(CategoryType.expense.name) &
                    t.archived.equals(false),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    final categories = [
      for (final row in categoryRows)
        SuggestionCategory(id: row.id, name: row.name),
    ];
    return buildCategorySuggestionRequest(candidates, categories);
  }

  /// Sends [request] with [client] (one call) and validates the answer.
  /// [AiException] passes through unchanged; nothing is stored.
  Future<CategorySuggestionResult> send(
    CategorySuggestionRequest request,
    AiClient client,
  ) async {
    final answer = await client.generateJson(
      prompt: request.prompt,
      payload: request.payload,
    );
    return validateCategorySuggestions(answer, request);
  }

  /// User confirmed [suggestion]: saves or updates the learned rule and
  /// applies it. Returns the number of entries changed.
  Future<int> accept(CategorySuggestion suggestion) async {
    final conditions = <RuleCondition>[
      PayeeEquals(suggestion.payeeKey),
      DirectionIs(EntryDirection.debit),
    ];
    final actions = RuleActions(
      kind: TransactionKind.expense,
      categoryId: suggestion.categoryId,
    );
    // CD-5: the rule checks and the writes see one consistent database state.
    return db.transaction(() async {
      final manual = await _rules.byConditions(RuleSource.manual, conditions);
      if (manual != null) {
        throw StateError('A rule of your own already covers this payee.');
      }
      final learned = await _rules.byConditions(RuleSource.learned, conditions);
      return _learning.accept(
        LearningQuestion(
          proposal: RuleProposal(
            payeeKey: suggestion.payeeKey,
            conditions: conditions,
            actions: actions,
            suggestedName: suggestion.payeeKey,
          ),
          direction: EntryDirection.debit,
          existingRuleId: learned?.id,
          wouldChange: 0,
        ),
      );
    });
  }

  /// Id → name of non-archived expense categories (for showing suggestions).
  Future<Map<String, String>> expenseCategoryNames() async {
    final rows =
        await (db.select(db.categories)
              ..where(
                (t) =>
                    t.type.equals(CategoryType.expense.name) &
                    t.archived.equals(false),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return {for (final row in rows) row.id: row.name};
  }

  /// Open unclassified debit entries of one batch (the openness of
  /// `LearningService._openUnclassified`, plus batch and debit), by id.
  Future<List<LedgerRow>> _openDebits(String importBatchId) async {
    final e = db.ledgerEntries;
    final a = db.accounts;
    final query = db.select(e).join([innerJoin(a, a.id.equalsExp(e.accountId))])
      ..where(
        e.importBatchId.equals(importBatchId) &
            e.source.equals('import') &
            e.reviewed.equals(false) &
            e.linkGroupId.isNull() &
            e.kind.equals(TransactionKind.unclassified.name) &
            e.direction.equals(EntryDirection.debit.name) &
            a.archived.equals(false),
      )
      ..orderBy([OrderingTerm.asc(e.id)]);
    return [for (final r in await query.get()) r.readTable(e)];
  }
}

final class _Group {
  int count = 0;
  Money total = Money.zero;
}

int _byTotalCountKey(MapEntry<String, _Group> a, MapEntry<String, _Group> b) {
  final total = b.value.total.compareTo(a.value.total);
  if (total != 0) return total;
  final count = b.value.count.compareTo(a.value.count);
  if (count != 0) return count;
  return a.key.compareTo(b.key);
}
