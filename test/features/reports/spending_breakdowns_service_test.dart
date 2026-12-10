import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/spend_view.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:expense_manager/features/reports/services/spending_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';
import '../../helpers/synthetic_report_extras.dart';

final _clock = FixedClock(
  DateTime.utc(2024, 12, 31),
  today: LocalDate(2024, 12, 31),
);

({ReportQueries queries, SpendingService spending, ReportService reports})
_services(AppDatabase db) {
  final queries = ReportQueries(db);
  final reports = ReportService(
    queries: queries,
    imports: ImportRepository(db, clock: _clock, ids: SequentialIdGenerator()),
    clock: _clock,
  );
  return (
    queries: queries,
    reports: reports,
    spending: SpendingService(
      queries: queries,
      reports: reports,
      categories: CategoryRepository(
        database: db,
        clock: _clock,
        ids: SequentialIdGenerator(),
      ),
    ),
  );
}

ReportPeriod _month(int year, int month) =>
    ReportPeriod.month(YearMonth(year, month));

void main() {
  group('hand-built ledger', () {
    final march = _month(2024, 3);
    late AppDatabase db;
    late SpendingService spending;
    late ReportService reports;

    Future<void> account(
      String id,
      String type, {
      String owner = 'default',
      String tracking = 'manual',
    }) => db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
      "tracking, owner_id) VALUES (?, ?, ?, 0, '2023-01-01', ?, ?)",
      [id, id, type, tracking, owner],
    );

    Future<void> entry(
      String id,
      String account,
      String date,
      int paise, {
      String direction = 'debit',
      String kind = 'expense',
      String? merchant,
      String owner = 'default',
      String? link,
    }) => db.customStatement(
      'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
      'direction, kind, merchant, link_group_id, owner_id, source, '
      'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, '
      "'manual', ?, ?)",
      [
        id,
        account,
        date,
        paise,
        direction,
        kind,
        merchant,
        link,
        owner,
        '${date}T12:00:00.000Z',
        '${date}T12:00:00.000Z',
      ],
    );

    Future<void> tag(
      String id,
      List<String> entries, {
      String owner = 'default',
      bool archived = false,
    }) async {
      await db.customStatement(
        'INSERT INTO tags (id, name, owner_id, archived) VALUES (?, ?, ?, ?)',
        [id, 'Tag $id', owner, archived ? 1 : 0],
      );
      for (final entry in entries) {
        await db.customStatement(
          'INSERT INTO entry_tags (entry_id, tag_id) VALUES (?, ?)',
          [entry, id],
        );
      }
    }

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await account('bank', 'bank');
      await account('card', 'creditCard');
      await entry('e1', 'card', '2024-03-02', 1200, merchant: 'Cafe A');
      await entry('e2', 'bank', '2024-03-05', 800, merchant: 'Cafe A');
      await entry('e3', 'bank', '2024-03-07', 500);
      await entry(
        'e4',
        'card',
        '2024-03-09',
        200,
        direction: 'credit',
        kind: 'refund',
        merchant: 'Cafe A',
      );
      await db.customStatement(
        "INSERT INTO movement_links (id, kind) VALUES ('L1', 'cardPayment')",
      );
      await entry(
        'p1',
        'bank',
        '2024-03-20',
        1000,
        kind: 'cardPayment',
        merchant: 'Card Co',
        link: 'L1',
      );
      await entry(
        'p2',
        'card',
        '2024-03-20',
        1000,
        direction: 'credit',
        kind: 'cardPayment',
        merchant: 'Card Co',
        link: 'L1',
      );
      await entry('e5', 'bank', '2024-04-01', 999, merchant: 'Cafe A');
      await tag('t-trip', ['e1', 'e3']);
      await tag('t-food', ['e1']);
      final services = _services(db);
      spending = services.spending;
      reports = services.reports;
    });
    tearDown(() => db.close());

    test('byMerchant(March) nets refunds and skips the card payment', () async {
      final result = await spending.byMerchant(march);
      expect(result.period, march);
      expect(result.tagId, isNull);
      expect(result.lines.map((l) => (l.merchant, l.amount.paise, l.count)), [
        ('Cafe A', 1800, 3),
        (null, 500, 1),
      ]);
      expect(result.total, const Money(2300));
      expect(result.flags, await reports.flags(march));
    });

    test('byMerchant with a tag only counts the tagged entries', () async {
      final result = await spending.byMerchant(march, tagId: 't-trip');
      expect(result.tagId, 't-trip');
      expect(result.lines.map((l) => (l.merchant, l.amount.paise, l.count)), [
        ('Cafe A', 1200, 1),
        (null, 500, 1),
      ]);
      expect(result.total, const Money(1700));
      expect(result.flags, await reports.flags(march));
    });

    test('byMerchant with an unknown tag is empty', () async {
      final result = await spending.byMerchant(march, tagId: 'nope');
      expect(result.lines, isEmpty);
      expect(result.total, Money.zero);
    });

    test('byTag(March) lists each tag with its own total', () async {
      final result = await spending.byTag(march);
      expect(result.period, march);
      expect(result.lines.map((l) => (l.tagId, l.amount.paise, l.count)), [
        ('t-trip', 1700, 2),
        ('t-food', 1200, 1),
      ]);
      expect(result.flags, await reports.flags(march));
    });

    test('an empty period has no merchant or tag lines', () async {
      final may = _month(2024, 5);
      expect((await spending.byMerchant(may)).lines, isEmpty);
      expect((await spending.byTag(may)).lines, isEmpty);
    });

    test('another profile\'s tag and entries do not appear', () async {
      await db.customStatement(
        "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
      );
      await account('o-bank', 'bank', owner: 'other');
      await entry(
        'o1',
        'o-bank',
        '2024-03-10',
        7000,
        merchant: 'Other Shop',
        owner: 'other',
      );
      await entry('x1', 'bank', '2024-03-11', 3000, merchant: 'Mine Shop');
      await tag('o-tag', ['o1', 'x1'], owner: 'other');

      final merchants = await spending.byMerchant(march);
      expect(
        merchants.lines.map((l) => l.merchant),
        isNot(contains('Other Shop')),
      );
      expect(merchants.total, const Money(5300));
      final tags = await spending.byTag(march);
      expect(tags.lines.map((l) => l.tagId), ['t-trip', 't-food']);
      final filtered = await spending.byMerchant(march, tagId: 'o-tag');
      expect(filtered.lines, isEmpty);
      expect((await spending.byCategory(march, tagId: 'o-tag')).lines, isEmpty);
    });

    test('an archived tag is still listed', () async {
      await entry('a1', 'bank', '2024-03-12', 400, merchant: 'Old Shop');
      await tag('t-old', ['a1'], archived: true);
      final result = await spending.byTag(march);
      expect(result.lines.map((l) => (l.tagId, l.amount.paise)), [
        ('t-trip', 1700),
        ('t-food', 1200),
        ('t-old', 400),
      ]);
    });

    test('a tag with no entries in the period is not listed', () async {
      await tag('t-april', ['e5']);
      await tag('t-unused', []);
      final march = await spending.byTag(_month(2024, 3));
      expect(march.lines.map((l) => l.tagId), ['t-trip', 't-food']);
      final april = await spending.byTag(_month(2024, 4));
      expect(april.lines.map((l) => (l.tagId, l.amount.paise)), [
        ('t-april', 999),
      ]);
    });

    test('TEST-1 a: unclean period flags reach every breakdown', () async {
      await account('st-bank', 'bank', tracking: 'statement');
      await entry('u1', 'bank', '2024-03-20', 300, kind: 'unclassified');
      final expected = await reports.flags(march);
      expect(expected.unclassifiedCount, 1);
      expect(expected.missingStatementMonths, 1);
      expect((await spending.byMerchant(march)).flags, expected);
      expect(
        (await spending.byMerchant(march, tagId: 't-trip')).flags,
        expected,
      );
      expect((await spending.byTag(march)).flags, expected);
    });

    test('a tag of only non-spending entries is not listed', () async {
      await tag('t-pay', ['p1']);
      final result = await spending.byTag(march);
      expect(result.lines.map((l) => l.tagId), isNot(contains('t-pay')));
    });
  });

  group('synthetic history', () {
    late AppDatabase db;
    late ReportQueries queries;
    late SpendingService spending;

    setUpAll(() async {
      db = AppDatabase(NativeDatabase.memory());
      await seedSyntheticHistory(db);
      await seedReportExtras(db);
      final services = _services(db);
      queries = services.queries;
      spending = services.spending;
    });
    tearDownAll(() => db.close());

    test('merchant totals equal the purchases spending total', () async {
      for (final period in [
        _month(2021, 4),
        _month(2024, 2),
        _month(2026, 3),
      ]) {
        final result = await spending.byMerchant(period);
        final facts = await queries.facts(period);
        expect(
          result.total,
          spendTotal(facts, LedgerView.purchases),
          reason: '$period',
        );
        expect(
          result.lines.map((l) => l.amount).total,
          result.total,
          reason: '$period lines',
        );
      }
    });

    test('FY 2023-24 tag amounts equal byCategory with that tag', () async {
      final fy = ReportPeriod.financialYear(
        FinancialYear(startYear: 2023, startMonth: 4),
      );
      final result = await spending.byTag(fy);
      expect(result.lines, isNotEmpty);
      for (final line in result.lines) {
        final byCategory = await spending.byCategory(fy, tagId: line.tagId);
        expect(line.amount, byCategory.total, reason: line.tagId);
      }
    });
  });
}
