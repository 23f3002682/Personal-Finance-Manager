import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'rule.dart';

const _codecVersion = 1;

const _conditionsRootKeys = {'version', 'all'};
const _actionsRootKeys = {
  'version',
  'kind',
  'categoryId',
  'merchant',
  'incomeSourceId',
  'movementHint',
};
const _movementHintKeys = {'kind', 'counterAccountId'};

const _textConditionKeys = {'type', 'text'};
const _wordsConditionKeys = {'type', 'words'};
const _accountConditionKeys = {'type', 'accountIds'};
const _directionConditionKeys = {'type', 'direction'};
const _amountConditionKeys = {'type', 'minPaise', 'maxPaise'};
const _dayConditionKeys = {'type', 'from', 'to'};

/// Encodes [conditions] into a versioned JSON object (`version: 1`).
Map<String, Object?> encodeConditions(List<RuleCondition> conditions) => {
  'version': _codecVersion,
  'all': [for (final condition in conditions) _encodeCondition(condition)],
};

/// Decodes and strictly validates a versioned conditions JSON object.
List<RuleCondition> decodeConditions(Map<String, Object?> json) {
  _requireVersion(json);
  _rejectUnknownKeys(json, _conditionsRootKeys);
  final rawAll = json['all'];
  if (rawAll is! List<Object?>) {
    throw const FormatException('rule_bad_value');
  }
  final decoded = <RuleCondition>[];
  for (final item in rawAll) {
    decoded.add(_decodeCondition(_asJsonObject(item)));
  }
  try {
    validateRuleConditions(decoded);
  } on ArgumentError {
    throw const FormatException('rule_bad_value');
  }
  return List<RuleCondition>.unmodifiable(decoded);
}

/// Encodes [actions] into a versioned JSON object (`version: 1`), omitting nulls.
Map<String, Object?> encodeActions(RuleActions actions) {
  final map = <String, Object?>{'version': _codecVersion};
  if (actions.kind != null) {
    map['kind'] = actions.kind!.name;
  }
  if (actions.categoryId != null) {
    map['categoryId'] = actions.categoryId;
  }
  if (actions.merchant != null) {
    map['merchant'] = actions.merchant;
  }
  if (actions.incomeSourceId != null) {
    map['incomeSourceId'] = actions.incomeSourceId;
  }
  if (actions.movementHint != null) {
    final hint = actions.movementHint!;
    map['movementHint'] = <String, Object?>{
      'kind': hint.kind.name,
      if (hint.counterAccountId != null)
        'counterAccountId': hint.counterAccountId,
    };
  }
  return map;
}

/// Decodes and strictly validates a versioned actions JSON object.
RuleActions decodeActions(Map<String, Object?> json) {
  _requireVersion(json);
  _rejectUnknownKeys(json, _actionsRootKeys);
  final kind = _optionalActionKind(json['kind']);
  final categoryId = _optionalString(json['categoryId']);
  final merchant = _optionalString(json['merchant']);
  final incomeSourceId = _optionalString(json['incomeSourceId']);
  final movementHint = _optionalMovementHint(json['movementHint']);

  try {
    return RuleActions(
      kind: kind,
      categoryId: categoryId,
      merchant: merchant,
      incomeSourceId: incomeSourceId,
      movementHint: movementHint,
    );
  } on ArgumentError {
    throw const FormatException('rule_bad_value');
  }
}

Map<String, Object?> _encodeCondition(RuleCondition condition) =>
    switch (condition) {
      PayeeEquals(:final text) => {'type': 'payeeEquals', 'text': text},
      NarrationContains(:final text) => {
        'type': 'narrationContains',
        'text': text,
      },
      NarrationStartsWith(:final text) => {
        'type': 'narrationStartsWith',
        'text': text,
      },
      NarrationHasWords(:final words) => {
        'type': 'narrationHasWords',
        'words': List<String>.of(words),
      },
      AccountIn(:final accountIds) => {
        'type': 'accountIn',
        'accountIds': List<String>.of(accountIds),
      },
      DirectionIs(:final direction) => {
        'type': 'direction',
        'direction': direction.name,
      },
      AmountBetween(:final min, :final max) => {
        'type': 'amountBetween',
        if (min != null) 'minPaise': min.paise,
        if (max != null) 'maxPaise': max.paise,
      },
      DayOfMonthBetween(:final from, :final to) => {
        'type': 'dayOfMonthBetween',
        'from': from,
        'to': to,
      },
    };

RuleCondition _decodeCondition(Map<String, Object?> json) {
  final type = json['type'];
  if (type is! String) {
    throw const FormatException('rule_bad_value');
  }
  switch (type) {
    case 'payeeEquals':
      _rejectUnknownKeys(json, _textConditionKeys);
      final text = _requireString(json['text']);
      return _buildCondition(() => PayeeEquals(text));
    case 'narrationContains':
      _rejectUnknownKeys(json, _textConditionKeys);
      final text = _requireString(json['text']);
      return _buildCondition(() => NarrationContains(text));
    case 'narrationStartsWith':
      _rejectUnknownKeys(json, _textConditionKeys);
      final text = _requireString(json['text']);
      return _buildCondition(() => NarrationStartsWith(text));
    case 'narrationHasWords':
      _rejectUnknownKeys(json, _wordsConditionKeys);
      final words = _requireStringList(json['words']);
      return _buildCondition(() => NarrationHasWords(words));
    case 'accountIn':
      _rejectUnknownKeys(json, _accountConditionKeys);
      final accountIds = _requireStringList(json['accountIds']);
      return _buildCondition(() => AccountIn(accountIds));
    case 'direction':
      _rejectUnknownKeys(json, _directionConditionKeys);
      final dirName = _requireString(json['direction']);
      final direction = switch (dirName) {
        'debit' => EntryDirection.debit,
        'credit' => EntryDirection.credit,
        _ => throw const FormatException('rule_bad_value'),
      };
      return DirectionIs(direction);
    case 'amountBetween':
      _rejectUnknownKeys(json, _amountConditionKeys);
      final minPaise = _optionalInt(json['minPaise']);
      final maxPaise = _optionalInt(json['maxPaise']);
      return _buildCondition(
        () => AmountBetween(
          min: minPaise != null ? Money(minPaise) : null,
          max: maxPaise != null ? Money(maxPaise) : null,
        ),
      );
    case 'dayOfMonthBetween':
      _rejectUnknownKeys(json, _dayConditionKeys);
      final from = _requireInt(json['from']);
      final to = _requireInt(json['to']);
      return _buildCondition(() => DayOfMonthBetween(from, to));
    default:
      throw const FormatException('rule_unknown_condition');
  }
}

RuleCondition _buildCondition(RuleCondition Function() create) {
  try {
    return create();
  } on ArgumentError {
    throw const FormatException('rule_bad_value');
  }
}

void _requireVersion(Map<String, Object?> json) {
  final version = json['version'];
  if (version != _codecVersion) {
    throw const FormatException('rule_version');
  }
}

void _rejectUnknownKeys(Map<String, Object?> json, Set<String> allowed) {
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw const FormatException('rule_unknown_key');
    }
  }
}

Map<String, Object?> _asJsonObject(Object? value) {
  if (value is! Map) {
    throw const FormatException('rule_bad_value');
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw const FormatException('rule_bad_value');
    }
    result[entry.key as String] = entry.value;
  }
  return result;
}

String _requireString(Object? value) {
  if (value is! String) {
    throw const FormatException('rule_bad_value');
  }
  return value;
}

String? _optionalString(Object? value) {
  if (value == null) return null;
  if (value is! String) {
    throw const FormatException('rule_bad_value');
  }
  return value;
}

int _requireInt(Object? value) {
  if (value is! int) {
    throw const FormatException('rule_bad_value');
  }
  return value;
}

int? _optionalInt(Object? value) {
  if (value == null) return null;
  if (value is! int) {
    throw const FormatException('rule_bad_value');
  }
  return value;
}

List<String> _requireStringList(Object? value) {
  if (value is! List<Object?>) {
    throw const FormatException('rule_bad_value');
  }
  final result = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw const FormatException('rule_bad_value');
    }
    result.add(item);
  }
  return result;
}

TransactionKind? _optionalActionKind(Object? value) {
  if (value == null) return null;
  if (value is! String) {
    throw const FormatException('rule_bad_value');
  }
  return switch (value) {
    'expense' => TransactionKind.expense,
    'income' => TransactionKind.income,
    'investment' => TransactionKind.investment,
    _ => throw const FormatException('rule_bad_value'),
  };
}

MovementHint? _optionalMovementHint(Object? value) {
  if (value == null) return null;
  final map = _asJsonObject(value);
  _rejectUnknownKeys(map, _movementHintKeys);
  final kindName = _requireString(map['kind']);
  final kind = switch (kindName) {
    'transfer' => TransactionKind.transfer,
    'cardPayment' => TransactionKind.cardPayment,
    _ => throw const FormatException('rule_bad_value'),
  };
  final counterAccountId = _optionalString(map['counterAccountId']);
  try {
    return MovementHint(kind: kind, counterAccountId: counterAccountId);
  } on ArgumentError {
    throw const FormatException('rule_bad_value');
  }
}
