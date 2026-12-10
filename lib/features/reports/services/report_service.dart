import '../../../core/common/clock.dart';
import '../../imports/data/import_repository.dart';
import '../../imports/services/coverage.dart';
import '../data/report_queries.dart';
import '../domain/balance_change.dart';
import '../domain/balances.dart';
import '../domain/cash_flow.dart';
import '../domain/facts.dart';
import '../domain/flags.dart';
import '../domain/income_expenditure.dart';
import '../domain/period.dart';
import 'statement_gaps.dart';

/// Produces the Income & Expenditure and balance-change statements, with
/// their flags, from one consistent read of the ledger.
final class ReportService {
  /// Creates the service; "today" for the statement flags comes from [clock].
  ReportService({
    required ReportQueries queries,
    required ImportRepository imports,
    required Clock clock,
  }) : _queries = queries,
       _imports = imports,
       _clock = clock;

  final ReportQueries _queries;
  final ImportRepository _imports;
  final Clock _clock;

  /// The Income & Expenditure statement of [period].
  Future<IncomeExpenditure> incomeExpenditure(ReportPeriod period) =>
      _queries.snapshot(() async {
        final read = await _read(period);
        return buildIncomeExpenditure(read.facts, read.flags);
      });

  /// The account-balances change statement of [period].
  Future<BalanceChange> balanceChange(ReportPeriod period) =>
      _queries.snapshot(() async {
        final read = await _read(period);
        return buildBalanceChange(
          incomeExpenditure: buildIncomeExpenditure(read.facts, read.flags),
          facts: read.facts,
          transit: read.transit,
          balances: read.balances,
        );
      });

  /// The cash-flow statement of [period] for the cash accounts.
  Future<CashFlow> cashFlow(ReportPeriod period) => _queries.snapshot(() async {
    final read = await _read(period);
    final legs = await _queries.cashTransferLegs(period);
    return buildCashFlow(
      facts: read.facts,
      transferLegs: legs,
      balances: [
        for (final balance in read.balances)
          if (isCashAccount(balance.accountType)) balance,
      ],
      flags: read.flags,
    );
  });

  /// The statement flags of [period].
  Future<ReportFlags> flags(ReportPeriod period) =>
      _queries.snapshot(() async => (await _read(period)).flags);

  /// Every read of one statement; call inside [ReportQueries.snapshot].
  Future<_Read> _read(ReportPeriod period) async {
    final facts = await _queries.facts(period);
    final transit = await _queries.movementsInTransit(period);
    final balances = await _queries.balances(period);
    final grid = await _imports.coverageGrid(
      firstMonth: period.from,
      lastMonth: period.to,
    );
    return (
      facts: facts,
      transit: transit,
      balances: balances,
      flags: _flags(facts, transit, balances, grid),
    );
  }

  ReportFlags _flags(
    FactSet facts,
    FactSet transit,
    List<PeriodBalance> balances,
    CoverageGrid grid,
  ) {
    final openingDates = {
      for (final balance in balances) balance.accountId: balance.openingDate,
    };
    final gaps = statementGaps(
      grid: grid,
      openingDates: openingDates,
      today: _clock.today(),
    );
    return ReportFlags(
      unclassifiedCount: facts.unclassifiedCount,
      incompleteStatementMonths: gaps.incomplete,
      missingStatementMonths: gaps.missing,
      inTransit: !transit.signedTotal().isZero,
    );
  }
}

typedef _Read = ({
  FactSet facts,
  FactSet transit,
  List<PeriodBalance> balances,
  ReportFlags flags,
});
