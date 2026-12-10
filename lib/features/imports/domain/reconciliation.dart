import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'statement_models.dart';

enum ReconciliationStatus { reconciled, incomplete, mismatch }

final class ReconciliationResult {
  ReconciliationResult({
    required this.status,
    required List<ImportIssue> issues,
    this.expectedClosing,
  }) : issues = List.unmodifiable(issues);

  final ReconciliationStatus status;
  final List<ImportIssue> issues;
  final Money? expectedClosing;
  bool get isReconciled => status == ReconciliationStatus.reconciled;
}

/// Checks extracted evidence without inventing opening balances or coverage.
/// Missing evidence is incomplete; contradictory evidence takes precedence.
ReconciliationResult reconcileStatement(ParsedStatement statement) {
  final metadata = statement.metadata;
  final canMarkEmpty = _canMarkEmptyStatement(statement);
  final issues = <ImportIssue>[
    for (final issue in statement.issues)
      if (canMarkEmpty && issue.code == 'no_rows')
        const ImportIssue(
          'empty_statement',
          'No transactions in this period.',
          blocking: false,
        )
      else
        issue,
  ];
  var incomplete = issues.any(
    (issue) => issue.blocking && issue.code != 'contradictory_metadata',
  );
  var mismatch = issues.any(
    (issue) => issue.blocking && issue.code == 'contradictory_metadata',
  );
  var hasTotalOrBalanceMismatch = false;
  final deferredIssues = <({String code, String message, int ordinal})>[];

  void report(
    String code,
    String message, {
    int? ordinal,
    bool missing = false,
  }) {
    issues.add(ImportIssue(code, message, rowOrdinal: ordinal));
    if (missing) {
      incomplete = true;
    } else {
      mismatch = true;
    }
  }

  _checkMetadata(metadata, report);

  var debits = BigInt.zero;
  var credits = BigInt.zero;
  var completeAmounts = true;
  LocalDate? previousDate;
  for (var index = 0; index < statement.rows.length; index++) {
    final row = statement.rows[index];
    issues.addAll(
      row.issues.map(
        (issue) => ImportIssue(
          issue.code,
          issue.message,
          rowOrdinal: row.ordinal,
          blocking: issue.blocking,
        ),
      ),
    );
    if (row.issues.any((issue) => issue.blocking)) incomplete = true;
    if (row.ordinal != index) {
      report(
        'row_order',
        'Rows must have consecutive chronological ordinals starting at zero.',
        ordinal: row.ordinal,
      );
    }
    final date = row.date;
    if (date == null) {
      report(
        'missing_date',
        'Transaction date is missing.',
        ordinal: row.ordinal,
        missing: true,
      );
    } else {
      if (previousDate != null && date.isBefore(previousDate)) {
        deferredIssues.add((
          code: 'date_order',
          message: 'Transaction dates are not chronological.',
          ordinal: row.ordinal,
        ));
      }
      previousDate = date;
      if ((metadata.periodStart != null &&
              date.isBefore(metadata.periodStart!)) ||
          (metadata.periodEnd != null && date.isAfter(metadata.periodEnd!))) {
        deferredIssues.add((
          code: 'outside_period',
          message: 'Transaction date is outside the declared statement period.',
          ordinal: row.ordinal,
        ));
      }
    }
    if (!_isInformationRow(row)) {
      if (row.amount == null || row.direction == null) {
        completeAmounts = false;
        report(
          'missing_amount_direction',
          'A positive amount and debit/credit direction are required.',
          ordinal: row.ordinal,
          missing: true,
        );
      } else if (!row.amount!.isPositive) {
        completeAmounts = false;
        report(
          'invalid_amount',
          'Transaction amount must be positive.',
          ordinal: row.ordinal,
        );
      } else if (row.direction == EntryDirection.debit) {
        debits += BigInt.from(row.amount!.paise);
      } else {
        credits += BigInt.from(row.amount!.paise);
      }
    }
  }

  void checkTotal(Money? declared, BigInt actual, String name) {
    if (declared == null) return;
    if (declared.isNegative) {
      report(
        'invalid_${name}_total',
        'Declared $name total must not be negative.',
      );
    } else if (completeAmounts && BigInt.from(declared.paise) != actual) {
      hasTotalOrBalanceMismatch = true;
      report(
        '${name}_total_mismatch',
        'Declared $name total does not match the rows.',
      );
    }
  }

  checkTotal(metadata.totalDebits, debits, 'debit');
  checkTotal(metadata.totalCredits, credits, 'credit');
  final card = metadata.type == StatementType.creditCard;
  final net = card ? debits - credits : credits - debits;
  Money? expectedClosing;
  if (metadata.openingBalance != null && completeAmounts) {
    final expected = BigInt.from(metadata.openingBalance!.paise) + net;
    if (!_fitsMoney(expected)) {
      report(
        'closing_overflow',
        'Expected closing balance exceeds the signed 64-bit money range.',
      );
    } else {
      expectedClosing = Money(expected.toInt());
    }
    if (metadata.closingBalance != null &&
        expected != BigInt.from(metadata.closingBalance!.paise)) {
      report(
        'closing_mismatch',
        'Opening balance and row totals do not reconcile to closing balance.',
      );
    }
  }

  // Check every supplied checkpoint in statement order against the previous
  // supplied checkpoint, including intervening rows with no balance. The first
  // needs an opening balance; using it as a later checkpoint does not establish
  // that opening.
  BigInt? running = metadata.openingBalance == null
      ? null
      : BigInt.from(metadata.openingBalance!.paise);
  for (final row in statement.rows) {
    final isInfo = _isInformationRow(row);
    final blocksBaseline =
        row.date == null ||
        row.issues.any((issue) => issue.blocking) ||
        (!isInfo &&
            (row.amount == null ||
                !row.amount!.isPositive ||
                row.direction == null));
    if (blocksBaseline) {
      running = null;
    } else if (!isInfo && running != null) {
      final amount = BigInt.from(row.amount!.paise);
      final increases = card
          ? row.direction == EntryDirection.debit
          : row.direction == EntryDirection.credit;
      running += increases ? amount : -amount;
    }
    if (row.runningBalance != null) {
      if (running == null) {
        report(
          'missing_running_baseline',
          'This running balance has no verifiable preceding balance.',
          ordinal: row.ordinal,
          missing: true,
        );
      } else {
        if (!_fitsMoney(running)) {
          report(
            'running_overflow',
            'Expected running balance exceeds the signed 64-bit money range.',
            ordinal: row.ordinal,
          );
        }
        if (running != BigInt.from(row.runningBalance!.paise)) {
          hasTotalOrBalanceMismatch = true;
          report(
            'running_balance_mismatch',
            'Running balance does not match the preceding balance and row movements.',
            ordinal: row.ordinal,
          );
        }
      }
      running = row.date == null
          ? null
          : BigInt.from(row.runningBalance!.paise);
    }
  }

  if (running != null &&
      metadata.closingBalance != null &&
      running != BigInt.from(metadata.closingBalance!.paise)) {
    hasTotalOrBalanceMismatch = true;
    report(
      'running_closing_mismatch',
      'The final running balance and subsequent movements disagree with closing balance.',
      ordinal: statement.rows.isEmpty ? null : statement.rows.last.ordinal,
    );
  }

  final independentCheckPassed =
      metadata.openingBalance != null &&
      metadata.closingBalance != null &&
      completeAmounts &&
      expectedClosing != null &&
      expectedClosing == metadata.closingBalance &&
      !hasTotalOrBalanceMismatch;

  for (final deferred in deferredIssues) {
    if (independentCheckPassed) {
      issues.add(
        ImportIssue(
          deferred.code,
          deferred.message,
          rowOrdinal: deferred.ordinal,
          blocking: false,
        ),
      );
    } else {
      report(deferred.code, deferred.message, ordinal: deferred.ordinal);
    }
  }

  return ReconciliationResult(
    status: mismatch
        ? ReconciliationStatus.mismatch
        : incomplete
        ? ReconciliationStatus.incomplete
        : ReconciliationStatus.reconciled,
    issues: issues,
    expectedClosing: expectedClosing,
  );
}

void _checkMetadata(
  StatementMetadata metadata,
  void Function(String code, String message, {int? ordinal, bool missing})
  report,
) {
  if (metadata.openingBalance == null) {
    report(
      'missing_opening',
      'Opening balance is not provided.',
      missing: true,
    );
  }
  if (metadata.closingBalance == null) {
    report(
      'missing_closing',
      'Closing balance is not provided.',
      missing: true,
    );
  }
  if (metadata.periodStart == null || metadata.periodEnd == null) {
    report(
      'missing_period',
      'Both statement period boundaries are required.',
      missing: true,
    );
  }
  if (metadata.periodStart != null &&
      metadata.periodEnd != null &&
      metadata.periodStart!.isAfter(metadata.periodEnd!)) {
    report('invalid_period', 'Statement period starts after it ends.');
  }
}

bool _canMarkEmptyStatement(ParsedStatement statement) {
  final metadata = statement.metadata;
  return statement.rows.isEmpty &&
      metadata.openingBalance != null &&
      metadata.closingBalance != null &&
      metadata.openingBalance == metadata.closingBalance &&
      metadata.periodStart != null &&
      metadata.periodEnd != null &&
      !metadata.periodStart!.isAfter(metadata.periodEnd!);
}

bool _isInformationRow(ParsedRow row) =>
    row.amount == null &&
    row.issues.any(
      (issue) =>
          !issue.blocking &&
          (issue.code == 'zero_amount' || issue.code == 'balance_only'),
    );

bool _fitsMoney(BigInt value) =>
    value >= -(BigInt.one << 63) && value < (BigInt.one << 63);
