import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;
late ReportQueries _queries;

Future<void> _account(String id, {String owner = defaultProfileId}) =>
    _db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
      "tracking, archived, owner_id) VALUES (?, ?, 'bank', 0, '2020-01-01', "
      "'manual', 0, ?)",
      [id, 'Account $id', owner],
    );

Future<void> _entry(
  String id,
  String date, {
  String kind = 'expense',
  String direction = 'debit',
  int paise = 1000,
  String account = 'bank',
  String owner = defaultProfileId,
  String? category,
  String? merchant,
}) => _db.customStatement(
  'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
  'direction, kind, category_id, merchant, owner_id, source, created_at, '
  "updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'manual', ?, ?)",
  [
    id,
    account,
    date,
    paise,
    direction,
    kind,
    category,
    merchant,
    owner,
    '${date}T12:00:00.000Z',
    '${date}T12:00:00.000Z',
  ],
);

/// Rows of another profile: on its own account, on a default account, and a
/// default-owned row on its account.
Future<void> _otherOwnerRows() async {
  await _db.customStatement(
    "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
  );
  await _account('o-bank', owner: 'other');
  await _entry(
    'o1',
    '2020-01-02',
    account: 'o-bank',
    owner: 'other',
    merchant: 'Foreign',
  );
  await _entry('o2', '2020-01-03', owner: 'other', merchant: 'Foreign2');
  await _entry('o3', '2020-01-04', account: 'o-bank', merchant: 'Foreign3');
}

void main() {
  setUp(() async {
    _db = AppDatabase(NativeDatabase.memory());
    _queries = ReportQueries(_db);
    final clock = FixedClock(
      DateTime.utc(2024, 6, 30),
      today: LocalDate(2024, 6, 30),
    );
    await CategoryRepository(
      database: _db,
      clock: clock,
      ids: SequentialIdGenerator(),
    ).seedCategories();
    await _account('bank');
  });
  tearDown(() => _db.close());

  group('firstEntryDate', () {
    test('no entries → null', () async {
      expect(await _queries.firstEntryDate(), isNull);
    });

    test('the earliest entry of any kind', () async {
      await _entry('x', '2024-03-05');
      await _entry('i', '2024-02-29', kind: 'income', direction: 'credit');
      expect(await _queries.firstEntryDate(), LocalDate(2024, 2, 29));
    });

    test('another owner\'s entries are ignored', () async {
      await _otherOwnerRows();
      expect(await _queries.firstEntryDate(), isNull);
      await _entry('x', '2024-03-05');
      expect(await _queries.firstEntryDate(), LocalDate(2024, 3, 5));
    });
  });

  group('merchantsBefore', () {
    test('any kind, strictly before the date, nulls left out', () async {
      await _entry(
        'r',
        '2024-03-10',
        kind: 'refund',
        direction: 'credit',
        merchant: 'Refunder',
      );
      await _entry('d', '2024-03-31', merchant: 'DayBefore');
      await _entry('d2', '2024-03-20', merchant: 'DayBefore');
      await _entry('s', '2024-04-01', merchant: 'SameDay');
      await _entry('n', '2024-03-01');
      expect(await _queries.merchantsBefore(LocalDate(2024, 4, 1)), {
        'Refunder',
        'DayBefore',
      });
    });

    test('another owner\'s merchants are ignored', () async {
      await _otherOwnerRows();
      expect(await _queries.merchantsBefore(LocalDate(2024, 4, 1)), isEmpty);
    });
  });

  group('expenses', () {
    test('expense entries in the range, inclusive, by date then id', () async {
      await _entry(
        'b',
        '2024-04-30',
        category: 'food',
        merchant: 'Shop',
        paise: 2500,
      );
      await _entry('a', '2024-04-30', paise: 1500);
      await _entry('first', '2023-10-01', category: 'fuel', paise: 700);
      await _entry('before', '2023-09-30');
      await _entry('after', '2024-05-01');
      await _entry('inc', '2024-04-10', kind: 'income', direction: 'credit');
      await _entry('ref', '2024-04-11', kind: 'refund', direction: 'credit');
      final found = await _queries.expenses(
        LocalDate(2023, 10, 1),
        LocalDate(2024, 4, 30),
      );
      expect(found.map((e) => e.entryId), ['first', 'a', 'b']);
      final b = found.last;
      expect(b.date, LocalDate(2024, 4, 30));
      expect(b.categoryId, 'food');
      expect(b.merchant, 'Shop');
      expect(b.amount, const Money(2500));
      expect(found[1].categoryId, isNull);
      expect(found[1].merchant, isNull);
    });

    test('another owner\'s expenses are ignored', () async {
      await _otherOwnerRows();
      expect(
        await _queries.expenses(LocalDate(2020, 1, 1), LocalDate(2020, 12, 31)),
        isEmpty,
      );
    });
  });
}
