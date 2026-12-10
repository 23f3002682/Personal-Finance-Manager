import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'facts.dart';
import 'flags.dart';
import 'period.dart';

/// Income of one (income source, category) pair across accounts and months.
final class IncomeLine {
  /// Creates a line.
  const IncomeLine({
    required this.incomeSourceId,
    required this.categoryId,
    required this.amount,
    required this.count,
  });

  /// The income source, if any.
  final String? incomeSourceId;

  /// The category, if any.
  final String? categoryId;

  /// Total income of the pair.
  final Money amount;

  /// Number of income entries.
  final int count;
}

/// Expenditure of one category: expenses − refunds, possibly zero or negative.
final class ExpenditureLine {
  /// Creates a line.
  const ExpenditureLine({
    required this.categoryId,
    required this.amount,
    required this.expenseCount,
    required this.refundCount,
  });

  /// The entry's own category (no roll-up to the parent), if any.
  final String? categoryId;

  /// Expenses − refunds of the category.
  final Money amount;

  /// Number of expense entries.
  final int expenseCount;

  /// Number of refund entries.
  final int refundCount;
}

/// The Income & Expenditure statement of one period (design §4.1).
final class IncomeExpenditure {
  /// Creates a statement; the line lists are copied unmodifiable.
  IncomeExpenditure({
    required this.period,
    required List<IncomeLine> incomeLines,
    required this.income,
    required List<ExpenditureLine> expenditureLines,
    required this.expenditure,
    required this.reimbursements,
    required this.reimbursementCount,
    required this.saved,
    required this.flags,
  }) : incomeLines = List.unmodifiable(incomeLines),
       expenditureLines = List.unmodifiable(expenditureLines);

  /// The period the statement covers.
  final ReportPeriod period;

  /// Income by source then category, nulls last.
  final List<IncomeLine> incomeLines;

  /// Total income.
  final Money income;

  /// Expenditure by category, null last.
  final List<ExpenditureLine> expenditureLines;

  /// Total expenditure (purchases view).
  final Money expenditure;

  /// Reimbursements received (neither income nor expenditure).
  final Money reimbursements;

  /// Number of reimbursement entries.
  final int reimbursementCount;

  /// Income − expenditure + reimbursements.
  final Money saved;

  /// Quality flags of the figures.
  final ReportFlags flags;
}

/// Builds the Income & Expenditure statement of [facts] carrying [flags].
IncomeExpenditure buildIncomeExpenditure(FactSet facts, ReportFlags flags) {
  final income = <(String?, String?), _Group>{};
  final expenditure = <String?, _Group>{};
  final reimbursements = _Group();
  for (final fact in facts.facts) {
    switch (ledgerLineOf(fact.kind)) {
      case LedgerLine.income:
        income
            .putIfAbsent((fact.incomeSourceId, fact.categoryId), _Group.new)
            .add(fact.amount, fact.count);
      case LedgerLine.expenditure:
        final group = expenditure.putIfAbsent(fact.categoryId, _Group.new);
        if (fact.kind == TransactionKind.expense) {
          group.add(fact.amount, fact.count);
        } else if (fact.kind == TransactionKind.refund) {
          group.add(-fact.amount, 0, fact.count);
        } else {
          throw StateError('Invalid report row');
        }
      case LedgerLine.reimbursement:
        reimbursements.add(fact.amount, fact.count);
      case LedgerLine.adjustment:
      case LedgerLine.unclassified:
      case LedgerLine.movement:
      case LedgerLine.investment:
        break;
    }
  }

  final incomeKeys = income.keys.toList()
    ..sort((a, b) {
      final c = _compareNullLast(a.$1, b.$1);
      return c != 0 ? c : _compareNullLast(a.$2, b.$2);
    });
  final incomeLines = [
    for (final key in incomeKeys)
      IncomeLine(
        incomeSourceId: key.$1,
        categoryId: key.$2,
        amount: income[key]!.total,
        count: income[key]!.count,
      ),
  ];
  final categoryKeys = expenditure.keys.toList()..sort(_compareNullLast);
  final expenditureLines = [
    for (final key in categoryKeys)
      ExpenditureLine(
        categoryId: key,
        amount: expenditure[key]!.total,
        expenseCount: expenditure[key]!.count,
        refundCount: expenditure[key]!.refundCount,
      ),
  ];

  final incomeTotal = reportSum(incomeLines.map((line) => line.amount));
  final expenditureTotal = reportSum(
    expenditureLines.map((line) => line.amount),
  );
  final reimbursementTotal = reimbursements.total;
  return IncomeExpenditure(
    period: facts.period,
    incomeLines: incomeLines,
    income: incomeTotal,
    expenditureLines: expenditureLines,
    expenditure: expenditureTotal,
    reimbursements: reimbursementTotal,
    reimbursementCount: reimbursements.count,
    saved: reportSum([
      incomeTotal,
      ...negatedSummands(expenditureTotal),
      reimbursementTotal,
    ]),
    flags: flags,
  );
}

/// Collects amounts and counts of one line; sums lazily via [reportSum].
final class _Group {
  final List<Money> _amounts = [];
  int count = 0;
  int refundCount = 0;

  void add(Money amount, int entries, [int refunds = 0]) {
    _amounts.add(amount);
    count += entries;
    refundCount += refunds;
  }

  Money get total => reportSum(_amounts);
}

int _compareNullLast(String? a, String? b) {
  if (a == null) return b == null ? 0 : 1;
  if (b == null) return -1;
  return a.compareTo(b);
}
