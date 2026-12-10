import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/ledger_validator.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:expense_manager/features/reports/services/spending_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

final _clock = FixedClock(
  DateTime.utc(2024, 12, 31),
  today: LocalDate(2024, 12, 31),
);

({SpendingService spending, ReportService reports}) _services(AppDatabase db) {
  final queries = ReportQueries(db);
  final reports = ReportService(
    queries: queries,
    imports: ImportRepository(db, clock: _clock, ids: SequentialIdGenerator()),
    clock: _clock,
  );
  return (
    spending: SpendingService(
      queries: queries,
      reports: reports,
      categories: _categories(db),
    ),
    reports: reports,
  );
}

CategoryRepository _categories(AppDatabase db) => CategoryRepository(
  database: db,
  clock: _clock,
  ids: SequentialIdGenerator(),
);

ReportPeriod _month(int year, int month) =>
    ReportPeriod.month(YearMonth(year, month));

void main() {
  group('hand-built ledger', () {
    late AppDatabase db;
    late SpendingService spending;
    late ReportService reports;
    late CategoryRepository categories;

    Future<void> expense(
      String id,
      String date,
      int paise,
      String? category, {
      String kind = 'expense',
    }) => db.customStatement(
      'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
      'direction, kind, category_id, owner_id, source, created_at, '
      "updated_at) VALUES (?, 'bank', ?, ?, 'debit', ?, ?, 'default', "
      "'manual', ?, ?)",
      [
        id,
        date,
        paise,
        kind,
        category,
        '${date}T12:00:00.000Z',
        '${date}T12:00:00.000Z',
      ],
    );

    Future<void> tag(String tagId, List<String> entries) async {
      await db.customStatement('INSERT INTO tags (id, name) VALUES (?, ?)', [
        tagId,
        'Tag $tagId',
      ]);
      for (final entry in entries) {
        await db.customStatement(
          'INSERT INTO entry_tags (entry_id, tag_id) VALUES (?, ?)',
          [entry, tagId],
        );
      }
    }

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      categories = _categories(db);
      await categories.seedCategories();
      // The defaults keep groceries top level; this test files it under food.
      await categories.editCategory(
        id: 'groceries',
        name: 'Groceries',
        archived: false,
        parentId: 'food',
      );
      await db.customStatement(
        'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
        "tracking) VALUES ('bank', 'Bank', 'bank', 0, '2023-01-01', "
        "'manual')",
      );
      await expense('g1', '2023-03-10', 8000, 'groceries');
      await expense('g2', '2024-02-10', 10000, 'groceries');
      await expense('g3', '2024-03-10', 12500, 'groceries');
      await expense('r1', '2024-03-12', 3000, 'restaurants');
      final services = _services(db);
      spending = services.spending;
      reports = services.reports;
    });
    tearDown(() => db.close());

    test('TEST-1 b: an archived category keeps its line and total', () async {
      await db.customStatement(
        "UPDATE categories SET archived = 1 WHERE id IN ('food', 'restaurants')",
      );
      final result = await spending.byCategory(_month(2024, 3));
      expect(result.total, const Money(15500));
      final line = result.lines.single;
      expect(line.categoryId, 'food');
      expect(line.childrenTotal, const Money(15500));
      final archived = line.children.singleWhere(
        (c) => c.categoryId == 'restaurants',
      );
      expect(archived.amount, const Money(3000));
    });

    test('vsPrevious with today: a running month is compared with the same '
        'days of the month before (REP-3)', () async {
      // 9 Mar: compare with 1–9 Feb, which is before g2 (10 Feb).
      final early = await spending.vsPrevious(
        _month(2024, 3),
        today: LocalDate(2024, 3, 9),
      );
      expect(
        early.previous!.period,
        ReportPeriod.custom(LocalDate(2024, 2, 1), LocalDate(2024, 2, 9)),
      );
      expect(early.previousTotal, Money.zero);
      expect(early.totalGrowthBp, isNull);
      // 10 Mar: 1–10 Feb now holds g2.
      final onTenth = await spending.vsPrevious(
        _month(2024, 3),
        today: LocalDate(2024, 3, 10),
      );
      expect(onTenth.previousTotal, const Money(10000));
      // Once March has ended: the whole of February, as before.
      final after = await spending.vsPrevious(
        _month(2024, 3),
        today: LocalDate(2024, 4, 2),
      );
      expect(after.previous!.period, _month(2024, 2));
    });

    test('vsPrevious(Mar 2024) compares with Feb 2024', () async {
      final result = await spending.vsPrevious(_month(2024, 3));
      expect(result.current.total, const Money(15500));
      expect(result.previous!.period, _month(2024, 2));
      expect(result.previousTotal, const Money(10000));
      expect(result.totalGrowthBp, 5500);
      final food = result.categories.single;
      expect(food.categoryId, 'food');
      expect(food.current, const Money(15500));
      expect(food.previous, const Money(10000));
      expect(food.growthBp, 5500);
      final line = result.current.lines.single;
      expect(line.own, Money.zero);
      expect(line.childrenTotal, const Money(15500));
      expect(line.children.map((c) => c.categoryId), [
        'groceries',
        'restaurants',
      ]);
    });

    test('vsLastYear(Mar 2024) compares with Mar 2023', () async {
      final result = await spending.vsLastYear(_month(2024, 3));
      expect(result.previous!.period, _month(2023, 3));
      expect(result.previousTotal, const Money(8000));
      expect(result.totalGrowthBp, 9375);
      expect(result.categories.single.growthBp, 9375);
    });

    test('roll-up uses the current parent from the repository', () async {
      await categories.editCategory(
        id: 'groceries',
        name: 'Groceries',
        archived: false,
        parentId: null,
      );
      final result = await spending.byCategory(_month(2024, 3));
      expect(result.lines.map((l) => l.categoryId), ['groceries', 'food']);
      expect(result.lines.first.own, const Money(12500));
      expect(result.total, const Money(15500));
    });

    group('tag filter', () {
      final may = _month(2024, 5);

      setUp(() async {
        await expense('t1', '2024-05-02', 1000, 'groceries');
        await expense('t2', '2024-05-03', 2000, 'restaurants');
        await expense('t3', '2024-05-04', 4000, 'food');
        await expense('t4', '2024-05-05', 8000, 'shopping');
        await expense('u1', '2024-05-06', 500, null, kind: 'unclassified');
        await tag('tag-a', ['t1', 't2']);
        await tag('tag-b', ['t1', 't4']);
      });

      test('only the tagged expenses count', () async {
        final all = await spending.byCategory(may);
        expect(all.total, const Money(15000));
        final result = await spending.byCategory(may, tagId: 'tag-a');
        expect(result.tagId, 'tag-a');
        expect(result.total, const Money(3000));
        expect(result.lines.map((l) => l.categoryId), ['food']);
        expect(result.lines.single.own, Money.zero);
        expect(result.lines.single.childrenTotal, const Money(3000));
      });

      test('an entry with two tags counts once under either filter', () async {
        final b = await spending.byCategory(may, tagId: 'tag-b');
        expect(b.total, const Money(9000));
        expect(b.lines.map((l) => l.categoryId), ['shopping', 'food']);
        expect(b.lines.last.total, const Money(1000));
      });

      test(
        'an unknown tag gives an empty result with the period flags',
        () async {
          final result = await spending.byCategory(may, tagId: 'no-such-tag');
          expect(result.lines, isEmpty);
          expect(result.total, Money.zero);
          expect(result.flags, await reports.flags(may));
          expect(result.flags.unclassifiedCount, 1);
        },
      );

      test('flags with a tag filter equal the period flags', () async {
        final result = await spending.byCategory(may, tagId: 'tag-a');
        final flags = await reports.flags(may);
        expect(result.flags, flags);
        expect(flags.unclassifiedCount, 1);
        final comparison = await spending.vsPrevious(may, tagId: 'tag-a');
        expect(comparison.previous!.tagId, 'tag-a');
        expect(
          comparison.previous!.flags,
          await reports.flags(_month(2024, 4)),
        );
        expect(comparison.previousTotal, Money.zero);
        expect(comparison.totalGrowthBp, isNull);
      });
    });
  });

  group('synthetic history', () {
    const calculator = LedgerCalculator();
    late AppDatabase db;
    late SpendingService spending;
    late List<Account> accounts;
    late List<LedgerTransaction> entries;

    setUpAll(() async {
      db = AppDatabase(NativeDatabase.memory());
      await seedSyntheticHistory(db);
      await seedReportExtras(db);
      spending = _services(db).spending;
      accounts = await PersonalRepository(
        database: db,
        clock: _clock,
        ids: SequentialIdGenerator(),
      ).accounts();
      entries = [
        for (final row in await db.select(db.ledgerEntries).get())
          ledgerEntryFromRow(row),
      ];
    });
    tearDownAll(() => db.close());

    Money purchases(Iterable<LedgerTransaction> transactions, ReportPeriod p) =>
        calculator
            .report(
              accounts: accounts,
              transactions: transactions,
              view: LedgerView.purchases,
              from: p.from,
              to: p.to,
            )
            .total;

    test('every month 2021-04..2026-03 matches the calculator', () async {
      var nonZero = 0;
      for (var i = 0; i < 60; i++) {
        final period = ReportPeriod.month(YearMonth(2021, 4).addMonths(i));
        final result = await spending.byCategory(period);
        expect(result.total, purchases(entries, period), reason: '$period');
        expect(
          result.total,
          _lineSum(result),
          reason: 'lines add up to the grand total',
        );
        if (!result.total.isZero) nonZero++;
      }
      expect(nonZero, greaterThan(50));
    });

    test('FY 2023-24 with syn-tag-goa matches the calculator on the tagged '
        'entries', () async {
      final fy = ReportPeriod.financialYear(
        FinancialYear(startYear: 2023, startMonth: 4),
      );
      final links = await db
          .customSelect(
            "SELECT entry_id FROM entry_tags WHERE tag_id = 'syn-tag-goa'",
          )
          .get();
      final tagged = {for (final row in links) row.read<String>('entry_id')};
      final expected = purchases(
        entries.where((e) => tagged.contains(e.id)),
        fy,
      );
      final result = await spending.byCategory(fy, tagId: 'syn-tag-goa');
      expect(result.total, expected);
      expect(result.total.isZero, isFalse);
      expect(result.total, isNot((await spending.byCategory(fy)).total));
    });
  });
}

/// Sum of the line totals (each line is own + children, so leaves once).
Money _lineSum(SpendingByCategory result) =>
    result.lines.map((line) => line.total).total;
