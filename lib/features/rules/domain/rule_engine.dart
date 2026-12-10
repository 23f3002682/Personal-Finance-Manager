import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'payee.dart';
import 'rule.dart';

/// One statement/draft row evaluated against classification rules.
final class RuleRow {
  const RuleRow({
    required this.date,
    required this.amount,
    required this.direction,
    required this.accountId,
    required this.accountType,
    required this.narration,
  });

  final LocalDate date;
  final Money amount;
  final EntryDirection direction;
  final String accountId;
  final AccountType accountType;
  final String narration;
}

/// Active categories, income sources, and accounts used to validate rule actions.
final class RuleContext {
  const RuleContext({
    this.categories = const {},
    this.incomeSourceArchived = const {},
    this.accounts = const {},
  });

  final Map<String, ({String type, bool archived})> categories;
  final Map<String, bool> incomeSourceArchived;
  final Map<String, ({AccountType type, bool archived})> accounts;
}

/// Deterministic outcome of evaluating ordered rules against one [RuleRow].
final class RuleOutcome {
  const RuleOutcome({
    this.ruleId,
    this.kind,
    this.categoryId,
    this.merchant,
    this.incomeSourceId,
    this.movementHint,
    this.inapplicableRuleIds = const [],
  });

  final String? ruleId;
  final TransactionKind? kind;
  final String? categoryId;
  final String? merchant;
  final String? incomeSourceId;
  final MovementHint? movementHint;
  final List<String> inapplicableRuleIds;
}

/// Returns enabled [rules] sorted in total precedence order.
List<Rule> orderRules(Iterable<Rule> rules) {
  final enabled = rules.where((rule) => rule.enabled).toList();
  enabled.sort((a, b) {
    final source = _sourceRank(a.source).compareTo(_sourceRank(b.source));
    if (source != 0) return source;
    final priority = b.priority.compareTo(a.priority);
    if (priority != 0) return priority;
    final conditionCount = b.conditions.length.compareTo(a.conditions.length);
    if (conditionCount != 0) return conditionCount;
    final id = a.id.compareTo(b.id);
    if (id != 0) return id;
    return a.conditionKey.compareTo(b.conditionKey);
  });
  return enabled;
}

/// Evaluates [orderedRules] against [row] and returns the first valid match.
RuleOutcome applyRules(
  List<Rule> orderedRules,
  RuleRow row,
  RuleContext context,
) {
  final foldedNarration = foldText(row.narration);
  String? normalizedPayee;
  String getNormalizedPayee() =>
      normalizedPayee ??= normalizePayee(row.narration);

  final inapplicable = <String>[];
  for (final rule in orderedRules) {
    if (!rule.enabled) continue;
    if (!_matchesAll(
      rule.conditions,
      row,
      foldedNarration,
      getNormalizedPayee,
    )) {
      continue;
    }
    if (!_isValidForRow(rule.actions, row, context)) {
      inapplicable.add(rule.id);
      continue;
    }
    return RuleOutcome(
      ruleId: rule.id,
      kind: rule.actions.kind,
      categoryId: rule.actions.categoryId,
      merchant: rule.actions.merchant,
      incomeSourceId: rule.actions.incomeSourceId,
      movementHint: rule.actions.movementHint,
      inapplicableRuleIds: List<String>.unmodifiable(inapplicable),
    );
  }
  return RuleOutcome(
    inapplicableRuleIds: List<String>.unmodifiable(inapplicable),
  );
}

int _sourceRank(RuleSource source) => switch (source) {
  RuleSource.manual => 0,
  RuleSource.learned => 1,
  RuleSource.builtin => 2,
};

bool _matchesAll(
  List<RuleCondition> conditions,
  RuleRow row,
  String foldedNarration,
  String Function() getNormalizedPayee,
) {
  for (final condition in conditions) {
    if (!_matchesCondition(
      condition,
      row,
      foldedNarration,
      getNormalizedPayee,
    )) {
      return false;
    }
  }
  return true;
}

bool _matchesCondition(
  RuleCondition condition,
  RuleRow row,
  String foldedNarration,
  String Function() getNormalizedPayee,
) => switch (condition) {
  PayeeEquals(:final text) => () {
    final rowPayee = getNormalizedPayee();
    return rowPayee.isNotEmpty && rowPayee == normalizePayee(text);
  }(),
  NarrationContains(:final text) =>
    foldedNarration.isNotEmpty && foldedNarration.contains(foldText(text)),
  NarrationStartsWith(:final text) =>
    foldedNarration.isNotEmpty && foldedNarration.startsWith(foldText(text)),
  NarrationHasWords(:final words) => () {
    if (foldedNarration.isEmpty) return false;
    for (final word in words) {
      if (!_containsWholeWord(foldedNarration, foldText(word))) return false;
    }
    return true;
  }(),
  AccountIn(:final accountIds) => accountIds.contains(row.accountId),
  DirectionIs(:final direction) => direction == row.direction,
  AmountBetween(:final min, :final max) =>
    (min == null || row.amount >= min) && (max == null || row.amount <= max),
  DayOfMonthBetween(:final from, :final to) => () {
    final day = row.date.day;
    return from <= to ? (day >= from && day <= to) : (day >= from || day <= to);
  }(),
};

bool _containsWholeWord(String haystack, String word) {
  var startIndex = 0;
  while (true) {
    final index = haystack.indexOf(word, startIndex);
    if (index == -1) return false;
    final leftOk = index == 0 || !_isAsciiAlnum(haystack.codeUnitAt(index - 1));
    final end = index + word.length;
    final rightOk =
        end == haystack.length || !_isAsciiAlnum(haystack.codeUnitAt(end));
    if (leftOk && rightOk) return true;
    startIndex = index + 1;
  }
}

bool _isAsciiAlnum(int codeUnit) =>
    (codeUnit >= 0x30 && codeUnit <= 0x39) ||
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A);

bool _isValidForRow(RuleActions actions, RuleRow row, RuleContext context) {
  switch (actions.kind) {
    case TransactionKind.expense:
      if (row.direction != EntryDirection.debit) return false;
    case TransactionKind.income:
      if (row.direction != EntryDirection.credit) return false;
    case TransactionKind.investment:
      if (row.direction != EntryDirection.debit ||
          !_isLiquidAssetAccount(row.accountType)) {
        return false;
      }
    case null:
      break;
    default:
      return false;
  }

  final categoryId = actions.categoryId;
  if (categoryId != null) {
    final category = context.categories[categoryId];
    if (category == null || category.archived) return false;
    if (actions.kind == TransactionKind.expense) {
      if (category.type != 'expense') return false;
    } else if (actions.kind == TransactionKind.income) {
      if (category.type != 'income') return false;
    } else {
      return false;
    }
  }

  final incomeSourceId = actions.incomeSourceId;
  if (incomeSourceId != null) {
    final archived = context.incomeSourceArchived[incomeSourceId];
    if (archived == null || archived) return false;
  }

  final hint = actions.movementHint;
  if (hint != null) {
    switch (hint.kind) {
      case TransactionKind.cardPayment:
        final validBankDebit =
            row.direction == EntryDirection.debit &&
            _isLiquidAssetAccount(row.accountType);
        final validCardCredit =
            row.direction == EntryDirection.credit &&
            row.accountType == AccountType.creditCard;
        if (!validBankDebit && !validCardCredit) return false;
      case TransactionKind.transfer:
        if (row.accountType == AccountType.creditCard) return false;
      default:
        return false;
    }
    final counterId = hint.counterAccountId;
    if (counterId != null) {
      if (counterId == row.accountId) return false;
      final counter = context.accounts[counterId];
      if (counter == null || counter.archived) return false;
    }
  }

  return true;
}

bool _isLiquidAssetAccount(AccountType type) =>
    type == AccountType.bank ||
    type == AccountType.cash ||
    type == AccountType.wallet;
