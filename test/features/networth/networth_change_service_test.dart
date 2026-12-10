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
import 'package:expense_manager/features/networth/services/networth_change_service.dart';
import 'package:expense_manager/features/networth/services/networth_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/networth_change.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;
late InvestmentRepository _repo;
final _today = LocalDate(2024, 6, 30);
final _clock = FixedClock(DateTime.utc(2024, 6, 30), today: _today);

NetWorthChangeService _service() {
  final queries = ReportQueries(_db);
  final imports = ImportRepository(
    _db,
    clock: _clock,
    ids: SequentialIdGenerator(),
  );
  final prices = PriceRepository(_db);
  final valuation = ValuationService(investments: _repo, prices: prices);
  return NetWorthChangeService(
    queries: queries,
    reports: ReportService(queries: queries, imports: imports, clock: _clock),
    netWorth: NetWorthService(
      queries: queries,
      valuation: valuation,
      imports: imports,
      clock: _clock,
    ),
    investments: _repo,
    prices: prices,
    valuation: valuation,
    clock: _clock,
  );
}

Future<NetWorthChange> _month(int month) =>
    _service().change(ReportPeriod.month(YearMonth(2024, month)));

/// Asserts test 3 on one result: change = saved + market + other.
void _expectIdentity(NetWorthChange c) {
  expect(c.unexplained, Money.zero, reason: '${c.period}');
  expect(c.change, c.saved + c.market! + c.other!, reason: '${c.period}');
}

Future<void> _account(
  String id,
  int opening, {
  String type = 'bank',
  String on = '2024-01-01',
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  "tracking, archived) VALUES (?, ?, ?, ?, ?, 'manual', 0)",
  [id, 'Account $id', type, opening, on],
);

Future<void> _entry(
  String id,
  String account,
  String date,
  String direction,
  String kind,
  int paise, {
  String? link,
}) async {
  if (link != null) {
    await _db.customStatement(
      'INSERT OR IGNORE INTO movement_links (id, kind) VALUES (?, ?)',
      [link, kind],
    );
  }
  final at = '${date}T12:00:00.000Z';
  await _db.customStatement(
    'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
    'direction, kind, link_group_id, owner_id, source, created_at, '
    "updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, 'default', 'manual', ?, ?)",
    [id, account, date, paise, direction, kind, link, at, at],
  );
}

/// A holding on a new instrument; returns (instrument id, holding id).
Future<(String, String)> _holding(
  String category,
  ValuationMethod method,
  LocalDate openedOn,
) async {
  final instrument = await _repo.createInstrument(
    categoryId: category,
    name: 'Synthetic $category ${method.wire} $openedOn',
    valuationMethod: method,
  );
  final holding = await _repo.createHolding(
    instrumentId: instrument.id,
    openedOn: openedOn,
  );
  return (instrument.id, holding.id);
}

Future<void> _price(String instrumentId, String date, String price) =>
    _db.customStatement(
      'INSERT INTO prices (instrument_id, date, price_micro, source) '
      "VALUES (?, ?, ?, 'amfi')",
      [instrumentId, date, UnitPrice.tryParse(price)!.micro],
    );

Future<void> _txn(
  String holdingId,
  LocalDate date,
  InvestmentTxnType type, {
  String? units,
  int? amount,
}) => _repo.addTransaction(
  holdingId: holdingId,
  date: date,
  type: type,
  units: units == null ? null : Units.tryParse(units),
  amount: amount == null ? null : Money(amount),
);

void main() {
  setUp(() async {
    _db = AppDatabase(NativeDatabase.memory());
    _repo = InvestmentRepository(
      database: _db,
      clock: _clock,
      ids: SequentialIdGenerator(prefix: 'inv'),
    );
    await seedInstrumentCategories(_db);
  });
  tearDown(() => _db.close());

  test('a clean month: everything is Saved', () async {
    await _account('bank', 100000);
    await _entry('i1', 'bank', '2024-02-05', 'credit', 'income', 50000);
    await _entry('x1', 'bank', '2024-02-20', 'debit', 'expense', 20000);
    final c = await _month(2);
    expect(c.openingNetWorth, const Money(100000));
    expect(c.change, const Money(30000));
    expect(c.saved, const Money(30000));
    expect(c.income, const Money(50000));
    expect(c.savingsRateBp, 6000);
    expect(c.market, Money.zero);
    for (final line in [
      c.adjustments,
      c.unclassified,
      c.inTransit,
      c.openingAdded,
      c.addedWithoutCost,
      c.investmentNotMatched,
      c.other,
    ]) {
      expect(line, Money.zero);
    }
    _expectIdentity(c);
    expect(c.flags.isClean, isTrue);
  });

  test('accounts opened on `from` and later in the month are added', () async {
    await _account('bank', 100000);
    await _account('w1', 5000, type: 'wallet', on: '2024-02-01');
    await _account('w2', 3000, type: 'wallet', on: '2024-02-15');
    final c = await _month(2);
    expect(c.openingAdded, const Money(8000));
    expect(c.change, const Money(8000));
    _expectIdentity(c);
  });

  test('a transfer across a month end is in transit both ways', () async {
    await _account('a', 100000);
    await _account('b', 0);
    await _entry(
      't1',
      'a',
      '2024-02-29',
      'debit',
      'transfer',
      40000,
      link: 'l1',
    );
    await _entry(
      't2',
      'b',
      '2024-03-01',
      'credit',
      'transfer',
      40000,
      link: 'l1',
    );
    final feb = await _month(2);
    final mar = await _month(3);
    expect(feb.inTransit, const Money(-40000));
    expect(mar.inTransit, const Money(40000));
    expect(feb.flags.inTransit, isTrue);
    _expectIdentity(feb);
    _expectIdentity(mar);
  });

  test('a SIP debited before the month end is not matched, then is', () async {
    await _account('bank', 100000);
    await _entry('s1', 'bank', '2024-02-29', 'debit', 'investment', 25000);
    final (fund, hold) = await _holding(
      'equity_mf',
      ValuationMethod.nav,
      LocalDate(2024, 3, 2),
    );
    await _price(fund, '2024-02-29', '100');
    await _price(fund, '2024-03-31', '110');
    await _txn(
      hold,
      LocalDate(2024, 3, 2),
      InvestmentTxnType.sip,
      units: '2.5',
      amount: 25000,
    );
    final feb = await _month(2);
    final mar = await _month(3);
    expect(feb.capitalFlows, Money.zero);
    expect(feb.investmentNotMatched, const Money(-25000));
    expect(mar.capitalFlows, const Money(25000));
    expect(mar.investmentNotMatched, const Money(25000));
    expect(mar.market, const Money(2500));
    _expectIdentity(feb);
    _expectIdentity(mar);
  });

  test('units added and removed without cost are valued at price', () async {
    final (fund, hold) = await _holding(
      'equity_mf',
      ValuationMethod.nav,
      LocalDate(2024, 4, 10),
    );
    await _price(fund, '2024-04-09', '100');
    await _price(fund, '2024-04-30', '110');
    await _price(fund, '2024-05-31', '120');
    await _txn(
      hold,
      LocalDate(2024, 4, 10),
      InvestmentTxnType.opening,
      units: '10',
    );
    await _txn(
      hold,
      LocalDate(2024, 5, 10),
      InvestmentTxnType.adjustRemove,
      units: '2',
    );
    final apr = await _month(4);
    expect(apr.capitalFlows, Money.zero);
    expect(apr.addedWithoutCost, const Money(100000));
    expect(apr.market, const Money(10000));
    _expectIdentity(apr);
    final may = await _month(5);
    // 2 units at the 2024-04-30 price.
    expect(may.addedWithoutCost, const Money(-22000));
    expect(may.market, const Money(8000));
    _expectIdentity(may);
  });

  test('a price-less addition makes Market not available', () async {
    final (_, hold) = await _holding(
      'stocks',
      ValuationMethod.price,
      LocalDate(2024, 4, 10),
    );
    await _txn(
      hold,
      LocalDate(2024, 4, 10),
      InvestmentTxnType.opening,
      units: '5',
    );
    final apr = await _month(4);
    expect(apr.addedWithoutCost, isNull);
    expect(apr.market, isNull);
    expect(apr.other, isNull);
    expect(apr.unexplained, isNull);
    expect(apr.flags.unknownValues, isTrue);
  });

  test('a non-unit opening is valued once per holding and date', () async {
    final (_, hold) = await _holding(
      'real_estate',
      ValuationMethod.manual,
      LocalDate(2024, 4, 10),
    );
    final date = LocalDate(2024, 4, 10);
    await _txn(hold, date, InvestmentTxnType.opening);
    await _txn(hold, date, InvestmentTxnType.opening);
    await _repo.addValuation(
      holdingId: hold,
      date: date,
      value: const Money(500000),
    );
    final apr = await _month(4);
    expect(apr.addedWithoutCost, const Money(500000));
    expect(apr.market, Money.zero);
    _expectIdentity(apr);
  });

  test('a dividend payout is Saved, a reinvestment is Market', () async {
    await _account('bank', 200000);
    final (fund, hold) = await _holding(
      'equity_mf',
      ValuationMethod.nav,
      LocalDate(2024, 1, 5),
    );
    for (var month = 1; month <= 4; month++) {
      await _price(fund, YearMonth(2024, month).lastDay.toIso(), '100');
    }
    await _entry('b1', 'bank', '2024-01-05', 'debit', 'investment', 100000);
    await _txn(
      hold,
      LocalDate(2024, 1, 5),
      InvestmentTxnType.buy,
      units: '10',
      amount: 100000,
    );
    await _entry('d1', 'bank', '2024-03-15', 'credit', 'income', 1500);
    await _txn(
      hold,
      LocalDate(2024, 3, 15),
      InvestmentTxnType.dividendPayout,
      amount: 1500,
    );
    await _txn(
      hold,
      LocalDate(2024, 4, 15),
      InvestmentTxnType.dividendReinvest,
      units: '1',
    );
    final mar = await _month(3);
    expect(mar.capitalFlows, Money.zero);
    expect(mar.saved, const Money(1500));
    expect(mar.market, Money.zero);
    _expectIdentity(mar);
    final apr = await _month(4);
    expect(apr.capitalFlows, Money.zero);
    expect(apr.addedWithoutCost, Money.zero);
    expect(apr.market, const Money(10000));
    _expectIdentity(apr);
  });

  test('a loan given with no ledger entry is not matched', () async {
    final (_, hold) = await _holding(
      'loans_given',
      ValuationMethod.principal,
      LocalDate(2024, 2, 1),
    );
    await _txn(
      hold,
      LocalDate(2024, 2, 1),
      InvestmentTxnType.opening,
      amount: 100000,
    );
    final feb = await _month(2);
    expect(feb.capitalFlows, const Money(100000));
    expect(feb.market, Money.zero);
    expect(feb.investmentNotMatched, const Money(100000));
    expect(feb.addedWithoutCost, Money.zero);
    _expectIdentity(feb);
  });

  test('period bounds: future end and 0001-01-01 throw', () async {
    final service = _service();
    await expectLater(
      service.change(ReportPeriod.custom(_today, _today.addDays(1))),
      throwsArgumentError,
    );
    await expectLater(
      service.change(
        ReportPeriod.custom(LocalDate(1, 1, 1), LocalDate(1, 1, 31)),
      ),
      throwsArgumentError,
    );
    await _account('bank', 100000);
    await _entry('i1', 'bank', '2024-06-30', 'credit', 'income', 700);
    final c = await service.change(
      ReportPeriod.custom(LocalDate(2024, 6, 1), _today),
    );
    expect(c.change, const Money(700));
    _expectIdentity(c);
  });
}
