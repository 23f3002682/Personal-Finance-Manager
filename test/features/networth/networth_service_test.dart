import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:expense_manager/features/networth/services/networth_service.dart';
import 'package:expense_manager/features/personal/data/ledger_validator.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/balance_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';

late AppDatabase _db;

FixedClock _clock(LocalDate today) =>
    FixedClock(DateTime.utc(2024, 1, 1), today: today);

InvestmentRepository _investments() => InvestmentRepository(
  database: _db,
  clock: _clock(LocalDate(2024, 1, 1)),
  ids: SequentialIdGenerator(prefix: 'inv'),
);

ValuationService _valuation() =>
    ValuationService(investments: _investments(), prices: PriceRepository(_db));

NetWorthService _service(LocalDate today) => NetWorthService(
  queries: ReportQueries(_db),
  valuation: _valuation(),
  imports: ImportRepository(
    _db,
    clock: _clock(today),
    ids: SequentialIdGenerator(),
  ),
  clock: _clock(today),
);

Future<void> _account(
  String id,
  String type, {
  int opening = 0,
  String tracking = 'manual',
  bool archived = false,
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  "tracking, archived) VALUES (?, ?, ?, ?, '2024-01-01', ?, ?)",
  [id, 'Account $id', type, opening, tracking, archived ? 1 : 0],
);

Future<void> _expense(String id, String account, String date, int paise) =>
    _db.customStatement(
      'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
      'direction, kind, owner_id, source, created_at, updated_at) '
      "VALUES (?, ?, ?, ?, 'debit', 'expense', 'default', 'manual', ?, ?)",
      [
        id,
        account,
        date,
        paise,
        '${date}T12:00:00.000Z',
        '${date}T12:00:00.000Z',
      ],
    );

Future<void> _batch(String id, String start, String end) => _db.customStatement(
  'INSERT INTO import_batches (id, account_id, file_hash, status, '
  'statement_type, reconcile_status, period_start, period_end, '
  'created_at, committed_at) VALUES '
  "(?, 'st-bank', ?, 'committed', 'bank', 'reconciled', ?, ?, ?, ?)",
  [id, 'hash-$id', start, end, '${end}T12:00:00.000Z', '${end}T12:00:00.000Z'],
);

Future<void> _seedHandBuilt() async {
  await seedInstrumentCategories(_db);
  await _account('n-bank', 'bank', opening: 500000);
  await _account('n-card', 'creditCard');
  await _account('n-loan', 'loan', opening: -2000000);
  await _expense('x1', 'n-card', '2024-01-10', 30000);
  await _expense('x2', 'n-bank', '2024-01-20', 600000);

  final repo = _investments();
  final jan1 = LocalDate(2024, 1, 1);
  final loan = await repo.createInstrument(
    categoryId: 'loans_given',
    name: 'Synthetic loan given',
    valuationMethod: ValuationMethod.principal,
  );
  final loanHolding = await repo.createHolding(
    instrumentId: loan.id,
    openedOn: jan1,
  );
  await repo.addTransaction(
    holdingId: loanHolding.id,
    date: jan1,
    type: InvestmentTxnType.opening,
    amount: const Money(1000000),
  );
  final fund = await repo.createInstrument(
    categoryId: 'equity_mf',
    name: 'Synthetic fund',
    valuationMethod: ValuationMethod.nav,
  );
  final fundHolding = await repo.createHolding(
    instrumentId: fund.id,
    openedOn: jan1,
  );
  await repo.addTransaction(
    holdingId: fundHolding.id,
    date: LocalDate(2024, 1, 5),
    type: InvestmentTxnType.buy,
    units: Units.tryParse('10'),
    amount: const Money(100000),
  );
  await _db.customStatement(
    'INSERT INTO prices (instrument_id, date, price_micro, source) '
    "VALUES (?, '2024-01-31', ?, 'amfi')",
    [fund.id, UnitPrice.tryParse('12.5')!.micro],
  );
}

void main() {
  setUp(() => _db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => _db.close());

  group('hand-built ledger (today 2024-03-15)', () {
    final today = LocalDate(2024, 3, 15);
    setUp(_seedHandBuilt);

    test(
      'at 2024-01-31: overdrawn bank, card and loan are liabilities',
      () async {
        final jan31 = LocalDate(2024, 1, 31);
        final sheet = await _service(today).at(jan31);
        final portfolio = await _valuation().portfolioOn(jan31);

        expect(sheet.date, jan31);
        expect(sheet.assetAccounts, isEmpty);
        expect(
          [for (final a in sheet.liabilityAccounts) (a.accountId, a.balance)],
          [
            ('n-bank', const Money(-100000)),
            ('n-card', const Money(-30000)),
            ('n-loan', const Money(-2000000)),
          ],
        );
        expect(sheet.liabilities, const Money(2130000));
        expect(
          sheet.investmentsByCategory['loans_given'],
          const Money(1000000),
        );
        expect(sheet.investments, portfolio.total.knownTotal);
        expect(sheet.investmentsByCategory, portfolio.total.byCategory);
        expect(sheet.investmentsAsOf, jan31);
        expect(sheet.flags.unknownValues, portfolio.total.hasUnknown);
        expect(sheet.flags.staleValues, portfolio.total.hasStale);
        expect(sheet.flags.estimatedValues, portfolio.total.hasEstimate);
        expect(sheet.flags.isClean, isTrue);
        expect(sheet.netWorth, sheet.investments - const Money(2130000));
      },
    );

    test('a future date throws; now() is dated today', () async {
      final service = _service(today);
      await expectLater(
        service.at(LocalDate(2024, 3, 16)),
        throwsArgumentError,
      );
      expect((await service.now()).date, today);
    });

    test('timeline: month ends, the running month dated today', () async {
      final service = _service(today);
      final sheets = await service.timeline(
        YearMonth(2024, 1),
        YearMonth(2024, 3),
      );
      final dates = [
        LocalDate(2024, 1, 31),
        LocalDate(2024, 2, 29),
        LocalDate(2024, 3, 15),
      ];
      expect(sheets.map((s) => s.date), dates);
      for (var i = 0; i < dates.length; i++) {
        final single = await service.at(dates[i]);
        expect(sheets[i].netWorth, single.netWorth);
        expect(sheets[i].flags, single.flags);
      }
      expect(() => sheets.clear(), throwsUnsupportedError);
    });

    test('timeline rejects a later first or a future last month', () async {
      final service = _service(today);
      await expectLater(
        service.timeline(YearMonth(2024, 1), YearMonth(2024, 4)),
        throwsArgumentError,
      );
      await expectLater(
        service.timeline(YearMonth(2024, 3), YearMonth(2024, 1)),
        throwsArgumentError,
      );
    });
  });

  group('archived accounts (today 2024-03-15)', () {
    test('a non-zero archived balance is listed and counted', () async {
      await _account('old-bank', 'bank', opening: 40000, archived: true);
      await _account('new-bank', 'bank', opening: 10000);
      final sheet = await _service(LocalDate(2024, 3, 15))
          .at(LocalDate(2024, 3, 15));
      expect(
        [for (final a in sheet.assetAccounts) (a.accountId, a.balance)],
        [('new-bank', const Money(10000)), ('old-bank', const Money(40000))],
      );
      expect(sheet.accountAssets, const Money(50000));
      expect(sheet.netWorth, const Money(50000));
    });

    test('an archived account with a zero balance is not listed', () async {
      await _account('old-bank', 'bank', archived: true);
      await _account('new-bank', 'bank', opening: 10000);
      final sheet = await _service(LocalDate(2024, 3, 15))
          .at(LocalDate(2024, 3, 15));
      expect(sheet.assetAccounts.map((a) => a.accountId), ['new-bank']);
      expect(sheet.liabilityAccounts, isEmpty);
      expect(sheet.netWorth, const Money(10000));
    });
  });

  group('statement flags (today 2024-05-15)', () {
    final today = LocalDate(2024, 5, 15);
    setUp(() async {
      await _account('st-bank', 'bank', tracking: 'statement');
      await _batch('b-jan', '2024-01-01', '2024-01-31');
      await _batch('b-feb', '2024-02-01', '2024-02-29');
      await _batch('b-mar', '2024-03-01', '2024-03-31');
    });

    Future<BalanceSheet> at(LocalDate date) => _service(today).at(date);

    test('the month and the one before are checked', () async {
      final mar = (await at(LocalDate(2024, 3, 31))).flags;
      expect(mar.missingStatementMonths, 0);
      expect(mar.incompleteStatementMonths, 0);
      final apr = (await at(LocalDate(2024, 4, 30))).flags;
      expect(apr.missingStatementMonths, 1);
      // Today: April has ended without a statement; May is still running.
      final now = (await _service(today).now()).flags;
      expect(now.missingStatementMonths, 1);
      expect(now.incompleteStatementMonths, 0);
    });
  });

  group('synthetic history (today 2026-12-31)', () {
    test('net worth = ledger balances + known investments', () async {
      await seedSyntheticHistory(_db);
      final accounts = await PersonalRepository(
        database: _db,
        clock: FixedClock(DateTime.utc(2026, 12, 31)),
        ids: SequentialIdGenerator(),
      ).accounts();
      final entries = [
        for (final row in await _db.select(_db.ledgerEntries).get())
          ledgerEntryFromRow(row),
      ];
      final service = _service(LocalDate(2026, 12, 31));
      for (final date in [
        LocalDate(2022, 3, 31),
        LocalDate(2024, 2, 29),
        LocalDate(2026, 3, 31),
      ]) {
        final balances = const LedgerCalculator().accountBalances(
          accounts: accounts,
          transactions: entries,
          to: date,
        );
        final portfolio = (await _valuation().portfolioOn(date)).total;
        final expected = [
          for (final b in balances.values) b.closingBalance,
          portfolio.knownTotal,
        ].total;
        final sheet = await service.at(date);
        expect(sheet.netWorth, expected, reason: '$date');
        expect(sheet.flags.unknownValues, portfolio.hasUnknown);
        expect(sheet.flags.staleValues, portfolio.hasStale);
        expect(sheet.flags.estimatedValues, portfolio.hasEstimate);
        if (date == LocalDate(2024, 2, 29)) {
          expect(
            sheet.investmentsByCategory['loans_given'],
            const Money(100000000),
          );
        }
      }
    });
  });
}
