import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'payee.dart';

/// Origin of a classification rule, in precedence order (`manual` > `learned` > `builtin`).
enum RuleSource { manual, learned, builtin }

/// A single literal condition that must hold for a [Rule] to match.
sealed class RuleCondition {
  const RuleCondition();
}

/// Matches when `normalizePayee(narration)` equals `normalizePayee(text)` (and is non-empty).
final class PayeeEquals extends RuleCondition {
  PayeeEquals(this.text) {
    _validateConditionText(text);
  }

  final String text;

  @override
  bool operator ==(Object other) => other is PayeeEquals && other.text == text;

  @override
  int get hashCode => Object.hash(PayeeEquals, text);
}

/// Matches when the folded narration contains the folded [text].
final class NarrationContains extends RuleCondition {
  NarrationContains(this.text) {
    _validateConditionText(text);
  }

  final String text;

  @override
  bool operator ==(Object other) =>
      other is NarrationContains && other.text == text;

  @override
  int get hashCode => Object.hash(NarrationContains, text);
}

/// Matches when the folded narration starts with the folded [text].
final class NarrationStartsWith extends RuleCondition {
  NarrationStartsWith(this.text) {
    _validateConditionText(text);
  }

  final String text;

  @override
  bool operator ==(Object other) =>
      other is NarrationStartsWith && other.text == text;

  @override
  int get hashCode => Object.hash(NarrationStartsWith, text);
}

/// Matches when every folded word in [words] appears in the folded narration as a whole word.
final class NarrationHasWords extends RuleCondition {
  NarrationHasWords(List<String> words)
    : words = List<String>.unmodifiable(words) {
    if (this.words.isEmpty || this.words.length > 8) {
      throw ArgumentError('NarrationHasWords requires between 1 and 8 words.');
    }
    for (final word in this.words) {
      _validateConditionText(word);
    }
  }

  final List<String> words;

  @override
  bool operator ==(Object other) =>
      other is NarrationHasWords && _listEquals(other.words, words);

  @override
  int get hashCode => Object.hash(NarrationHasWords, Object.hashAll(words));
}

/// Matches when the row's account id is one of [accountIds].
final class AccountIn extends RuleCondition {
  AccountIn(List<String> accountIds)
    : accountIds = List<String>.unmodifiable(accountIds) {
    if (this.accountIds.isEmpty || this.accountIds.length > 20) {
      throw ArgumentError('AccountIn requires between 1 and 20 account ids.');
    }
    for (final accountId in this.accountIds) {
      if (accountId.trim().isEmpty) {
        throw ArgumentError('AccountIn account ids must not be blank.');
      }
    }
  }

  final List<String> accountIds;

  @override
  bool operator ==(Object other) =>
      other is AccountIn && _listEquals(other.accountIds, accountIds);

  @override
  int get hashCode => Object.hash(AccountIn, Object.hashAll(accountIds));
}

/// Matches when the row's entry direction equals [direction].
final class DirectionIs extends RuleCondition {
  const DirectionIs(this.direction);

  final EntryDirection direction;

  @override
  bool operator ==(Object other) =>
      other is DirectionIs && other.direction == direction;

  @override
  int get hashCode => Object.hash(DirectionIs, direction);
}

/// Matches when the row's amount (in paise) is inclusively within `[min, max]`.
final class AmountBetween extends RuleCondition {
  AmountBetween({this.min, this.max}) {
    if (min == null && max == null) {
      throw ArgumentError(
        'AmountBetween requires at least one bound (min or max).',
      );
    }
    if (min != null && !min!.isPositive) {
      throw ArgumentError('AmountBetween min must be positive.');
    }
    if (max != null && !max!.isPositive) {
      throw ArgumentError('AmountBetween max must be positive.');
    }
    if (min != null && max != null && min! > max!) {
      throw ArgumentError('AmountBetween min must not exceed max.');
    }
  }

  final Money? min;
  final Money? max;

  @override
  bool operator ==(Object other) =>
      other is AmountBetween && other.min == min && other.max == max;

  @override
  int get hashCode => Object.hash(AmountBetween, min, max);
}

/// Matches when the row's day of month is inclusively between [from] and [to] (wrapping if `from > to`).
final class DayOfMonthBetween extends RuleCondition {
  DayOfMonthBetween(this.from, this.to) {
    if (from < 1 || from > 31 || to < 1 || to > 31) {
      throw ArgumentError('DayOfMonthBetween bounds must be between 1 and 31.');
    }
  }

  final int from;
  final int to;

  @override
  bool operator ==(Object other) =>
      other is DayOfMonthBetween && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(DayOfMonthBetween, from, to);
}

/// Movement classification hint supplied by a rule for Phase C pairing/derived legs.
final class MovementHint {
  MovementHint({required this.kind, this.counterAccountId}) {
    if (kind != TransactionKind.transfer &&
        kind != TransactionKind.cardPayment) {
      throw ArgumentError('MovementHint kind must be transfer or cardPayment.');
    }
    if (counterAccountId != null && counterAccountId!.trim().isEmpty) {
      throw ArgumentError('MovementHint counterAccountId must not be blank.');
    }
  }

  final TransactionKind kind;
  final String? counterAccountId;

  @override
  bool operator ==(Object other) =>
      other is MovementHint &&
      other.kind == kind &&
      other.counterAccountId == counterAccountId;

  @override
  int get hashCode => Object.hash(kind, counterAccountId);
}

/// Fields filled in when a [Rule] wins and is valid for a row.
final class RuleActions {
  RuleActions({
    this.kind,
    this.categoryId,
    this.merchant,
    this.incomeSourceId,
    this.movementHint,
  }) {
    if (kind == null &&
        categoryId == null &&
        merchant == null &&
        incomeSourceId == null &&
        movementHint == null) {
      throw ArgumentError('RuleActions must set at least one action.');
    }
    if (kind != null &&
        kind != TransactionKind.expense &&
        kind != TransactionKind.income &&
        kind != TransactionKind.investment) {
      throw ArgumentError(
        'RuleActions kind must be expense, income, or investment.',
      );
    }
    if (categoryId != null && categoryId!.trim().isEmpty) {
      throw ArgumentError('RuleActions categoryId must not be blank.');
    }
    if (incomeSourceId != null) {
      if (incomeSourceId!.trim().isEmpty) {
        throw ArgumentError('RuleActions incomeSourceId must not be blank.');
      }
      if (kind != TransactionKind.income) {
        throw ArgumentError(
          'RuleActions incomeSourceId is only valid with kind income.',
        );
      }
    }
    if (movementHint != null &&
        (kind != null || categoryId != null || incomeSourceId != null)) {
      throw ArgumentError(
        'RuleActions movementHint excludes kind, categoryId, and incomeSourceId.',
      );
    }
    if (merchant != null) {
      final trimmed = merchant!.trim();
      if (trimmed.isEmpty || trimmed.length > 80) {
        throw ArgumentError(
          'RuleActions merchant must be non-blank and at most 80 characters.',
        );
      }
    }
  }

  final TransactionKind? kind;
  final String? categoryId;
  final String? merchant;
  final String? incomeSourceId;
  final MovementHint? movementHint;

  @override
  bool operator ==(Object other) =>
      other is RuleActions &&
      other.kind == kind &&
      other.categoryId == categoryId &&
      other.merchant == merchant &&
      other.incomeSourceId == incomeSourceId &&
      other.movementHint == movementHint;

  @override
  int get hashCode =>
      Object.hash(kind, categoryId, merchant, incomeSourceId, movementHint);
}

/// Validates rule-level invariants on [conditions].
void validateRuleConditions(List<RuleCondition> conditions) {
  if (conditions.isEmpty || conditions.length > 8) {
    throw ArgumentError('Rule must have between 1 and 8 conditions.');
  }
  final seenTypes = <Type>{};
  var hasTextCondition = false;
  for (final condition in conditions) {
    if (!seenTypes.add(condition.runtimeType)) {
      throw ArgumentError('Rule must have at most one condition of each type.');
    }
    if (condition is PayeeEquals ||
        condition is NarrationContains ||
        condition is NarrationStartsWith ||
        condition is NarrationHasWords) {
      hasTextCondition = true;
    }
  }
  if (!hasTextCondition) {
    throw ArgumentError(
      'Rule must have at least one payee or narration condition.',
    );
  }
}

/// A deterministic classification rule.
final class Rule {
  Rule({
    required this.id,
    required this.name,
    required this.source,
    this.priority = 0,
    this.enabled = true,
    required List<RuleCondition> conditions,
    required this.actions,
  }) : conditions = List<RuleCondition>.unmodifiable(conditions) {
    if (id.trim().isEmpty) {
      throw ArgumentError('Rule id must not be blank.');
    }
    final trimmedName = name.trim();
    if (trimmedName.isEmpty || trimmedName.length > 80) {
      throw ArgumentError(
        'Rule name must be non-blank and at most 80 characters.',
      );
    }
    if (priority < -1000 || priority > 1000) {
      throw ArgumentError('Rule priority must be between -1000 and 1000.');
    }
    validateRuleConditions(this.conditions);
  }

  final String id;
  final String name;
  final RuleSource source;
  final int priority;
  final bool enabled;
  final List<RuleCondition> conditions;
  final RuleActions actions;

  /// Canonical key identifying this rule's normalized condition set regardless of order.
  late final String conditionKey = _computeConditionKey(conditions);
}

void _validateConditionText(String text) {
  final folded = foldText(text);
  if (folded.length > 80) {
    throw ArgumentError('Rule condition text must be at most 80 characters.');
  }
  var nonSpace = 0;
  for (var i = 0; i < folded.length; i++) {
    if (folded.codeUnitAt(i) != 0x20) {
      nonSpace++;
      if (nonSpace >= 3) return;
    }
  }
  throw ArgumentError(
    'Rule condition text must have at least 3 non-space characters.',
  );
}

String _computeConditionKey(List<RuleCondition> conditions) {
  final entries =
      conditions
          .map(
            (condition) =>
                (_conditionOrder(condition), _renderCondition(condition)),
          )
          .toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final entry in entries) entry.$2].join('|');
}

int _conditionOrder(RuleCondition condition) => switch (condition) {
  PayeeEquals() => 0,
  NarrationContains() => 1,
  NarrationStartsWith() => 2,
  NarrationHasWords() => 3,
  AccountIn() => 4,
  DirectionIs() => 5,
  AmountBetween() => 6,
  DayOfMonthBetween() => 7,
};

String _renderCondition(RuleCondition condition) => switch (condition) {
  PayeeEquals(:final text) =>
    'payeeEquals:${Uri.encodeComponent(normalizePayee(text))}',
  NarrationContains(:final text) =>
    'narrationContains:${Uri.encodeComponent(foldText(text))}',
  NarrationStartsWith(:final text) =>
    'narrationStartsWith:${Uri.encodeComponent(foldText(text))}',
  NarrationHasWords(:final words) => () {
    final normalized = words.map(foldText).toSet().toList()..sort();
    return 'narrationHasWords:${normalized.map(Uri.encodeComponent).join(',')}';
  }(),
  AccountIn(:final accountIds) => () {
    final normalized = accountIds.toSet().toList()..sort();
    return 'accountIn:${normalized.map(Uri.encodeComponent).join(',')}';
  }(),
  DirectionIs(:final direction) => 'direction:${direction.name}',
  AmountBetween(:final min, :final max) =>
    'amountBetween:${min?.paise ?? ''}..${max?.paise ?? ''}',
  DayOfMonthBetween(:final from, :final to) => 'dayOfMonthBetween:$from..$to',
};

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
