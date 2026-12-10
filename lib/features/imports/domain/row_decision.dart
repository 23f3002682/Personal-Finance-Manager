part of 'import_draft.dart';

/// User review action chosen for one parsed statement row.
enum RowAction { create, skipDuplicate, adoptExisting, skipUser }

/// Staged user decision for one statement row, stored separately from evidence.
final class RowDecision {
  /// Creates a validated row decision enforcing action, match, and movement rules.
  RowDecision({
    required this.action,
    this.kind = TransactionKind.unclassified,
    this.categoryId,
    this.merchant,
    this.note = '',
    this.correction,
    this.movement,
    this.matchedEntryId,
    this.ruleId,
    this.incomeSourceId,
    this.scheduleId,
    this.scheduleMonth,
  }) {
    if ((scheduleId == null) != (scheduleMonth == null)) {
      throw ArgumentError('scheduleId and scheduleMonth go together.');
    }
    if (scheduleId != null) {
      if (scheduleId!.trim().isEmpty) {
        throw ArgumentError.value(scheduleId, 'scheduleId', 'Blank.');
      }
      if (action != RowAction.create || movement != null) {
        throw ArgumentError(
          'scheduleId is only allowed with action create and no movement.',
        );
      }
    }
    if (ruleId != null) {
      if (ruleId!.trim().isEmpty) {
        throw ArgumentError.value(ruleId, 'ruleId', 'Blank.');
      }
      if (action != RowAction.create || movement != null) {
        throw ArgumentError(
          'ruleId is only allowed with action create and no movement.',
        );
      }
    }
    if (incomeSourceId != null) {
      if (incomeSourceId!.trim().isEmpty) {
        throw ArgumentError.value(incomeSourceId, 'incomeSourceId', 'Blank.');
      }
      if (kind != TransactionKind.income) {
        throw ArgumentError('incomeSourceId is only allowed with kind income.');
      }
    }
    switch (action) {
      case RowAction.skipDuplicate:
      case RowAction.adoptExisting:
        if (matchedEntryId == null || matchedEntryId!.trim().isEmpty) {
          throw ArgumentError(
            '${action.name} requires a non-blank matchedEntryId.',
          );
        }
      case RowAction.create:
      case RowAction.skipUser:
        if (matchedEntryId != null) {
          throw ArgumentError('${action.name} forbids matchedEntryId.');
        }
    }
    if (movement != null &&
        (action != RowAction.create || kind != TransactionKind.unclassified)) {
      throw ArgumentError(
        'movement is only allowed with action create and kind unclassified.',
      );
    }
  }

  /// Default review decision: `skipUser` for non-blocking `zero_amount` or
  /// `balance_only` rows, otherwise `create` as `unclassified`.
  factory RowDecision.defaultFor(ParsedRow row) {
    final isInfoRow = row.issues.any(
      (issue) =>
          !issue.blocking &&
          (issue.code == 'zero_amount' || issue.code == 'balance_only'),
    );
    return RowDecision(
      action: isInfoRow ? RowAction.skipUser : RowAction.create,
    );
  }

  /// Parses a [RowDecision] from JSON, rejecting unknown keys and invalid rules.
  factory RowDecision.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(json, _decisionKeys, 'RowDecision');
    // The JSON key stays 'override' so stored drafts and backups still load.
    final correctionRaw = json['override'];
    final movementRaw = json['movement'];
    final scheduleMonthRaw = _optStr(json, 'scheduleMonth', 'RowDecision');
    try {
      return RowDecision(
        action: _enum(json, 'action', RowAction.values, 'RowDecision'),
        kind: json.containsKey('kind')
            ? _enum(json, 'kind', TransactionKind.values, 'RowDecision')
            : TransactionKind.unclassified,
        categoryId: _optStr(json, 'categoryId', 'RowDecision'),
        merchant: _optStr(json, 'merchant', 'RowDecision'),
        note: json.containsKey('note') ? _str(json, 'note', 'RowDecision') : '',
        correction: correctionRaw == null
            ? null
            : RowCorrection.fromJson(
                _asMap(correctionRaw, "RowDecision 'override'"),
              ),
        movement: movementRaw == null
            ? null
            : RowMovement.fromJson(_asMap(movementRaw, 'RowDecision.movement')),
        matchedEntryId: _optStr(json, 'matchedEntryId', 'RowDecision'),
        ruleId: _optStr(json, 'ruleId', 'RowDecision'),
        incomeSourceId: _optStr(json, 'incomeSourceId', 'RowDecision'),
        scheduleId: _optStr(json, 'scheduleId', 'RowDecision'),
        scheduleMonth: scheduleMonthRaw == null
            ? null
            : YearMonth.parse(scheduleMonthRaw),
      );
    } on ArgumentError catch (e) {
      throw FormatException(e.message?.toString() ?? 'Invalid RowDecision.');
    }
  }

  static const _decisionKeys = <String>{
    'action',
    'kind',
    'categoryId',
    'merchant',
    'note',
    'override',
    'movement',
    'matchedEntryId',
    'ruleId',
    'incomeSourceId',
    'scheduleId',
    'scheduleMonth',
  };

  final RowAction action;
  final TransactionKind kind;
  final String? categoryId;
  final String? merchant;
  final String note;
  final RowCorrection? correction;
  final RowMovement? movement;
  final String? matchedEntryId;

  /// Rule whose untouched default this decision is; `null` once the user edits.
  final String? ruleId;

  /// Income source for an `income` decision, or `null`.
  final String? incomeSourceId;

  /// Recurring schedule this row pays (with [scheduleMonth]), or `null`.
  final String? scheduleId;

  /// Month of [scheduleId] this row pays, or `null`.
  final YearMonth? scheduleMonth;

  /// Serializes this decision to JSON for `import_rows.decision_json`.
  Map<String, Object?> toJson() => {
    'action': action.name,
    'kind': kind.name,
    'categoryId': categoryId,
    'merchant': merchant,
    'note': note,
    // Key kept as 'override' (the field was renamed) so stored JSON is unchanged.
    'override': correction?.toJson(),
    'movement': movement?.toJson(),
    'matchedEntryId': matchedEntryId,
    'ruleId': ruleId,
    'incomeSourceId': incomeSourceId,
    'scheduleId': scheduleId,
    'scheduleMonth': scheduleMonth?.toIso(),
  };

  @override
  bool operator ==(Object other) =>
      other is RowDecision &&
      other.action == action &&
      other.kind == kind &&
      other.categoryId == categoryId &&
      other.merchant == merchant &&
      other.note == note &&
      other.correction == correction &&
      other.movement == movement &&
      other.matchedEntryId == matchedEntryId &&
      other.ruleId == ruleId &&
      other.incomeSourceId == incomeSourceId &&
      other.scheduleId == scheduleId &&
      other.scheduleMonth == scheduleMonth;

  @override
  int get hashCode => Object.hash(
    action,
    kind,
    categoryId,
    merchant,
    note,
    correction,
    movement,
    matchedEntryId,
    ruleId,
    incomeSourceId,
    scheduleId,
    scheduleMonth,
  );
}

/// Returns `true` when [decision] is still the untouched default `create`
/// decision with no user edits, overrides, movement links or rule default.
bool isUntouchedDefaultDecision(RowDecision decision) =>
    decision.action == RowAction.create &&
    decision.kind == TransactionKind.unclassified &&
    decision.categoryId == null &&
    decision.merchant == null &&
    decision.note.isEmpty &&
    decision.correction == null &&
    decision.movement == null &&
    decision.matchedEntryId == null &&
    decision.ruleId == null &&
    decision.incomeSourceId == null &&
    decision.scheduleId == null;

/// Returns `true` when [decision] is a rule's default that the user has not
/// touched (any user edit builds a decision without `ruleId`).
bool isRuleDefaultDecision(RowDecision decision) =>
    decision.action == RowAction.create &&
    decision.ruleId != null &&
    decision.note.isEmpty &&
    decision.correction == null &&
    decision.movement == null &&
    decision.matchedEntryId == null &&
    decision.scheduleId == null;
