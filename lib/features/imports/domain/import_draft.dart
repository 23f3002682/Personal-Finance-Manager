import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'statement_models.dart';

part 'row_decision.dart';

/// User-supplied correction for a row's date, positive amount, and direction.
final class RowCorrection {
  /// Creates a validated row correction with a positive [amount].
  RowCorrection({
    required this.date,
    required this.amount,
    required this.direction,
  }) {
    if (!amount.isPositive) {
      throw ArgumentError.value(amount.paise, 'amount', 'Must be positive.');
    }
  }

  /// Parses a [RowCorrection] from JSON, rejecting unknown or invalid fields.
  factory RowCorrection.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(json, _correctionKeys, 'RowCorrection');
    final dateText = _str(json, 'date', 'RowCorrection');
    final amountPaise = _int(json, 'amountPaise', 'RowCorrection');
    if (amountPaise <= 0) {
      throw const FormatException(
        'RowCorrection.amountPaise must be positive.',
      );
    }
    return RowCorrection(
      date: LocalDate.parse(dateText),
      amount: Money(amountPaise),
      direction: _enum(
        json,
        'direction',
        EntryDirection.values,
        'RowCorrection',
      ),
    );
  }

  static const _correctionKeys = <String>{'date', 'amountPaise', 'direction'};

  final LocalDate date;
  final Money amount;
  final EntryDirection direction;

  /// Serializes this correction as JSON (`{date, amountPaise, direction}`).
  Map<String, Object?> toJson() => {
    'date': date.toIso(),
    'amountPaise': amount.paise,
    'direction': direction.name,
  };

  @override
  bool operator ==(Object other) =>
      other is RowCorrection &&
      other.date == date &&
      other.amount == amount &&
      other.direction == direction;

  @override
  int get hashCode => Object.hash(date, amount, direction);
}

/// Movement target attached to a newly created imported row.
final class RowMovement {
  /// Creates a validated movement (`transfer` or `cardPayment` only).
  RowMovement({
    required this.kind,
    required this.counterAccountId,
    this.pairEntryId,
  }) {
    if (kind != TransactionKind.transfer &&
        kind != TransactionKind.cardPayment) {
      throw ArgumentError.value(kind, 'kind', 'Must be transfer/cardPayment.');
    }
    if (counterAccountId.trim().isEmpty) {
      throw ArgumentError.value(counterAccountId, 'counterAccountId', 'Blank.');
    }
    if (pairEntryId != null && pairEntryId!.trim().isEmpty) {
      throw ArgumentError.value(pairEntryId, 'pairEntryId', 'Blank.');
    }
  }

  /// Parses a [RowMovement] from JSON, rejecting unknown or invalid fields.
  factory RowMovement.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(json, _movementKeys, 'RowMovement');
    try {
      return RowMovement(
        kind: _enum(json, 'kind', TransactionKind.values, 'RowMovement'),
        counterAccountId: _str(json, 'counterAccountId', 'RowMovement'),
        pairEntryId: _optStr(json, 'pairEntryId', 'RowMovement'),
      );
    } on ArgumentError catch (e) {
      throw FormatException(e.message?.toString() ?? 'Invalid RowMovement.');
    }
  }

  static const _movementKeys = <String>{
    'kind',
    'counterAccountId',
    'pairEntryId',
  };

  final TransactionKind kind;
  final String counterAccountId;
  final String? pairEntryId;

  /// Serializes this movement configuration as JSON.
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'counterAccountId': counterAccountId,
    'pairEntryId': pairEntryId,
  };

  @override
  bool operator ==(Object other) =>
      other is RowMovement &&
      other.kind == kind &&
      other.counterAccountId == counterAccountId &&
      other.pairEntryId == pairEntryId;

  @override
  int get hashCode => Object.hash(kind, counterAccountId, pairEntryId);
}

const _overriddenParseIssueCodes = <String>{
  'invalid_date',
  'invalid_amount',
  'missing_amount_direction',
  'ambiguous_direction',
  'contradictory_direction',
};

/// Returns a new [ParsedStatement] with each corrected row updated from
/// [decisions] without mutating [evidence].
///
/// Corrected rows get the correction's date, amount, and direction, have their
/// blocking date/amount/direction parse issues removed, and gain a non-blocking
/// `user_corrected` issue.
ParsedStatement effectiveStatement(
  ParsedStatement evidence,
  Map<int, RowDecision> decisions,
) {
  final effectiveRows = <ParsedRow>[
    for (final row in evidence.rows)
      _applyRowCorrection(row, decisions[row.ordinal]),
  ];
  return ParsedStatement(
    parserId: evidence.parserId,
    metadata: evidence.metadata,
    rows: effectiveRows,
    issues: evidence.issues,
    cardDue: evidence.cardDue,
  );
}

ParsedRow _applyRowCorrection(ParsedRow row, RowDecision? decision) {
  final correction = decision?.correction;
  if (correction == null) return row;
  return ParsedRow(
    ordinal: row.ordinal,
    narration: row.narration,
    date: correction.date,
    amount: correction.amount,
    direction: correction.direction,
    reference: row.reference,
    runningBalance: row.runningBalance,
    sourcePage: row.sourcePage,
    sourceLine: row.sourceLine,
    raw: row.raw,
    issues: [
      for (final issue in row.issues)
        if (!(issue.blocking &&
            _overriddenParseIssueCodes.contains(issue.code)))
          issue,
      ImportIssue(
        'user_corrected',
        'Row date, amount, or direction was corrected by the user.',
        rowOrdinal: row.ordinal,
        blocking: false,
      ),
    ],
  );
}

void _rejectUnknownKeys(
  Map<String, Object?> json,
  Set<String> allowedKeys,
  String type,
) {
  for (final key in json.keys) {
    if (!allowedKeys.contains(key)) {
      throw FormatException('Unknown key "$key" in $type JSON.');
    }
  }
}

Map<String, Object?> _asMap(Object? value, String field) {
  if (value is! Map) throw FormatException('Expected object for $field.');
  return {
    for (final entry in value.entries)
      entry.key is String
              ? entry.key as String
              : throw FormatException('Expected string keys in $field.'):
          entry.value,
  };
}

String _str(Map<String, Object?> json, String key, String type) {
  final value = json[key];
  if (value is String) return value;
  throw FormatException('$type.$key must be a string.');
}

String? _optStr(Map<String, Object?> json, String key, String type) {
  final value = json[key];
  if (value is String?) return value;
  throw FormatException('$type.$key must be a string or null.');
}

int _int(Map<String, Object?> json, String key, String type) {
  final value = json[key];
  if (value is int) return value;
  throw FormatException('$type.$key must be an integer.');
}

T _enum<T extends Enum>(
  Map<String, Object?> json,
  String key,
  List<T> values,
  String type,
) {
  final raw = _str(json, key, type);
  try {
    return values.byName(raw);
  } on ArgumentError {
    throw FormatException('Invalid $type.$key value "$raw".');
  }
}
