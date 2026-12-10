import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/data/budget_repository.dart';
import 'package:expense_manager/features/budgets/domain/budget_month.dart';
import 'package:expense_manager/features/budgets/domain/budget_status.dart';
import 'package:expense_manager/features/budgets/services/budget_service.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:expense_manager/features/reports/services/spending_service.dart';
import 'package:flutter_test/flutter_test.dart';

// Today is well after every month the tests read.
final _clock = FixedClock(
  DateTime.utc(2024, 12, 31),
  today: LocalDate(2024, 12, 31),
);

final _feb = YearMonth(2024, 2);
final _mar = YearMonth(2024, 3);

void main() {
  late AppDatabase db;
  late BudgetRepository repo;
  late CategoryRepository categories;
  late SpendingService spending;
  late BudgetService service;

  Future<void> entry(
    String id,
    String account,
    String date,
    String direction,
    String kind,
    int paise, {
    String? category,
    String? link,
  }) => db.customStatement(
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

  Future<void> expense(
    String id,
    String account,
    String date,
    int paise,
    String? c,
  ) => entry(id, account, date, 'debit', 'expense', paise, category: c);

  Future<void> refund(String id, String date, int paise, String category) =>
      entry(id, 'bank', date, 'credit', 'refund', paise, category: category);

  /// A linked movement: [from] is debited, [to] credited, same date.
  Future<void> movement(
    String link,
    String kind,
    String from,
    String to,
    int paise,
  ) async {
    await db.customStatement(
      'INSERT INTO movement_links (id, kind) VALUES (?, ?)',
      [link, kind],
    );
    await entry(
      '$link-out',
      from,
      '2024-03-15',
      'debit',
      kind,
      paise,
      link: link,
    );
    await entry(
      '$link-in',
      to,
      '2024-03-15',
      'credit',
      kind,
      paise,
      link: link,
    );
  }

  Future<int> budgetRows() async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM budgets').getSingle())
          .read<int>('n');

  BudgetLine line(BudgetMonthView view, String id) =>
      view.lines.singleWhere((l) => l.categoryId == id);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    categories = CategoryRepository(
      database: db,
      clock: _clock,
      ids: SequentialIdGenerator(),
    );
    await categories.seedCategories();
    for (final (id, type) in [
      ('bank', 'bank'),
      ('card', 'creditCard'),
      ('savings', 'bank'),
    ]) {
      await db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
        "tracking) VALUES (?, ?, ?, 0, '2023-01-01', 'manual')",
        [id, 'Account $id', type],
      );
    }
    // March 2024: food's own, a child on the card (purchases view), a refund
    // on another child, a card bill payment and a transfer.
    await expense('f1', 'bank', '2024-03-05', 30000, 'food');
    await expense('f2', 'card', '2024-03-06', 20000, 'food_delivery');
    await refund('f3', '2024-03-07', 5000, 'restaurants');
    await movement('cp', 'cardPayment', 'bank', 'card', 40000);
    await movement('tr', 'transfer', 'bank', 'savings', 10000);
    await expense('t1', 'bank', '2024-03-08', 12000, 'fuel');
    repo = BudgetRepository(db);
    await repo.setTemplate('food', const Money(100000));
    await repo.setTemplate('transport', const Money(10000));
    final queries = ReportQueries(db);
    final reports = ReportService(
      queries: queries,
      imports: ImportRepository(
        db,
        clock: _clock,
        ids: SequentialIdGenerator(),
      ),
      clock: _clock,
    );
    spending = SpendingService(
      queries: queries,
      reports: reports,
      categories: categories,
    );
    service = BudgetService(
      budgets: repo,
      spending: spending,
      categories: categories,
    );
  });

  group('hand-built March 2024', () {
    setUp(() => service.ensureMonth(_mar));

    test('food rolls up children, purchases view, no movements', () async {
      final view = await service.month(_mar);
      expect(view.exists, isTrue);
      final food = line(view, 'food');
      expect(food.planned, const Money(100000));
      expect(food.actual, const Money(45000));
      expect(food.status, BudgetStatus.ok);
      expect(food.usedBp, 4500);
      // The bill payment and the transfer reach no line at all.
      expect(view.unbudgeted, isEmpty);
      expect(view.unbudgetedActual, Money.zero);
    });

    test('transport is over through its child fuel', () async {
      final transport = line(await service.month(_mar), 'transport');
      expect(transport.planned, const Money(10000));
      expect(transport.actual, const Money(12000));
      expect(transport.status, BudgetStatus.over);
      expect(transport.usedBp, 12000);
    });

    test('the last day of the month counts, the next day does not', () async {
      await expense('f4', 'bank', '2024-03-31', 40000, 'food');
      await expense('f5', 'bank', '2024-04-01', 50000, 'food');
      final food = line(await service.month(_mar), 'food');
      expect(food.actual, const Money(85000));
      expect(food.status, BudgetStatus.warning);
      expect(food.usedBp, 8500);
    });

    test('totals, order, flags and the spending invariant', () async {
      await expense('s1', 'bank', '2024-03-20', 7000, 'shopping');
      await expense('u1', 'bank', '2024-03-21', 300, null);
      final view = await service.month(_mar);
      final month = await spending.byCategory(ReportPeriod.month(_mar));
      expect(view.month, _mar);
      expect(view.lines.map((l) => l.categoryId), ['food', 'transport']);
      expect(view.planned, const Money(110000));
      expect(view.actual, const Money(57000));
      expect(view.unbudgeted.map((u) => u.categoryId), ['shopping', null]);
      expect(view.unbudgetedActual, const Money(7300));
      expect(view.actual + view.unbudgetedActual, month.total);
      expect(view.flags, month.flags);
    });

    test('refunds above spending give a negative actual, none', () async {
      await repo.setPlanned(_mar, 'groceries', const Money(10000));
      await expense('g1', 'bank', '2024-03-10', 1000, 'groceries');
      await refund('g2', '2024-03-11', 3000, 'groceries');
      final groceries = line(await service.month(_mar), 'groceries');
      expect(groceries.actual, const Money(-2000));
      expect(groceries.status, BudgetStatus.none);
      expect(groceries.usedBp, -2000);
    });
  });

  test('month() without rows writes nothing and shows spending', () async {
    expect(await budgetRows(), 0);
    final view = await service.month(_mar);
    expect(await budgetRows(), 0);
    expect(view.exists, isFalse);
    expect(view.lines, isEmpty);
    expect(view.planned, Money.zero);
    expect(view.actual, Money.zero);
    expect(view.unbudgeted.map((u) => u.categoryId), ['food', 'transport']);
    expect(view.unbudgeted.map((u) => u.actual), const [
      Money(45000),
      Money(12000),
    ]);
    expect(view.unbudgetedActual, const Money(57000));
  });

  test('ensureMonth is safe to repeat and keeps hand edits', () async {
    expect(await service.ensureMonth(_mar), 2);
    expect(await service.ensureMonth(_mar), 0);
    expect(await budgetRows(), 2);
    var view = await service.month(_mar);
    expect(view.lines.map((l) => l.categoryId), ['food', 'transport']);
    await repo.setPlanned(_mar, 'food', const Money(70000));
    expect(await service.ensureMonth(_mar), 0);
    view = await service.month(_mar);
    expect(line(view, 'food').planned, const Money(70000));
    expect(line(view, 'food').usedBp, 6429);
  });

  test('an archived category keeps its past line and actual', () async {
    await repo.setPlanned(_feb, 'shopping', const Money(5000));
    await expense('a1', 'bank', '2024-02-10', 4500, 'shopping');
    await categories.editCategory(
      id: 'shopping',
      name: 'Shopping',
      archived: true,
      parentId: null,
    );
    final view = await service.month(_feb);
    final shopping = line(view, 'shopping');
    expect(shopping.actual, const Money(4500));
    expect(shopping.status, BudgetStatus.warning);
    expect(shopping.usedBp, 9000);
  });

  test('a budget row on a non-top-level category is invalid', () async {
    // Only reachable by bypassing the repository rules.
    await db.customStatement(
      'INSERT INTO budgets (owner_id, month, category_id, planned_paise) '
      "VALUES ('default', '2024-03', 'fuel', 100)",
    );
    await expectLater(
      service.month(_mar),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Invalid budget row',
        ),
      ),
    );
  });
}
