import '../../personal/domain/models.dart';
import '../../rules/data/rule_repository.dart';
import '../../rules/domain/rule_engine.dart' show RuleRow, applyRules;
import '../domain/import_draft.dart';
import '../domain/statement_models.dart';

/// A winning rule's transfer or card-payment hint for one row. Shown on the
/// review screen; never preselected.
final class RuleHint {
  /// Creates a hint from rule [ruleId] for a movement of [kind].
  const RuleHint(this.ruleId, this.kind, this.counterAccountId);

  /// The rule that gave the hint.
  final String ruleId;

  /// `transfer` or `cardPayment`.
  final TransactionKind kind;

  /// The suggested other account, or `null` when the rule names none.
  final String? counterAccountId;
}

/// Rule outcomes for a batch's effective [rows] on account [accountId]:
/// default decisions (rules without a movement hint), movement hints, and the
/// names of every rule they or the current [decisions] name.
///
/// A row without a date, amount or direction, or any row when [accountType]
/// is `null` (no dated rows), gets no outcome.
Future<
  ({
    Map<int, RowDecision> defaults,
    Map<int, RuleHint> hints,
    Map<String, String> names,
  })
>
suggestRuleOutcomes(
  RuleRepository rules, {
  required List<ParsedRow> rows,
  required String accountId,
  required AccountType? accountType,
  required Map<int, RowDecision> decisions,
}) async {
  final orderedRules = await rules.enabledInOrder();
  final context = await rules.ruleContext();
  final ruleDefaults = <int, RowDecision>{};
  final ruleHints = <int, RuleHint>{};
  for (final row in rows) {
    final date = row.date, amount = row.amount, direction = row.direction;
    if (accountType == null ||
        date == null ||
        amount == null ||
        direction == null) {
      continue;
    }
    final outcome = applyRules(
      orderedRules,
      RuleRow(
        date: date,
        amount: amount,
        direction: direction,
        accountId: accountId,
        accountType: accountType,
        // Corrections never change the narration, so this is the evidence's.
        narration: row.narration,
      ),
      context,
    );
    final ruleId = outcome.ruleId;
    if (ruleId == null) continue;
    final hint = outcome.movementHint;
    if (hint != null) {
      ruleHints[row.ordinal] = RuleHint(
        ruleId,
        hint.kind,
        hint.counterAccountId,
      );
    } else {
      ruleDefaults[row.ordinal] = RowDecision(
        action: RowAction.create,
        kind: outcome.kind ?? TransactionKind.unclassified,
        categoryId: outcome.categoryId,
        merchant: outcome.merchant,
        incomeSourceId: outcome.incomeSourceId,
        ruleId: ruleId,
      );
    }
  }
  final namedIds = <String>{
    for (final d in ruleDefaults.values) d.ruleId!,
    for (final h in ruleHints.values) h.ruleId,
    for (final d in decisions.values)
      if (d.ruleId != null) d.ruleId!,
  };
  final ruleNames = <String, String>{
    for (final rule in await rules.all())
      if (namedIds.contains(rule.id)) rule.id: rule.name,
  };
  return (defaults: ruleDefaults, hints: ruleHints, names: ruleNames);
}
