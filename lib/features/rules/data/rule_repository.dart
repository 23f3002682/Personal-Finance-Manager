import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../personal/domain/models.dart';
import '../domain/payee.dart';
import '../domain/rule.dart';
import '../domain/rule_codec.dart';
// The engine's `RuleRow` would clash with Drift's generated `RuleRow`.
import '../domain/rule_engine.dart' show RuleContext, orderRules;

/// Computed use of one rule: how many ledger entries it classified and the
/// date of the latest one.
typedef RuleHits = ({int count, LocalDate lastDate});

/// Persistence boundary for [Rule]s of the default profile.
///
/// Writes are stricter than restore: a rule may only point at existing,
/// unarchived targets that suit its action. Rule text never appears in error
/// messages.
final class RuleRepository {
  /// Creates a [RuleRepository] backed by [db].
  RuleRepository(this.db, {required this.clock, required this.ids});

  final AppDatabase db;
  final Clock clock;
  final IdGenerator ids;

  /// Every rule of the default profile, enabled or not, ordered by source
  /// (manual, learned, builtin), then priority descending, conditions
  /// descending, id.
  Future<List<Rule>> all() async {
    final rows = await (db.select(
      db.rules,
    )..where((t) => t.ownerId.equals(defaultProfileId))).get();
    final rules = rows.map(_fromRow).toList()
      ..sort((a, b) {
        final source = _sourceRank(a.source).compareTo(_sourceRank(b.source));
        if (source != 0) return source;
        final priority = b.priority.compareTo(a.priority);
        if (priority != 0) return priority;
        final count = b.conditions.length.compareTo(a.conditions.length);
        if (count != 0) return count;
        return a.id.compareTo(b.id);
      });
    return rules;
  }

  /// Enabled rules in engine order (`orderRules(await all())`).
  Future<List<Rule>> enabledInOrder() async => orderRules(await all());

  /// Returns the rule with [id], or `null` if it does not exist.
  Future<Rule?> byId(String id) async {
    final row = await (db.select(
      db.rules,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  /// The rule of [source] whose condition set equals [conditions] (same
  /// `conditionKey`), or `null`.
  Future<Rule?> byConditions(
    RuleSource source,
    List<RuleCondition> conditions,
  ) async {
    validateRuleConditions(conditions);
    final key = _keyOf(conditions);
    final row =
        await (db.select(db.rules)..where(
              (t) =>
                  t.ownerId.equals(defaultProfileId) &
                  t.source.equals(source.name) &
                  t.conditionKey.equals(key),
            ))
            .getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  /// Creates a manual or learned rule. Built-in rules are seeded elsewhere.
  Future<Rule> create({
    required String name,
    required RuleSource source,
    int priority = 0,
    required List<RuleCondition> conditions,
    required RuleActions actions,
  }) => db.transaction(() async {
    if (source == RuleSource.builtin) {
      throw ArgumentError('Built-in rules cannot be created here.');
    }
    final rule = Rule(
      id: ids.newId(),
      name: name,
      source: source,
      priority: priority,
      conditions: conditions,
      actions: actions,
    );
    await _checkRule(rule);
    final now = clock.nowUtc().toIso8601String();
    await _guardUnique(
      () => db
          .into(db.rules)
          .insert(
            RulesCompanion.insert(
              id: rule.id,
              name: rule.name,
              source: rule.source.name,
              priority: Value(rule.priority),
              enabled: const Value(true),
              conditionsJson: jsonEncode(encodeConditions(rule.conditions)),
              actionsJson: jsonEncode(encodeActions(rule.actions)),
              conditionKey: rule.conditionKey,
              createdAt: now,
              updatedAt: now,
            ),
          ),
    );
    return rule;
  });

  /// Replaces name, priority, conditions and actions of a manual or learned
  /// rule. Source, id, enabled and created_at stay.
  Future<Rule> update(
    String id, {
    required String name,
    required int priority,
    required List<RuleCondition> conditions,
    required RuleActions actions,
  }) => db.transaction(() async {
    final old = await _requireRow(id);
    _refuseBuiltin(old);
    final rule = Rule(
      id: id,
      name: name,
      source: RuleSource.values.byName(old.source),
      priority: priority,
      enabled: old.enabled,
      conditions: conditions,
      actions: actions,
    );
    await _checkRule(rule);
    await _guardUnique(
      () => (db.update(db.rules)..where((t) => t.id.equals(id))).write(
        RulesCompanion(
          name: Value(rule.name),
          priority: Value(rule.priority),
          conditionsJson: Value(jsonEncode(encodeConditions(rule.conditions))),
          actionsJson: Value(jsonEncode(encodeActions(rule.actions))),
          conditionKey: Value(rule.conditionKey),
          updatedAt: Value(clock.nowUtc().toIso8601String()),
        ),
      ),
    );
    return rule;
  });

  /// Enables or disables a rule of any source, including built-in ones.
  Future<void> setEnabled(String id, bool enabled) => db.transaction(() async {
    await _requireRow(id);
    await (db.update(db.rules)..where((t) => t.id.equals(id))).write(
      RulesCompanion(
        enabled: Value(enabled),
        updatedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
  });

  /// Deletes a manual or learned rule. Ledger entries keep their
  /// classification; their `rule_id` becomes NULL through the foreign key.
  Future<void> delete(String id) => db.transaction(() async {
    final old = await _requireRow(id);
    _refuseBuiltin(old);
    await (db.delete(db.rules)..where((t) => t.id.equals(id))).go();
  });

  /// Computed hit counts: rule id to (count, last entry date), from
  /// `ledger_entries.rule_id`. Rules with no hits are absent.
  Future<Map<String, RuleHits>> hits() async {
    final ledger = db.ledgerEntries;
    final count = ledger.id.count();
    final last = ledger.date.max();
    final rows =
        await (db.selectOnly(ledger)
              ..addColumns([ledger.ruleId, count, last])
              ..where(
                ledger.ruleId.isNotNull() &
                    ledger.ownerId.equals(defaultProfileId),
              )
              ..groupBy([ledger.ruleId]))
            .get();
    return {
      for (final row in rows)
        row.read(ledger.ruleId)!: (
          count: row.read(count)!,
          lastDate: LocalDate.parse(row.read(last)!),
        ),
    };
  }

  /// The engine's lookup tables for the default profile, archived rows
  /// included.
  Future<RuleContext> ruleContext() async {
    final categories = await (db.select(
      db.categories,
    )..where((t) => t.ownerId.equals(defaultProfileId))).get();
    final sources = await (db.select(
      db.incomeSources,
    )..where((t) => t.ownerId.equals(defaultProfileId))).get();
    final accounts = await (db.select(
      db.accounts,
    )..where((t) => t.ownerId.equals(defaultProfileId))).get();
    return RuleContext(
      categories: {
        for (final row in categories)
          row.id: (type: row.type, archived: row.archived),
      },
      incomeSourceArchived: {for (final row in sources) row.id: row.archived},
      accounts: {
        for (final row in accounts)
          row.id: (
            type: AccountType.values.byName(row.type),
            archived: row.archived,
          ),
      },
    );
  }

  Future<RuleRow> _requireRow(String id) async {
    final row = await (db.select(
      db.rules,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw StateError('Rule $id not found.');
    return row;
  }

  void _refuseBuiltin(RuleRow row) {
    if (row.source == RuleSource.builtin.name) {
      throw StateError('Built-in rules cannot be edited or deleted.');
    }
  }

  /// Refuses rules that could never match or that point at unusable targets.
  Future<void> _checkRule(Rule rule) async {
    for (final condition in rule.conditions) {
      if (condition is PayeeEquals && normalizePayee(condition.text).isEmpty) {
        throw ArgumentError(
          'A payee condition must have a non-empty normalised payee.',
        );
      }
    }
    final actions = rule.actions;
    final categoryId = actions.categoryId;
    if (categoryId != null) {
      final wanted = switch (actions.kind) {
        TransactionKind.expense => 'expense',
        TransactionKind.income => 'income',
        _ => throw ArgumentError('A category needs an expense or income kind.'),
      };
      final category = await (db.select(
        db.categories,
      )..where((t) => t.id.equals(categoryId))).getSingleOrNull();
      if (category == null) {
        throw ArgumentError('Category $categoryId does not exist.');
      }
      if (category.archived) {
        throw ArgumentError('Category $categoryId is archived.');
      }
      if (category.type != wanted) {
        throw ArgumentError('Category $categoryId does not suit the kind.');
      }
    }
    final incomeSourceId = actions.incomeSourceId;
    if (incomeSourceId != null) {
      final source = await (db.select(
        db.incomeSources,
      )..where((t) => t.id.equals(incomeSourceId))).getSingleOrNull();
      if (source == null) {
        throw ArgumentError('Income source $incomeSourceId does not exist.');
      }
      if (source.archived) {
        throw ArgumentError('Income source $incomeSourceId is archived.');
      }
    }
    final counterId = actions.movementHint?.counterAccountId;
    if (counterId != null) {
      final account = await (db.select(
        db.accounts,
      )..where((t) => t.id.equals(counterId))).getSingleOrNull();
      if (account == null) {
        throw ArgumentError('Account $counterId does not exist.');
      }
      if (account.archived) {
        throw ArgumentError('Account $counterId is archived.');
      }
    }
  }

  Rule _fromRow(RuleRow row) {
    try {
      return Rule(
        id: row.id,
        name: row.name,
        source: RuleSource.values.byName(row.source),
        priority: row.priority,
        enabled: row.enabled,
        conditions: decodeConditions(_object(row.conditionsJson)),
        actions: decodeActions(_object(row.actionsJson)),
      );
    } on Object {
      throw StateError('Rule ${row.id} is unreadable.');
    }
  }
}

Map<String, Object?> _object(String json) =>
    (jsonDecode(json) as Map).cast<String, Object?>();

int _sourceRank(RuleSource source) => switch (source) {
  RuleSource.manual => 0,
  RuleSource.learned => 1,
  RuleSource.builtin => 2,
};

/// The condition key of [conditions], as a `Rule` computes it.
String _keyOf(List<RuleCondition> conditions) => Rule(
  id: 'key',
  name: 'key',
  source: RuleSource.manual,
  conditions: conditions,
  actions: RuleActions(merchant: 'key'),
).conditionKey;

Future<T> _guardUnique<T>(Future<T> Function() write) async {
  try {
    return await write();
  } on SqliteException catch (e) {
    if (_isUniqueViolation(e)) {
      throw StateError('A rule with these conditions already exists.');
    }
    rethrow;
  }
}

bool _isUniqueViolation(SqliteException e) =>
    e.extendedResultCode == 2067 ||
    (e.resultCode == 19 && e.message.contains('UNIQUE'));
