import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'period.dart';
import 'report_errors.dart';

/// One grouped ledger row: the sum and count of entries sharing a group key.
final class LedgerFact {
  /// Creates a fact; throws [ArgumentError] on blank ids, a non-positive
  /// amount or a count below one.
  LedgerFact({
    required this.accountId,
    required this.accountType,
    required this.kind,
    required this.direction,
    this.categoryId,
    this.incomeSourceId,
    required this.month,
    required this.amount,
    required this.count,
  }) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'Must not be blank');
    }
    _requireNullOrNonblank(categoryId, 'categoryId');
    _requireNullOrNonblank(incomeSourceId, 'incomeSourceId');
    if (!amount.isPositive) {
      throw ArgumentError.value(amount.paise, 'amount', 'Must be positive');
    }
    if (count < 1) {
      throw ArgumentError.value(count, 'count', 'Must be at least 1');
    }
  }

  /// The account the entries belong to.
  final String accountId;

  /// The type of that account.
  final AccountType accountType;

  /// The entry kind.
  final TransactionKind kind;

  /// Debit or credit.
  final EntryDirection direction;

  /// The category, if any.
  final String? categoryId;

  /// The income source, if any.
  final String? incomeSourceId;

  /// The calendar month of the entries.
  final YearMonth month;

  /// The group's sum (always positive).
  final Money amount;

  /// The group's number of entries.
  final int count;

  /// Credit → [amount], debit → `-amount`.
  Money get signedAmount =>
      direction == EntryDirection.credit ? amount : -amount;

  /// Every field except [amount] and [count].
  Object get _key => (
    accountId,
    accountType,
    kind,
    direction,
    categoryId,
    incomeSourceId,
    month,
  );
}

/// An immutable, deterministically ordered set of facts for one period.
final class FactSet {
  /// Creates a set; throws [ArgumentError] if a fact's month is outside
  /// [period] or two facts share a group key.
  factory FactSet({
    required ReportPeriod period,
    required Iterable<LedgerFact> facts,
  }) {
    final keys = <Object>{};
    final sorted = facts.toList();
    for (final fact in sorted) {
      if (!_hasMonth(period, fact.month)) {
        throw ArgumentError.value(fact.month, 'facts', 'Month outside period');
      }
      if (!keys.add(fact._key)) {
        throw ArgumentError.value(fact.month, 'facts', 'Duplicate group key');
      }
    }
    sorted.sort(_compareFacts);
    return FactSet._(period, List.unmodifiable(sorted));
  }

  FactSet._(this.period, this.facts);

  /// The period the facts cover.
  final ReportPeriod period;

  /// The facts, unmodifiable and sorted.
  final List<LedgerFact> facts;

  /// The facts of [month], with the period clamped to that month.
  FactSet inMonth(YearMonth month) {
    if (!_hasMonth(period, month)) {
      throw ArgumentError.value(month, 'month', 'Outside the period');
    }
    final from = period.from.isAfter(month.firstDay)
        ? period.from
        : month.firstDay;
    final to = period.to.isBefore(month.lastDay) ? period.to : month.lastDay;
    return FactSet._(
      ReportPeriod.custom(from, to),
      List.unmodifiable(facts.where((fact) => fact.month == month)),
    );
  }

  /// Number of unclassified entries in the set.
  int get unclassifiedCount {
    var total = 0;
    for (final fact in facts) {
      if (fact.kind == TransactionKind.unclassified) total += fact.count;
    }
    return total;
  }

  /// Credits − debits of the facts matching [test] (all when null).
  Money signedTotal([bool Function(LedgerFact fact)? test]) {
    final matching = test == null ? facts : facts.where(test);
    return reportSum(matching.map((fact) => fact.signedAmount));
  }
}

/// The Income & Expenditure / balances-identity line one entry kind feeds.
enum LedgerLine {
  income,
  expenditure,
  reimbursement,
  adjustment,
  unclassified,
  movement,
  investment,
}

/// Maps every entry kind to exactly one [LedgerLine].
LedgerLine ledgerLineOf(TransactionKind kind) => switch (kind) {
  TransactionKind.income => LedgerLine.income,
  TransactionKind.expense => LedgerLine.expenditure,
  TransactionKind.refund => LedgerLine.expenditure,
  TransactionKind.reimbursement => LedgerLine.reimbursement,
  TransactionKind.adjustment => LedgerLine.adjustment,
  TransactionKind.unclassified => LedgerLine.unclassified,
  TransactionKind.transfer => LedgerLine.movement,
  TransactionKind.cardPayment => LedgerLine.movement,
  TransactionKind.investment => LedgerLine.investment,
};

/// Exact sum of [amounts]; throws [ReportException] on 64-bit overflow.
Money reportSum(Iterable<Money> amounts) {
  try {
    return amounts.total;
  } on RangeError {
    throw const ReportException(ReportErrorCode.overflow);
  }
}

/// Summands whose exact sum is `-value` (for [reportSum]); never throws,
/// since `-minimum` does not fit in 64 bits.
List<Money> negatedSummands(Money value) =>
    value.isNegative ? [-(value + const Money(1)), const Money(1)] : [-value];

bool _hasMonth(ReportPeriod period, YearMonth month) =>
    !month.isBefore(period.from.yearMonth) &&
    !month.isAfter(period.to.yearMonth);

int _compareFacts(LedgerFact a, LedgerFact b) {
  var c = a.month.compareTo(b.month);
  if (c != 0) return c;
  c = a.accountId.compareTo(b.accountId);
  if (c != 0) return c;
  c = a.kind.index.compareTo(b.kind.index);
  if (c != 0) return c;
  c = a.direction.index.compareTo(b.direction.index);
  if (c != 0) return c;
  c = _compareNullFirst(a.categoryId, b.categoryId);
  if (c != 0) return c;
  c = _compareNullFirst(a.incomeSourceId, b.incomeSourceId);
  if (c != 0) return c;
  // Full tie-breaker so the order never depends on input order.
  return a.accountType.index.compareTo(b.accountType.index);
}

int _compareNullFirst(String? a, String? b) {
  if (a == null) return b == null ? 0 : -1;
  if (b == null) return 1;
  return a.compareTo(b);
}

void _requireNullOrNonblank(String? value, String name) {
  if (value != null && value.trim().isEmpty) {
    throw ArgumentError.value(value, name, 'Must not be blank');
  }
}
