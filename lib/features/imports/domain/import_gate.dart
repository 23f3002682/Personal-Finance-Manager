import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/money_format.dart';
import '../../personal/domain/models.dart';
import 'import_draft.dart';
import 'reconciliation.dart';
import 'statement_models.dart';

/// Committed-ledger snapshot for one account across a statement's period.
final class LedgerSnapshot {
  /// Creates an immutable snapshot of committed ledger state for tie-out.
  LedgerSnapshot({
    required this.accountType,
    required this.openingDate,
    required this.openingBalance,
    required this.hasEntries,
    required this.balanceBeforePeriod,
    required this.balanceAtPeriodEnd,
    List<({String id, LocalDate date})> entriesInPeriod = const [],
    List<
          ({
            String batchId,
            LocalDate start,
            LocalDate end,
            Money? opening,
            Money? closing,
          })
        >
        committedBatches =
        const [],
    this.backfillSeam,
  }) : entriesInPeriod = List.unmodifiable(entriesInPeriod),
       committedBatches = List.unmodifiable(committedBatches) {
    final seam = backfillSeam;
    if (seam != null && !seam.isAfter(openingDate)) {
      throw ArgumentError('backfillSeam must be after openingDate.');
    }
  }

  final AccountType accountType;
  final LocalDate openingDate;
  final Money openingBalance;
  final bool hasEntries;

  /// Ledger balance at end of `periodStart - 1` day.
  final Money balanceBeforePeriod;

  /// Ledger balance at end of `periodEnd` day.
  final Money balanceAtPeriodEnd;

  /// Committed entries inside the statement period.
  final List<({String id, LocalDate date})> entriesInPeriod;

  /// Committed batches of this account overlapping the period (+/- 3 days).
  final List<
    ({
      String batchId,
      LocalDate start,
      LocalDate end,
      Money? opening,
      Money? closing,
    })
  >
  committedBatches;

  /// Day the earliest committed statement starts, when early rows pulled the
  /// opening before it (D-058 b); a backfill must end the day before it.
  /// Null: the opening date is the boundary.
  final LocalDate? backfillSeam;
}

/// Inputs to [evaluateImportGate].
final class GateInput {
  /// Creates an immutable gate input bundle.
  GateInput({
    required this.evidence,
    required Map<int, RowDecision> decisions,
    this.ledger,
    this.setOpeningFromStatement = false,
    this.acceptIncomplete = false,
  }) : decisions = Map.unmodifiable(decisions);

  final ParsedStatement evidence;
  final Map<int, RowDecision> decisions;

  /// Null when the statement period is missing and the snapshot cannot be read.
  final LedgerSnapshot? ledger;
  final bool setOpeningFromStatement;
  final bool acceptIncomplete;
}

/// Kind of account opening balance/date update triggered by an import commit.
enum OpeningChangeKind { first, backfill }

/// Result of running Gate 1 (internal reconciliation) and Gate 2 (ledger tie-out).
final class GateOutcome {
  /// Creates an immutable gate evaluation result.
  GateOutcome({
    required this.gate1,
    this.continuityDifference,
    this.closingDifference,
    List<String> ledgerOnlyEntryIds = const [],
    required this.canCommit,
    this.label,
    required this.openingChange,
    this.openingChangeKind,
    List<ImportIssue> issues = const [],
  }) : assert(openingChange == (openingChangeKind != null)),
       ledgerOnlyEntryIds = List.unmodifiable(ledgerOnlyEntryIds),
       issues = List.unmodifiable(issues);

  final ReconciliationResult gate1;
  final Money? continuityDifference;
  final Money? closingDifference;
  final List<String> ledgerOnlyEntryIds;
  final bool canCommit;

  /// `'reconciled'`, `'acceptedIncomplete'`, or `null` when commit is blocked.
  final String? label;
  final bool openingChange;

  /// Kind of opening change when [openingChange] is `true`, otherwise `null`.
  final OpeningChangeKind? openingChangeKind;

  /// Gate 2 (tie-out and ledger-only) issues.
  final List<ImportIssue> issues;
}

/// Evaluates whether a staged import may be committed and with which label.
GateOutcome evaluateImportGate(GateInput input) {
  final evidence = input.evidence;
  final decisions = input.decisions;
  final claimedEntryIds = <String>{}, claimedPairIds = <String>{};
  final claimedScheduleMonths = <String>{};
  final duplicateClaimIssues = <ImportIssue>[];
  for (final row in evidence.rows) {
    final decision = decisions[row.ordinal];
    if (decision == null) {
      throw ArgumentError('Missing decision for row ordinal ${row.ordinal}.');
    }
    final matched = decision.matchedEntryId;
    if (matched != null && !claimedEntryIds.add(matched)) {
      throw ArgumentError('Duplicate matchedEntryId claim: $matched.');
    }
    final pair = decision.movement?.pairEntryId;
    if (pair != null && !claimedPairIds.add(pair)) {
      throw ArgumentError('Duplicate pairEntryId claim: $pair.');
    }
    // Not thrown: old staged data may already hold such a pair (CD-2).
    final scheduleId = decision.scheduleId;
    if (decision.action == RowAction.create &&
        scheduleId != null &&
        !claimedScheduleMonths.add('$scheduleId|${decision.scheduleMonth}')) {
      duplicateClaimIssues.add(
        ImportIssue(
          'duplicate_schedule_claim',
          'Two rows are matched to the same expected item.',
          rowOrdinal: row.ordinal,
        ),
      );
    }
  }
  final ledger = input.ledger;
  if (ledger != null && input.setOpeningFromStatement && ledger.hasEntries) {
    throw ArgumentError(
      'Cannot set opening balance from statement when the account already has entries.',
    );
  }

  final effective = effectiveStatement(evidence, decisions);
  final gate1 = reconcileStatement(effective);
  if (gate1.status == ReconciliationStatus.mismatch) {
    return GateOutcome(gate1: gate1, canCommit: false, openingChange: false);
  }

  final issues = <ImportIssue>[...duplicateClaimIssues];
  final metadata = effective.metadata;
  final periodStart = metadata.periodStart;
  final periodEnd = metadata.periodEnd;
  final opening = metadata.openingBalance;
  final closing = metadata.closingBalance;
  final hasPeriod = periodStart != null && periodEnd != null;
  final hasBalances = opening != null && closing != null;

  if (!hasPeriod || !hasBalances || ledger == null) {
    issues.add(
      const ImportIssue(
        'tieout_unavailable',
        'Ledger tie-out requires statement period, opening/closing balances, and a ledger snapshot.',
      ),
    );
  }
  if (!hasPeriod || ledger == null) {
    return _buildOutcome(
      gate1: gate1,
      issues: issues,
      acceptIncomplete: input.acceptIncomplete,
      openingChange: false,
      ledgerOnlyEntryIds: const [],
    );
  }

  if (hasBalances) {
    for (final batch in ledger.committedBatches) {
      if (batch.start == periodStart &&
          batch.end == periodEnd &&
          batch.opening == opening &&
          batch.closing == closing) {
        issues.add(
          ImportIssue(
            'already_imported',
            'This period and balances were already imported in batch ${batch.batchId}.',
          ),
        );
        break;
      }
    }
  }

  final isCard = ledger.accountType == AccountType.creditCard;
  final openingLedger = opening == null
      ? null
      : _toLedgerPaise(opening, isCard);
  final closingLedger = closing == null
      ? null
      : _toLedgerPaise(closing, isCard);

  var openingChange = false;
  OpeningChangeKind? openingChangeKind;
  var skipContinuityGap = false;
  BigInt? effectiveBeforePeriod;
  BigInt? effectiveAtPeriodEnd;

  if (!ledger.hasEntries &&
      input.setOpeningFromStatement &&
      openingLedger != null) {
    if (!_fitsMoney(openingLedger)) {
      _addOverflow(issues);
    } else {
      openingChange = true;
      openingChangeKind = OpeningChangeKind.first;
      skipContinuityGap = true;
      effectiveBeforePeriod = openingLedger;
      effectiveAtPeriodEnd = openingLedger;
    }
  } else if (periodStart.isBefore(ledger.openingDate)) {
    final boundary = ledger.backfillSeam ?? ledger.openingDate;
    final canBackfill =
        openingLedger != null &&
        closingLedger != null &&
        periodEnd == boundary.addDays(-1) &&
        closingLedger == BigInt.from(ledger.openingBalance.paise);
    if (canBackfill) {
      if (!_fitsMoney(openingLedger)) {
        _addOverflow(issues);
      } else {
        openingChange = true;
        openingChangeKind = OpeningChangeKind.backfill;
        skipContinuityGap = true;
        effectiveBeforePeriod = openingLedger;
        effectiveAtPeriodEnd = openingLedger;
      }
    } else {
      issues.add(
        const ImportIssue(
          'before_account_opening',
          'Statement period precedes the account opening date and does not backfill seamlessly.',
        ),
      );
      effectiveBeforePeriod = BigInt.from(ledger.balanceBeforePeriod.paise);
      effectiveAtPeriodEnd = BigInt.from(ledger.balanceAtPeriodEnd.paise);
    }
  } else {
    effectiveBeforePeriod = BigInt.from(ledger.balanceBeforePeriod.paise);
    effectiveAtPeriodEnd = BigInt.from(ledger.balanceAtPeriodEnd.paise);
  }

  Money? continuityDifference;
  if (openingLedger != null && effectiveBeforePeriod != null) {
    final diff = openingLedger - effectiveBeforePeriod;
    if (!_fitsMoney(openingLedger) || !_fitsMoney(diff)) {
      _addOverflow(issues);
    } else {
      continuityDifference = Money(diff.toInt());
      if (!skipContinuityGap && !continuityDifference.isZero) {
        issues.add(
          ImportIssue(
            'continuity_gap',
            'Opening balance differs from prior ledger balance by '
                '${MoneyFormat.format(continuityDifference)}.',
          ),
        );
      }
    }
  }

  Money? closingDifference;
  if (closingLedger != null && effectiveAtPeriodEnd != null) {
    var createMovement = BigInt.zero;
    for (final row in effective.rows) {
      if (decisions[row.ordinal]!.action != RowAction.create) continue;
      final amount = row.amount;
      final direction = row.direction;
      if (amount == null || direction == null) continue;
      final paise = BigInt.from(amount.paise);
      createMovement += direction == EntryDirection.credit ? paise : -paise;
    }
    final projected = effectiveAtPeriodEnd + createMovement;
    final diff = closingLedger - projected;
    if (!_fitsMoney(closingLedger) ||
        !_fitsMoney(projected) ||
        !_fitsMoney(diff)) {
      _addOverflow(issues);
    } else {
      closingDifference = Money(diff.toInt());
      if (!closingDifference.isZero) {
        issues.add(
          ImportIssue(
            'tieout_mismatch',
            'Projected closing balance differs from statement closing by '
                '${MoneyFormat.format(closingDifference)}.',
          ),
        );
      }
    }
  }

  final ledgerOnlyEntryIds = <String>[];
  for (final entry in ledger.entriesInPeriod) {
    if (!claimedEntryIds.contains(entry.id)) {
      ledgerOnlyEntryIds.add(entry.id);
      issues.add(
        ImportIssue(
          'ledger_only',
          'Ledger entry ${entry.id} in this period was not matched to a statement row.',
          blocking: false,
        ),
      );
    }
  }

  return _buildOutcome(
    gate1: gate1,
    continuityDifference: continuityDifference,
    closingDifference: closingDifference,
    ledgerOnlyEntryIds: ledgerOnlyEntryIds,
    openingChange: openingChange,
    openingChangeKind: openingChangeKind,
    issues: issues,
    acceptIncomplete: input.acceptIncomplete,
  );
}

GateOutcome _buildOutcome({
  required ReconciliationResult gate1,
  Money? continuityDifference,
  Money? closingDifference,
  required List<String> ledgerOnlyEntryIds,
  required bool openingChange,
  OpeningChangeKind? openingChangeKind,
  required List<ImportIssue> issues,
  required bool acceptIncomplete,
}) {
  const alwaysBlockingCodes = <String>{
    'already_imported',
    'duplicate_schedule_claim',
    'before_account_opening',
    'tieout_overflow',
  };
  const incompleteCodes = <String>{
    'tieout_unavailable',
    'continuity_gap',
    'tieout_mismatch',
  };
  final blockedAlways = issues.any(
    (issue) => issue.blocking && alwaysBlockingCodes.contains(issue.code),
  );
  if (blockedAlways) {
    return GateOutcome(
      gate1: gate1,
      continuityDifference: continuityDifference,
      closingDifference: closingDifference,
      ledgerOnlyEntryIds: ledgerOnlyEntryIds,
      canCommit: false,
      openingChange: openingChange,
      openingChangeKind: openingChangeKind,
      issues: issues,
    );
  }
  final needsIncompleteAcceptance =
      gate1.status == ReconciliationStatus.incomplete ||
      issues.any(
        (issue) => issue.blocking && incompleteCodes.contains(issue.code),
      );
  if (needsIncompleteAcceptance) {
    return GateOutcome(
      gate1: gate1,
      continuityDifference: continuityDifference,
      closingDifference: closingDifference,
      ledgerOnlyEntryIds: ledgerOnlyEntryIds,
      canCommit: acceptIncomplete,
      label: acceptIncomplete ? 'acceptedIncomplete' : null,
      openingChange: openingChange,
      openingChangeKind: openingChangeKind,
      issues: issues,
    );
  }
  return GateOutcome(
    gate1: gate1,
    continuityDifference: continuityDifference,
    closingDifference: closingDifference,
    ledgerOnlyEntryIds: ledgerOnlyEntryIds,
    canCommit: true,
    label: 'reconciled',
    openingChange: openingChange,
    openingChangeKind: openingChangeKind,
    issues: issues,
  );
}

BigInt _toLedgerPaise(Money value, bool isCard) {
  final paise = BigInt.from(value.paise);
  return isCard ? -paise : paise;
}

void _addOverflow(List<ImportIssue> issues) {
  if (!issues.any((issue) => issue.code == 'tieout_overflow')) {
    issues.add(
      const ImportIssue(
        'tieout_overflow',
        'Tie-out calculation exceeds the signed 64-bit money range.',
      ),
    );
  }
}

bool _fitsMoney(BigInt value) =>
    value >= -(BigInt.one << 63) && value < (BigInt.one << 63);
