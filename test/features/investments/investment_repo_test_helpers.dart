import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// An in-memory database, a fixed clock, sequential ids and the repository.
final class RepoFixture {
  RepoFixture._(this.db, this.clock, this.ids, this.repo);

  /// Seeds the 15 default categories.
  static Future<RepoFixture> create() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedInstrumentCategories(db);
    final clock = FixedClock(DateTime.utc(2026, 11, 20, 10));
    final ids = SequentialIdGenerator(prefix: 'inv');
    return RepoFixture._(
      db,
      clock,
      ids,
      InvestmentRepository(database: db, clock: clock, ids: ids),
    );
  }

  final AppDatabase db;
  final FixedClock clock;
  final SequentialIdGenerator ids;
  final InvestmentRepository repo;

  /// A synthetic instrument with [method] in the default category 'other_investments'.
  Future<Instrument> instrument(
    ValuationMethod method, {
    String name = 'Synthetic Instrument',
    String? isin,
    String? amfiCode,
    String categoryId = 'other_investments',
  }) => repo.createInstrument(
    categoryId: categoryId,
    name: name,
    isin: isin,
    amfiCode: amfiCode,
    valuationMethod: method,
  );

  /// A holding opened 2026-01-01 on a new instrument of [method]; FD terms are
  /// added automatically for fd_accrual.
  Future<Holding> holding(
    ValuationMethod method, {
    String accountRef = '',
    LocalDate? openedOn,
  }) async {
    final i = await instrument(method, name: 'Instrument ${ids.newId()}');
    return repo.createHolding(
      instrumentId: i.id,
      accountRef: accountRef,
      openedOn: openedOn ?? LocalDate(2026, 1, 1),
      rateBp: method == ValuationMethod.fdAccrual ? 700 : null,
      compounding: method == ValuationMethod.fdAccrual
          ? Compounding.quarterly
          : null,
      payout: method == ValuationMethod.fdAccrual ? FdPayout.cumulative : null,
      maturityDate: method == ValuationMethod.fdAccrual
          ? LocalDate(2028, 1, 1)
          : null,
    );
  }

  /// Rows of the audit log, oldest first.
  Future<List<ChangeLog>> logs() => (db.select(
    db.changeLogs,
  )..orderBy([(t) => OrderingTerm.asc(t.createdAt)])).get();
}

/// Matches an [InvestmentException] with [problem].
Matcher refuses(InvestmentProblem problem) => throwsA(
  isA<InvestmentException>().having((e) => e.problem, 'problem', problem),
);

/// Deterministic dump of the five investment tables plus the audit log.
Future<Map<String, List<Map<String, Object?>>>> dumpInvestmentTables(
  AppDatabase db,
) async {
  final dump = <String, List<Map<String, Object?>>>{};
  for (final name in [
    'instrument_categories',
    'instruments',
    'holdings',
    'investment_txns',
    'valuations',
    'change_logs',
  ]) {
    final rows = await db
        .customSelect('SELECT * FROM "$name" ORDER BY id')
        .get();
    dump[name] = [for (final r in rows) r.data];
  }
  return dump;
}
