import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import '../domain/statement_models.dart';
import 'statement_values.dart';

/// Internal common validation for mapped CSV cells and positioned table cells.
ParsedRow statementRow(
  Map<String, String> cells, {
  required int ordinal,
  required bool separateAmounts,
  DateOrder dateOrder = DateOrder.dayFirst,
  int? twoDigitYearCentury,
  bool dateHasTime = false,
  EntryDirection? unsignedAmountMeans,
  int? sourcePage,
  int? sourceLine,
  List<ImportIssue> extraIssues = const [],
  StatementType statementType = StatementType.bank,
}) {
  // D-056f: on card rows minus/parentheses mean credit; balances keep the sign.
  final card = statementType == StatementType.creditCard;
  final issues = <ImportIssue>[...extraIssues];
  void problem(String code, String message, {bool blocking = true}) => issues
      .add(ImportIssue(code, message, rowOrdinal: ordinal, blocking: blocking));
  String cell(String name) => (cells[name] ?? '').trim();
  final date = parseStatementDate(
    cell('date'),
    order: dateOrder,
    twoDigitYearCentury: twoDigitYearCentury,
    allowTrailingTime: dateHasTime,
  );
  if (date == null) {
    problem('invalid_date', 'Date is missing, ambiguous or unsupported.');
  }
  final narration = cell('narration');
  if (narration.isEmpty) problem('invalid_narration', 'Narration is missing.');
  final balanceText = cell('balance');
  final balance = balanceText.isEmpty
      ? null
      : parseStatementAmount(balanceText)?.value;
  final hasNoAmountText =
      cell('debit').isEmpty && cell('credit').isEmpty && cell('amount').isEmpty;
  Money? amount;
  EntryDirection? direction;
  var isInfoRow = false;
  if (hasNoAmountText && balance != null) {
    isInfoRow = true;
    problem('balance_only', 'Balance-only information row.', blocking: false);
  } else if (separateAmounts) {
    final debitText = cell('debit');
    final creditText = cell('credit');
    final debit = debitText.isEmpty
        ? null
        : parseStatementAmount(debitText, creditCardRow: card);
    final credit = creditText.isEmpty
        ? null
        : parseStatementAmount(creditText, creditCardRow: card);
    final invalid =
        (debitText.isNotEmpty && debit == null) ||
        (creditText.isNotEmpty && credit == null) ||
        (debit != null &&
            (debit.value.isNegative ||
                debit.direction == EntryDirection.credit)) ||
        (credit != null &&
            (credit.value.isNegative ||
                credit.direction == EntryDirection.debit));
    final hasDebit = debit != null && debit.value.isPositive;
    final hasCredit = credit != null && credit.value.isPositive;
    final hasZero =
        (debit != null && debit.value.isZero) ||
        (credit != null && credit.value.isZero);
    if (!invalid && !hasDebit && !hasCredit && hasZero) {
      isInfoRow = true;
      problem('zero_amount', 'Zero-amount information row.', blocking: false);
    } else if (invalid || hasDebit == hasCredit) {
      problem(
        'invalid_amount',
        'Exactly one positive debit or credit cell is required.',
      );
    } else {
      amount = hasDebit ? debit.value : credit!.value;
      direction = hasDebit ? EntryDirection.debit : EntryDirection.credit;
    }
  } else {
    final parsed = parseStatementAmount(cell('amount'), creditCardRow: card);
    if (parsed == null) {
      problem('invalid_amount', 'A nonzero INR amount is required.');
    } else if (parsed.value.isZero) {
      isInfoRow = true;
      problem('zero_amount', 'Zero-amount information row.', blocking: false);
    } else {
      try {
        amount = parsed.value.abs();
        direction = parsed.direction;
      } on RangeError {
        problem(
          'invalid_amount',
          'The positive amount exceeds the supported range.',
        );
      }
    }
  }
  if (!isInfoRow) {
    final directionText = cell('direction').toLowerCase();
    if (directionText.isNotEmpty) {
      final explicit = switch (directionText) {
        'dr' || 'debit' => EntryDirection.debit,
        'cr' || 'credit' => EntryDirection.credit,
        _ => null,
      };
      if (explicit == null || (direction != null && direction != explicit)) {
        problem(
          'contradictory_direction',
          'Direction is unsupported or contradicts the amount.',
        );
        direction = null;
      } else {
        direction = explicit;
      }
    } else if (!separateAmounts &&
        amount != null &&
        direction == null &&
        unsignedAmountMeans != null) {
      direction = unsignedAmountMeans;
    }
    if (amount != null &&
        direction == null &&
        !issues.any((i) => i.code == 'contradictory_direction')) {
      problem(
        'ambiguous_direction',
        'An unsigned amount needs an explicit debit/credit direction.',
      );
    }
  }
  if (balanceText.isNotEmpty && balance == null) {
    problem(
      'invalid_balance',
      'Running balance is not a supported INR amount.',
    );
  }
  return ParsedRow(
    ordinal: ordinal,
    narration: narration,
    date: date,
    amount: amount,
    direction: direction,
    reference: cell('reference').isEmpty ? null : cell('reference'),
    runningBalance: balance,
    sourcePage: sourcePage,
    sourceLine: sourceLine,
    raw: cells,
    issues: issues,
  );
}

List<ParsedRow> orderStatementRows(
  List<ParsedRow> rows, {
  required bool newestFirst,
}) {
  final ordered = newestFirst ? rows.reversed.toList() : rows;
  return [
    for (var i = 0; i < ordered.length; i++)
      ParsedRow(
        ordinal: i,
        narration: ordered[i].narration,
        date: ordered[i].date,
        amount: ordered[i].amount,
        direction: ordered[i].direction,
        reference: ordered[i].reference,
        runningBalance: ordered[i].runningBalance,
        sourcePage: ordered[i].sourcePage,
        sourceLine: ordered[i].sourceLine,
        raw: ordered[i].raw,
        issues: [
          for (final issue in ordered[i].issues)
            ImportIssue(
              issue.code,
              issue.message,
              rowOrdinal: i,
              blocking: issue.blocking,
            ),
        ],
      ),
  ];
}

/// Explicit metadata wins, but contradictory printed evidence always blocks.
class StatementMetadataCollector {
  StatementMetadataCollector(this.explicit);
  final StatementMetadata explicit;
  final issues = <ImportIssue>[];
  final _found = <String, Money>{};
  final _conflicted = <String>{};

  void add(String field, Money value) {
    final previous = _found[field];
    if (previous != null && previous.paise != value.paise) {
      _conflicted.add(field);
      issues.add(
        ImportIssue(
          'contradictory_metadata',
          'Printed $field values disagree.',
        ),
      );
    }
    _found.putIfAbsent(field, () => value);
  }

  StatementMetadata finish() {
    Money? resolve(String key, Money? supplied) {
      final found = _found[key];
      if (supplied != null && found != null && supplied.paise != found.paise) {
        issues.add(
          ImportIssue(
            'contradictory_metadata',
            'Explicit and printed $key disagree.',
          ),
        );
      }
      return supplied ?? (_conflicted.contains(key) ? null : found);
    }

    return StatementMetadata(
      type: explicit.type,
      openingBalance: resolve('openingBalance', explicit.openingBalance),
      closingBalance: resolve('closingBalance', explicit.closingBalance),
      totalDebits: resolve('totalDebits', explicit.totalDebits),
      totalCredits: resolve('totalCredits', explicit.totalCredits),
      periodStart: explicit.periodStart,
      periodEnd: explicit.periodEnd,
    );
  }
}
