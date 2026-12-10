import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/cash_flow.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;

ReportService _service() {
  final clock = FixedClock(
    DateTime.utc(2024, 12, 31),
    today: LocalDate(2024, 12, 31),
  );
  return ReportService(
    queries: ReportQueries(_db),
    imports: ImportRepository(_db, clock: clock, ids: SequentialIdGenerator()),
    clock: clock,
  );
}

Future<void> _account(
  String id,
  String type, {
  int opening = 0,
  String openingDate = '2024-01-01',
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  "tracking) VALUES (?, ?, ?, ?, ?, 'manual')",
  [id, 'Account $id', type, opening, openingDate],
);

Future<void> _entry(
  String id,
  String account,
  String date,
  String direction,
  String kind,
  int paise, {
  String? category,
  String? link,
}) => _db.customStatement(
  'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
  'direction, kind, category_id, link_group_id, owner_id, source, '
  "created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'default', "
  "'manual', ?, ?)",
  [
    id,
    account,
    date,
    paise,
    direction,
    kind,
    category,
    link,
    '${date}T12:00:00.000Z',
    '${date}T12:00:00.000Z',
  ],
);

/// A linked pair: (account, date, direction) for each leg.
Future<void> _pair(
  String link,
  String kind,
  int paise,
  (String, String, String) first,
  (String, String, String) second,
) async {
  await _db.customStatement(
    'INSERT INTO movement_links (id, kind) VALUES (?, ?)',
    [link, kind],
  );
  for (final (i, leg) in [first, second].indexed) {
    await _entry('$link-$i', leg.$1, leg.$2, leg.$3, kind, paise, link: link);
  }
}

Future<void> _seed() async {
  await _db.customStatement(
    "INSERT INTO categories (id, name, type) VALUES ('loan_interest', "
    "'loan_interest', 'expense')",
  );
  await _account('h-bank', 'bank', opening: 1000000);
  await _account('h-cash', 'cash');
  await _account('h-card', 'creditCard');
  await _account('h-loan', 'loan', opening: -5000000);
  await _account(
    'h-wallet',
    'wallet',
    opening: 20000,
    openingDate: '2024-02-10',
  );
  await _entry('e1', 'h-bank', '2024-01-05', 'credit', 'income', 500000);
  await _entry('e2', 'h-bank', '2024-01-08', 'debit', 'expense', 10000);
  await _entry('e3', 'h-bank', '2024-01-12', 'credit', 'refund', 2000);
  await _entry('e4', 'h-bank', '2024-01-15', 'credit', 'reimbursement', 8000);
  await _entry('e5', 'h-card', '2024-01-10', 'debit', 'expense', 30000);
  await _entry(
    'e6',
    'h-loan',
    '2024-01-19',
    'debit',
    'expense',
    12000,
    category: 'loan_interest',
  );
  await _pair(
    'EMI',
    'transfer',
    45000,
    ('h-bank', '2024-01-18', 'debit'),
    ('h-loan', '2024-01-18', 'credit'),
  );
  await _entry('e7', 'h-bank', '2024-01-20', 'credit', 'adjustment', 300);
  await _entry('e8', 'h-cash', '2024-01-21', 'debit', 'unclassified', 700);
  await _entry('e9', 'h-bank', '2024-01-25', 'debit', 'investment', 100000);
  await _entry('e10', 'h-bank', '2024-02-15', 'credit', 'investment', 30000);
  await _pair(
    'L1',
    'transfer',
    40000,
    ('h-bank', '2024-01-31', 'debit'),
    ('h-cash', '2024-02-01', 'credit'),
  );
  await _pair(
    'L2',
    'cardPayment',
    25000,
    ('h-bank', '2024-01-28', 'debit'),
    ('h-card', '2024-01-28', 'credit'),
  );
  await _pair(
    'L3',
    'transfer',
    5000,
    ('h-bank', '2024-01-22', 'debit'),
    ('h-cash', '2024-01-22', 'credit'),
  );
  await _pair(
    'L4',
    'transfer',
    3000,
    ('h-card', '2024-01-29', 'debit'),
    ('h-bank', '2024-01-29', 'credit'),
  );
  await _entry('e11', 'h-wallet', '2024-02-10', 'debit', 'expense', 1000);
}

void _expectIdentity(CashFlow flow, int change) {
  expect(flow.change, Money(change));
  expect(flow.explained, Money(change));
  expect(flow.unexplained, Money.zero);
}

/// A leg as a record: (account, type, direction, counterpart, outside,
/// month, paise, count).
typedef _LegRow = (
  String,
  AccountType,
  EntryDirection,
  AccountType,
  bool,
  String,
  int,
  int,
);

_LegRow _row(CashTransferLeg leg) => (
  leg.accountId,
  leg.accountType,
  leg.direction,
  leg.counterpartType,
  leg.counterpartOutside,
  leg.month.toString(),
  leg.amount.paise,
  leg.count,
);

void main() {
  setUp(() async {
    _db = AppDatabase(NativeDatabase.memory());
    await _seed();
  });
  tearDown(() => _db.close());

  test('January 2024', () async {
    final flow = await _service().cashFlow(
      ReportPeriod.month(YearMonth(2024, 1)),
    );
    expect(flow.income, const Money(500000));
    expect(flow.expenses, const Money(-10000));
    expect(flow.refunds, const Money(2000));
    expect(flow.reimbursements, const Money(8000));
    expect(flow.cardSettlements, const Money(-22000));
    expect(flow.operating, const Money(478000));
    expect(flow.investing, const Money(-100000));
    expect(flow.financing, const Money(-45000));
    expect(flow.transfersInTransit, const Money(-40000));
    expect(flow.adjustments, const Money(300));
    expect(flow.unclassified, const Money(-700));
    expect(flow.openingAdded, Money.zero);
    expect(flow.other, const Money(-400));
    expect(flow.opening, const Money(1000000));
    expect(flow.closing, const Money(1292600));
    _expectIdentity(flow, 292600);
    expect(flow.flags, ReportFlags(unclassifiedCount: 1, inTransit: true));
  });

  test('February 2024', () async {
    final flow = await _service().cashFlow(
      ReportPeriod.month(YearMonth(2024, 2)),
    );
    expect(flow.operating, const Money(-1000));
    expect(flow.expenses, const Money(-1000));
    expect(flow.investing, const Money(30000));
    expect(flow.financing, Money.zero);
    expect(flow.transfersInTransit, const Money(40000));
    expect(flow.openingAdded, const Money(20000));
    expect(flow.other, const Money(20000));
    expect(flow.opening, const Money(1292600));
    _expectIdentity(flow, 89000);
    expect(flow.flags, ReportFlags(inTransit: true));
  });

  test('2024-01-01..2024-03-31', () async {
    final flow = await _service().cashFlow(
      ReportPeriod.custom(LocalDate(2024, 1, 1), LocalDate(2024, 3, 31)),
    );
    expect(flow.transfersInTransit, Money.zero);
    expect(flow.operating, const Money(477000));
    expect(flow.investing, const Money(-70000));
    expect(flow.financing, const Money(-45000));
    expect(flow.other, const Money(19600));
    _expectIdentity(flow, 381600);
    expect(flow.flags, ReportFlags(unclassifiedCount: 1));
  });

  test('flags are the same as the other statements', () async {
    final service = _service();
    final period = ReportPeriod.month(YearMonth(2024, 1));
    final flow = await service.cashFlow(period);
    final change = await service.balanceChange(period);
    expect(flow.flags, change.flags);
  });

  test('cashTransferLegs for January 2024', () async {
    final legs = await ReportQueries(_db)
        .cashTransferLegs(ReportPeriod.month(YearMonth(2024, 1)));
    const bank = AccountType.bank;
    const debit = EntryDirection.debit;
    expect(legs.map(_row), [
      (
        'h-bank',
        bank,
        EntryDirection.credit,
        AccountType.creditCard,
        false,
        '2024-01',
        3000,
        1,
      ),
      ('h-bank', bank, debit, AccountType.cash, false, '2024-01', 5000, 1),
      ('h-bank', bank, debit, AccountType.cash, true, '2024-01', 40000, 1),
      ('h-bank', bank, debit, AccountType.loan, false, '2024-01', 45000, 1),
      (
        'h-cash',
        AccountType.cash,
        EntryDirection.credit,
        bank,
        false,
        '2024-01',
        5000,
        1,
      ),
    ]);
  });

  test('cashTransferLegs for February 2024: the other L1 leg', () async {
    final legs = await ReportQueries(_db)
        .cashTransferLegs(ReportPeriod.month(YearMonth(2024, 2)));
    expect(legs.map(_row), [
      (
        'h-cash',
        AccountType.cash,
        EntryDirection.credit,
        AccountType.bank,
        true,
        '2024-02',
        40000,
        1,
      ),
    ]);
  });

  test('legs on one key are grouped (sum and count)', () async {
    await _pair(
      'L5',
      'transfer',
      45000,
      ('h-bank', '2024-01-30', 'debit'),
      ('h-loan', '2024-01-30', 'credit'),
    );
    final legs = await ReportQueries(_db)
        .cashTransferLegs(ReportPeriod.month(YearMonth(2024, 1)));
    final loan = legs.where((leg) => leg.counterpartType == AccountType.loan);
    expect(loan.map(_row), [
      (
        'h-bank',
        AccountType.bank,
        EntryDirection.debit,
        AccountType.loan,
        false,
        '2024-01',
        90000,
        2,
      ),
    ]);
  });

  test('an orphan transfer leg is not returned and is unexplained', () async {
    await _db.customStatement(
      "INSERT INTO movement_links (id, kind) VALUES ('L9', 'transfer')",
    );
    await _entry(
      'orphan',
      'h-bank',
      '2024-03-05',
      'debit',
      'transfer',
      700,
      link: 'L9',
    );
    final march = ReportPeriod.month(YearMonth(2024, 3));
    expect(await ReportQueries(_db).cashTransferLegs(march), isEmpty);
    final flow = await _service().cashFlow(march);
    expect(flow.change, const Money(-700));
    expect(flow.explained, Money.zero);
    expect(flow.unexplained, const Money(-700));
  });

  test('a month with no entries is all zero', () async {
    final flow = await _service().cashFlow(
      ReportPeriod.month(YearMonth(2024, 3)),
    );
    expect(flow.operating, Money.zero);
    expect(flow.investing, Money.zero);
    expect(flow.financing, Money.zero);
    expect(flow.transfersInTransit, Money.zero);
    expect(flow.other, Money.zero);
    expect(flow.opening, flow.closing);
    _expectIdentity(flow, 0);
    expect(flow.flags, ReportFlags.none);
  });
}
