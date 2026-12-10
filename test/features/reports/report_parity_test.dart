import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/ledger_validator.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/spend_view.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

const _calculator = LedgerCalculator();

late AppDatabase _db;
late ReportQueries _queries;
late List<Account> _accounts;
late List<LedgerTransaction> _entries;

/// Spend, categories and unclassified count of [facts] equal [summary].
void _expectSummary(FactSet facts, LedgerView view, LedgerSummary? summary) {
  if (summary == null) {
    expect(spendTotal(facts, view), Money.zero);
    expect(facts.unclassifiedCount, 0);
    return;
  }
  expect(spendTotal(facts, view), summary.total);
  expect(spendByCategory(facts, view), summary.byCategory);
  expect(facts.unclassifiedCount, summary.unclassifiedCount);
}

/// SQL figures equal the calculator's for [period], both views, all balances.
Future<void> _expectParity(ReportPeriod period) async {
  final facts = await _queries.facts(period);
  for (final view in LedgerView.values) {
    final report = _calculator.report(
      accounts: _accounts,
      transactions: _entries,
      view: view,
      from: period.from,
      to: period.to,
    );
    _expectSummary(facts, view, report.summary);
  }
  final expected = _calculator.accountBalances(
    accounts: _accounts,
    transactions: _entries,
    from: period.from,
    to: period.to,
  );
  final balances = await _queries.balances(period);
  expect(balances.map((b) => b.accountId).toSet(), expected.keys.toSet());
  expect(balances, hasLength(expected.length));
  for (final balance in balances) {
    final reference = expected[balance.accountId]!;
    expect(balance.opening, reference.openingBalance);
    expect(balance.closing, reference.closingBalance);
  }
}

void main() {
  setUpAll(() async {
    _db = AppDatabase(NativeDatabase.memory());
    _queries = ReportQueries(_db);
    await seedSyntheticHistory(_db);
    await seedReportExtras(_db);
    _accounts = await PersonalRepository(
      database: _db,
      clock: FixedClock(DateTime.utc(2026, 4, 1)),
      ids: SequentialIdGenerator(),
    ).accounts();
    _entries = [
      for (final row in await _db.select(_db.ledgerEntries).get())
        ledgerEntryFromRow(row),
    ];
  });
  tearDownAll(() => _db.close());

  test('the extras add the two accounts and every kind', () {
    expect(_accounts.map((a) => a.id), containsAll(['rx-wallet', 'rx-bank2']));
    expect(_accounts.map((a) => a.type).toSet(), AccountType.values.toSet());
    expect(_entries.map((e) => e.kind).toSet(), TransactionKind.values.toSet());
  });

  test('every month 2021-04..2026-03', () async {
    for (var i = 0; i < 60; i++) {
      await _expectParity(ReportPeriod.month(YearMonth(2021, 4).addMonths(i)));
    }
  });

  test('every financial year (April start) and each of its months', () async {
    for (var year = 2021; year <= 2025; year++) {
      final period = ReportPeriod.financialYear(
        FinancialYear(startYear: year, startMonth: 4),
      );
      await _expectParity(period);
      final facts = await _queries.facts(period);
      for (final view in LedgerView.values) {
        final report = _calculator.report(
          accounts: _accounts,
          transactions: _entries,
          view: view,
          from: period.from,
          to: period.to,
        );
        expect(period.months, hasLength(12));
        for (final month in period.months) {
          _expectSummary(facts.inMonth(month), view, report.byMonth[month]);
        }
      }
    }
  });

  test('every calendar year 2021..2026', () async {
    for (var year = 2021; year <= 2026; year++) {
      await _expectParity(ReportPeriod.calendarYear(year));
    }
  });

  test('custom periods: everything, the wallet opening day, before any '
      'account', () async {
    await _expectParity(
      ReportPeriod.custom(LocalDate(2021, 4, 1), LocalDate(2026, 3, 31)),
    );
    await _expectParity(
      ReportPeriod.custom(LocalDate(2023, 6, 15), LocalDate(2023, 6, 15)),
    );
    final before = ReportPeriod.custom(
      LocalDate(2020, 1, 1),
      LocalDate(2021, 3, 31),
    );
    await _expectParity(before);
    expect((await _queries.facts(before)).facts, isEmpty);
    for (final balance in await _queries.balances(before)) {
      expect(balance.opening, Money.zero);
      expect(balance.closing, Money.zero);
    }
  });

  test('movements in transit on the extras', () async {
    Future<List<(String, int, int)>> legs(ReportPeriod period) async => [
      for (final f in (await _queries.movementsInTransit(period)).facts)
        (f.accountId, f.signedAmount.paise, f.count),
    ];
    FinancialYear fy(int start) =>
        FinancialYear(startYear: start, startMonth: 4);
    expect(await legs(ReportPeriod.month(YearMonth(2022, 1))), [
      ('syn-bank', -300000, 1),
    ]);
    expect(await legs(ReportPeriod.month(YearMonth(2022, 2))), [
      ('syn-cash', 300000, 1),
    ]);
    expect(await legs(ReportPeriod.financialYear(fy(2022))), [
      ('syn-bank', -150000, 1),
    ]);
    expect(await legs(ReportPeriod.financialYear(fy(2023))), [
      ('syn-card', 150000, 1),
    ]);
    expect(await legs(ReportPeriod.month(YearMonth(2023, 6))), isEmpty);
  });
}
