import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/balance_change.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/income_expenditure.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;

ReportService _service(LocalDate today) => ReportService(
  queries: ReportQueries(_db),
  imports: ImportRepository(
    _db,
    clock: FixedClock(DateTime.utc(2024, 1, 1), today: today),
    ids: SequentialIdGenerator(),
  ),
  clock: FixedClock(DateTime.utc(2024, 1, 1), today: today),
);

Future<void> _account(
  String id,
  String type, {
  int opening = 0,
  String openingDate = '2024-01-01',
  String tracking = 'manual',
  bool archived = false,
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  'tracking, archived) VALUES (?, ?, ?, ?, ?, ?, ?)',
  [id, 'Account $id', type, opening, openingDate, tracking, archived ? 1 : 0],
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

Future<void> _link(String id, String kind) => _db.customStatement(
  'INSERT INTO movement_links (id, kind) VALUES (?, ?)',
  [id, kind],
);

Future<void> _batch(String id, String start, String end, String reconcile) =>
    _db.customStatement(
      'INSERT INTO import_batches (id, account_id, file_hash, status, '
      'statement_type, reconcile_status, period_start, period_end, '
      'created_at, committed_at) VALUES '
      "(?, 'st-bank', ?, 'committed', 'bank', ?, ?, ?, ?, ?)",
      [
        id,
        'hash-$id',
        reconcile,
        start,
        end,
        '${end}T12:00:00.000Z',
        '${end}T12:00:00.000Z',
      ],
    );

Future<void> _seedHistory() async {
  for (final c in const [
    ('salary', 'income'),
    ('groceries', 'expense'),
    ('food_delivery', 'expense'),
  ]) {
    await _db.customStatement(
      'INSERT INTO categories (id, name, type) VALUES (?, ?, ?)',
      [c.$1, c.$1, c.$2],
    );
  }
  await _account('h-bank', 'bank', opening: 1000000);
  await _account('h-cash', 'cash');
  await _account('h-card', 'creditCard');
  await _account(
    'h-wallet',
    'wallet',
    opening: 20000,
    openingDate: '2024-02-10',
  );
  await _entry(
    'e1',
    'h-bank',
    '2024-01-05',
    'credit',
    'income',
    500000,
    category: 'salary',
  );
  await _entry(
    'e2',
    'h-card',
    '2024-01-10',
    'debit',
    'expense',
    30000,
    category: 'groceries',
  );
  await _entry(
    'e3',
    'h-card',
    '2024-01-12',
    'credit',
    'refund',
    5000,
    category: 'groceries',
  );
  await _entry('e4', 'h-bank', '2024-01-15', 'credit', 'reimbursement', 8000);
  await _entry('e5', 'h-bank', '2024-01-20', 'credit', 'adjustment', 300);
  await _entry('e6', 'h-cash', '2024-01-21', 'debit', 'unclassified', 700);
  await _entry('e7', 'h-bank', '2024-01-25', 'debit', 'investment', 100000);
  await _entry('e8', 'h-bank', '2024-02-15', 'credit', 'investment', 30000);
  await _link('L1', 'transfer');
  await _entry(
    'l1-d',
    'h-bank',
    '2024-01-31',
    'debit',
    'transfer',
    40000,
    link: 'L1',
  );
  await _entry(
    'l1-c',
    'h-cash',
    '2024-02-01',
    'credit',
    'transfer',
    40000,
    link: 'L1',
  );
  await _link('L2', 'cardPayment');
  await _entry(
    'l2-d',
    'h-bank',
    '2024-02-05',
    'debit',
    'cardPayment',
    25000,
    link: 'L2',
  );
  await _entry(
    'l2-c',
    'h-card',
    '2024-02-05',
    'credit',
    'cardPayment',
    25000,
    link: 'L2',
  );
  await _entry(
    'e9',
    'h-wallet',
    '2024-02-10',
    'debit',
    'expense',
    1000,
    category: 'food_delivery',
  );
}

/// Lines as records: (source, category, paise, count).
List<(String?, String?, int, int)> _income(IncomeExpenditure statement) => [
  for (final line in statement.incomeLines)
    (line.incomeSourceId, line.categoryId, line.amount.paise, line.count),
];

/// Lines as records: (category, paise, expenses, refunds).
List<(String?, int, int, int)> _expenditure(IncomeExpenditure statement) => [
  for (final line in statement.expenditureLines)
    (line.categoryId, line.amount.paise, line.expenseCount, line.refundCount),
];

void _expectIdentity(BalanceChange result, int change) {
  expect(result.change, Money(change));
  expect(result.explained, Money(change));
  expect(result.unexplained, Money.zero);
}

void main() {
  setUp(() => _db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => _db.close());

  group('hand-built history (today 2024-12-31)', () {
    final today = LocalDate(2024, 12, 31);
    final jan = ReportPeriod.month(YearMonth(2024, 1));
    final feb = ReportPeriod.month(YearMonth(2024, 2));
    final q4 = ReportPeriod.quarter(
      FinancialYear(startYear: 2023, startMonth: 4),
      4,
    );

    setUp(_seedHistory);

    test('January 2024: income and expenditure', () async {
      final result = await _service(today).incomeExpenditure(jan);
      expect(result.period, jan);
      expect(result.income, const Money(500000));
      expect(_income(result), [(null, 'salary', 500000, 1)]);
      expect(result.expenditure, const Money(25000));
      expect(_expenditure(result), [('groceries', 25000, 1, 1)]);
      expect(result.reimbursements, const Money(8000));
      expect(result.reimbursementCount, 1);
      expect(result.saved, const Money(483000));
      expect(result.flags, ReportFlags(unclassifiedCount: 1, inTransit: true));
    });

    test('January 2024: balance change', () async {
      final result = await _service(today).balanceChange(jan);
      expect(result.saved, const Money(483000));
      expect(result.adjustments, const Money(300));
      expect(result.unclassified, const Money(-700));
      expect(result.inTransit, const Money(-40000));
      expect(result.netInvested, const Money(100000));
      expect(result.openingAdded, Money.zero);
      expect(result.opening, const Money(1000000));
      expect(result.closing, const Money(1342600));
      _expectIdentity(result, 342600);
      expect(result.flags, ReportFlags(unclassifiedCount: 1, inTransit: true));
    });

    test('February 2024', () async {
      final service = _service(today);
      final statement = await service.incomeExpenditure(feb);
      expect(statement.income, Money.zero);
      expect(statement.incomeLines, isEmpty);
      expect(statement.expenditure, const Money(1000));
      expect(statement.saved, const Money(-1000));
      final result = await service.balanceChange(feb);
      expect(result.saved, const Money(-1000));
      expect(result.adjustments, Money.zero);
      expect(result.unclassified, Money.zero);
      expect(result.inTransit, const Money(40000));
      expect(result.netInvested, const Money(-30000));
      expect(result.openingAdded, const Money(20000));
      expect(result.opening, const Money(1342600));
      expect(result.closing, const Money(1431600));
      _expectIdentity(result, 89000);
      expect(result.flags, ReportFlags(inTransit: true));
      expect(statement.flags, result.flags);
    });

    test('Q4 of FY 2023-24 (April start)', () async {
      expect(q4.from, LocalDate(2024, 1, 1));
      expect(q4.to, LocalDate(2024, 3, 31));
      final result = await _service(today).balanceChange(q4);
      expect(result.saved, const Money(482000));
      expect(result.inTransit, Money.zero);
      expect(result.flags.inTransit, isFalse);
      expect(result.netInvested, const Money(70000));
      expect(result.openingAdded, const Money(20000));
      _expectIdentity(result, 431600);
      expect(result.flags, ReportFlags(unclassifiedCount: 1));
    });

    test('manual accounts never raise statement flags', () async {
      final result = await _service(today)
          .incomeExpenditure(ReportPeriod.calendarYear(2024));
      expect(result.flags.incompleteStatementMonths, 0);
      expect(result.flags.missingStatementMonths, 0);
    });
  });

  group('statement flags', () {
    final janToMay = ReportPeriod.custom(
      LocalDate(2024, 1, 1),
      LocalDate(2024, 5, 31),
    );

    setUp(() async {
      await _account(
        'st-bank',
        'bank',
        openingDate: '2024-01-10',
        tracking: 'statement',
      );
      await _account(
        'st-archived',
        'bank',
        tracking: 'statement',
        archived: true,
      );
      await _account('st-manual', 'bank');
      await _batch('b-feb', '2024-02-01', '2024-02-29', 'reconciled');
      await _batch('b-mar', '2024-03-01', '2024-03-31', 'acceptedIncomplete');
    });

    test(
      'ended months after the account opened count (today 2024-05-15)',
      () async {
        final service = _service(LocalDate(2024, 5, 15));
        final expected = ReportFlags(
          incompleteStatementMonths: 1,
          missingStatementMonths: 1,
        );
        expect((await service.incomeExpenditure(janToMay)).flags, expected);
        expect((await service.balanceChange(janToMay)).flags, expected);
      },
    );

    test('a month ending today has not ended (today 2024-04-30)', () async {
      final service = _service(LocalDate(2024, 4, 30));
      final expected = ReportFlags(incompleteStatementMonths: 1);
      expect((await service.incomeExpenditure(janToMay)).flags, expected);
      expect((await service.balanceChange(janToMay)).flags, expected);
    });

    test('February 2024 alone is clean', () async {
      final service = _service(LocalDate(2024, 5, 15));
      final feb = ReportPeriod.month(YearMonth(2024, 2));
      expect((await service.incomeExpenditure(feb)).flags, ReportFlags.none);
      expect((await service.balanceChange(feb)).flags, ReportFlags.none);
    });

    test('an account opened on the 1st counts its first month', () async {
      await _account(
        'st-first',
        'bank',
        openingDate: '2024-04-01',
        tracking: 'statement',
      );
      final service = _service(LocalDate(2024, 5, 15));
      final april = ReportPeriod.month(YearMonth(2024, 4));
      expect(
        (await service.balanceChange(april)).flags,
        ReportFlags(missingStatementMonths: 2),
      );
    });
  });
}
