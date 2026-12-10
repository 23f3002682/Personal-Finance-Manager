import '../../../core/money/money.dart';
import '../../reports/domain/report_errors.dart';

/// How a month's actual spending stands against its plan (D-065 c).
enum BudgetStatus { none, ok, warning, over }

/// The share of the plan, in percent, from which a line is a warning.
const budgetWarningPercent = 80;

/// The status of [actual] against [planned]; throws [ArgumentError] when
/// [planned] is negative.
BudgetStatus budgetStatus({required Money planned, required Money actual}) {
  _requireNotNegative(planned);
  final plan = BigInt.from(planned.paise);
  final spent = BigInt.from(actual.paise);
  // Net refunds have no meaningful status, whatever the plan.
  if (spent.isNegative) return BudgetStatus.none;
  if (plan == BigInt.zero) {
    return spent > BigInt.zero ? BudgetStatus.over : BudgetStatus.none;
  }
  if (spent >= plan) return BudgetStatus.over;
  if (spent * BigInt.from(100) >= plan * BigInt.from(budgetWarningPercent)) {
    return BudgetStatus.warning;
  }
  return BudgetStatus.ok;
}

/// [actual] as basis points of [planned], half away from zero; null when
/// [planned] is zero. Throws [ArgumentError] when [planned] is negative and
/// [ReportException] when the result does not fit in 64 bits.
int? usedBp({required Money planned, required Money actual}) {
  _requireNotNegative(planned);
  if (planned.isZero) return null;
  final base = BigInt.from(planned.paise);
  final scaled = BigInt.from(actual.paise) * BigInt.from(10000);
  var result = scaled ~/ base;
  // `~/` truncates; the remainder carries the numerator's sign.
  if (scaled.remainder(base).abs() * BigInt.two >= base) {
    result += scaled.isNegative ? -BigInt.one : BigInt.one;
  }
  if (!result.isValidInt) {
    throw const ReportException(ReportErrorCode.overflow);
  }
  return result.toInt();
}

void _requireNotNegative(Money planned) {
  if (planned.isNegative) {
    throw ArgumentError('Planned amount must not be negative');
  }
}
