import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/networth/domain/close_record.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';

/// Synthetic `networth_snapshots` rows (TASK-118). Invented amounts only.
///
/// Deterministic: the first `min(months, 3)` months from 2021-04, one per
/// state: (1) clean, (2) a card liability with a missing statement month,
/// (3) unknown values. Rows omit `owner_id`.
List<Map<String, Object?>> syntheticCloseRecords({required int months}) {
  final totals = [
    CloseTotals(
      date: LocalDate(2021, 4, 30),
      accountAssets: const Money(10000000),
      liabilities: Money.zero,
      investments: const Money(2500000),
      totalAssets: const Money(12500000),
      netWorth: const Money(12500000),
      assetsByAccountType: {AccountType.bank: const Money(10000000)},
      liabilitiesByAccountType: const {},
      investmentsByCategory: {'syn-icat-equity': const Money(2500000)},
      categoriesWithUnknown: const [],
      investmentsAsOf: LocalDate(2021, 4, 30),
      flags: ReportFlags(),
    ),
    CloseTotals(
      date: LocalDate(2021, 5, 31),
      accountAssets: const Money(12000000),
      liabilities: const Money(300000),
      investments: Money.zero,
      totalAssets: const Money(12000000),
      netWorth: const Money(11700000),
      assetsByAccountType: {AccountType.bank: const Money(12000000)},
      liabilitiesByAccountType: {AccountType.creditCard: const Money(300000)},
      investmentsByCategory: const {},
      categoriesWithUnknown: const [],
      investmentsAsOf: null,
      flags: ReportFlags(missingStatementMonths: 1),
    ),
    CloseTotals(
      date: LocalDate(2021, 6, 30),
      accountAssets: const Money(9000000),
      liabilities: Money.zero,
      investments: const Money(5000000),
      totalAssets: const Money(14000000),
      netWorth: const Money(14000000),
      assetsByAccountType: {AccountType.bank: const Money(9000000)},
      liabilitiesByAccountType: const {},
      investmentsByCategory: {'syn-icat-equity': const Money(5000000)},
      categoriesWithUnknown: const ['syn-icat-gold'],
      investmentsAsOf: LocalDate(2021, 6, 15),
      flags: ReportFlags(unknownValues: true),
    ),
  ];
  return [
    for (final t in totals.take(months < 3 ? months : 3))
      {
        'month': t.date.yearMonth.toIso(),
        'totals_json': t.encode(),
        'closed_at': '${t.date.addDays(2).toIso()}T10:00:00.000Z',
      },
  ];
}
