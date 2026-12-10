import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = 9223372036854775807;
const _min = -9223372036854775808;

late AppDatabase _db;
late ReportQueries _queries;

final _march = ReportPeriod.month(YearMonth(2024, 3));
final _april = ReportPeriod.month(YearMonth(2024, 4));

Future<void> _account(
  String id, {
  String type = 'bank',
  int opening = 0,
  String openingDate = '2024-01-01',
  bool archived = false,
  String owner = defaultProfileId,
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  'archived, owner_id) VALUES (?, ?, ?, ?, ?, ?, ?)',
  [id, 'Account $id', type, opening, openingDate, archived ? 1 : 0, owner],
);

Future<void> _entry(
  String id,
  String account,
  String date,
  int paise, {
  String direction = 'debit',
  String kind = 'expense',
  String? category,
  String? incomeSource,
  String? link,
  String owner = defaultProfileId,
}) => _db.customStatement(
  'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
  'direction, kind, category_id, income_source_id, link_group_id, owner_id, '
  'source, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '
  "'manual', ?, ?)",
  [
    id,
    account,
    date,
    paise,
    direction,
    kind,
    category,
    incomeSource,
    link,
    owner,
    '${date}T12:00:00.000Z',
    '${date}T12:00:00.000Z',
  ],
);

/// A linked pair: debit on [from] at [debitDate], credit on [to] at
/// [creditDate].
Future<void> _pair(
  String link,
  String from,
  String debitDate,
  String to,
  String creditDate,
  int paise, {
  String kind = 'transfer',
  String owner = defaultProfileId,
}) async {
  await _db.customStatement(
    'INSERT INTO movement_links (id, kind) VALUES (?, ?)',
    [link, kind],
  );
  await _entry(
    '$link-d',
    from,
    debitDate,
    paise,
    kind: kind,
    link: link,
    owner: owner,
  );
  await _entry(
    '$link-c',
    to,
    creditDate,
    paise,
    direction: 'credit',
    kind: kind,
    link: link,
    owner: owner,
  );
}

void main() {
  setUp(() async {
    _db = AppDatabase(NativeDatabase.memory());
    _queries = ReportQueries(_db);
    for (final c in const [('food', 'expense'), ('fun', 'expense')]) {
      await _db.customStatement(
        'INSERT INTO categories (id, name, type) VALUES (?, ?, ?)',
        [c.$1, c.$1, c.$2],
      );
    }
    for (final s in const ['src-a', 'src-b']) {
      await _db.customStatement(
        'INSERT INTO income_sources (id, name, type) VALUES (?, ?, ?)',
        [s, s, 'salary'],
      );
    }
  });
  tearDown(() => _db.close());

  test('empty: no facts; balances list every account at its opening', () async {
    await _account('b-open', opening: 500, openingDate: '2024-02-01');
    await _account('a-later', opening: 900, openingDate: '2024-05-01');
    expect((await _queries.facts(_march)).facts, isEmpty);
    expect((await _queries.movementsInTransit(_march)).facts, isEmpty);
    final balances = await _queries.balances(_march);
    expect(balances.map((b) => b.accountId), ['a-later', 'b-open']);
    expect(balances[0].opening, Money.zero);
    expect(balances[0].closing, Money.zero);
    expect(balances[0].accountType, AccountType.bank);
    expect(balances[1].opening, const Money(500));
    expect(balances[1].closing, const Money(500));
    expect(balances[1].change, Money.zero);
  });

  test(
    'boundaries: entries on from and to are in, the days around out',
    () async {
      await _account('bank');
      await _entry('e1', 'bank', '2024-02-29', 1);
      await _entry('e2', 'bank', '2024-03-01', 10, category: 'food');
      await _entry('e3', 'bank', '2024-03-31', 100, category: 'fun');
      await _entry('e4', 'bank', '2024-04-01', 1000);
      final facts = await _queries.facts(_march);
      expect(facts.facts.map((f) => f.categoryId), ['food', 'fun']);
      expect(facts.signedTotal(), const Money(-110));
      final balance = (await _queries.balances(_march)).single;
      expect(balance.opening, const Money(-1));
      expect(balance.closing, const Money(-111));
    },
  );

  test('grouping by every key field; the month comes from the date', () async {
    await _account('bank');
    await _entry('a1', 'bank', '2024-03-02', 5, category: 'food');
    await _entry('a2', 'bank', '2024-03-20', 7, category: 'food');
    await _entry('a3', 'bank', '2024-03-20', 11);
    await _entry('a4', 'bank', '2024-03-20', 13, category: 'fun');
    await _entry('a5', 'bank', '2024-04-01', 17, category: 'food');
    for (final (id, src) in const [
      ('i1', 'src-a'),
      ('i2', 'src-a'),
      ('i3', 'src-b'),
      ('i4', null),
    ]) {
      await _entry(
        id,
        'bank',
        '2024-03-15',
        100,
        direction: 'credit',
        kind: 'income',
        incomeSource: src,
      );
    }
    final period = ReportPeriod.custom(
      LocalDate(2024, 3, 1),
      LocalDate(2024, 4, 30),
    );
    final facts = (await _queries.facts(period)).facts;
    final shape = [
      for (final f in facts)
        (
          f.month.toIso(),
          f.kind,
          f.categoryId,
          f.incomeSourceId,
          f.amount.paise,
          f.count,
        ),
    ];
    expect(shape, [
      ('2024-03', TransactionKind.expense, null, null, 11, 1),
      ('2024-03', TransactionKind.expense, 'food', null, 12, 2),
      ('2024-03', TransactionKind.expense, 'fun', null, 13, 1),
      ('2024-03', TransactionKind.income, null, null, 100, 1),
      ('2024-03', TransactionKind.income, null, 'src-a', 200, 2),
      ('2024-03', TransactionKind.income, null, 'src-b', 100, 1),
      ('2024-04', TransactionKind.expense, 'food', null, 17, 1),
    ]);
  });

  test('another profile is invisible to all three queries', () async {
    await _db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await _account('bank');
    await _account('o-bank', owner: 'other');
    await _entry('mine', 'bank', '2024-03-10', 5);
    await _entry('o1', 'o-bank', '2024-03-10', 1000, owner: 'other');
    await _entry('o2', 'bank', '2024-03-10', 2000, owner: 'other');
    await _entry('o3', 'bank', '2024-02-10', 4000, owner: 'other');
    await _pair(
      'o-link',
      'bank',
      '2024-03-30',
      'bank',
      '2024-04-02',
      8000,
      owner: 'other',
    );
    final facts = await _queries.facts(_march);
    expect(facts.facts.single.accountId, 'bank');
    expect(facts.signedTotal(), const Money(-5));
    final balances = await _queries.balances(_march);
    expect(balances.map((b) => b.accountId), ['bank']);
    expect(balances.single.opening, Money.zero);
    expect(balances.single.closing, const Money(-5));
    expect((await _queries.movementsInTransit(_march)).facts, isEmpty);
    expect((await _queries.movementsInTransit(_april)).facts, isEmpty);
  });

  test('facts(tagId:) ignores another profile\'s tag', () async {
    await _db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await _account('bank');
    await _entry('mine', 'bank', '2024-03-10', 5);
    for (final t in const [('o-tag', 'other'), ('d-tag', defaultProfileId)]) {
      await _db.customStatement(
        'INSERT INTO tags (id, name, owner_id) VALUES (?, ?, ?)',
        [t.$1, 'Tag ${t.$1}', t.$2],
      );
      await _db.customStatement(
        'INSERT INTO entry_tags (entry_id, tag_id) VALUES (?, ?)',
        ['mine', t.$1],
      );
    }
    expect((await _queries.facts(_march, tagId: 'o-tag')).facts, isEmpty);
    final mine = await _queries.facts(_march, tagId: 'd-tag');
    expect(mine.signedTotal(), const Money(-5));
  });

  test('opening rule and openingAdded around from and to', () async {
    final period = ReportPeriod.custom(
      LocalDate(2024, 3, 10),
      LocalDate(2024, 3, 20),
    );
    for (final (id, opening, date) in const [
      ('a', 1, '2024-03-09'),
      ('b', 10, '2024-03-10'),
      ('c', 100, '2024-03-11'),
      ('d', 1000, '2024-03-20'),
      ('e', 10000, '2024-03-21'),
    ]) {
      await _account(id, opening: opening, openingDate: date);
    }
    await _entry('x', 'e', '2024-03-21', 3);
    final balances = await _queries.balances(period);
    final got = {
      for (final b in balances) b.accountId: (b.opening.paise, b.closing.paise),
    };
    expect(got, {
      'a': (1, 1),
      'b': (10, 10),
      'c': (0, 100),
      'd': (0, 1000),
      'e': (0, 0),
    });
    expect(openingAdded(balances, period), const Money(1100));
  });

  test('archived account appears in balances and facts', () async {
    await _account('old', archived: true, opening: 40);
    await _entry('e', 'old', '2024-03-05', 15, category: 'food');
    expect((await _queries.facts(_march)).facts.single.accountId, 'old');
    final balance = (await _queries.balances(_march)).single;
    expect(balance.accountId, 'old');
    expect(balance.closing, const Money(25));
  });

  test('movements in transit', () async {
    await _account('bank');
    await _account('cash', type: 'cash');
    await _account('card', type: 'creditCard');
    await _pair('inside', 'bank', '2024-03-05', 'cash', '2024-03-06', 1);
    await _pair('across', 'bank', '2024-03-30', 'cash', '2024-04-02', 10);
    await _pair('before', 'bank', '2024-02-10', 'cash', '2024-02-11', 100);
    await _pair(
      'cp',
      'bank',
      '2024-03-31',
      'card',
      '2024-04-01',
      1000,
      kind: 'cardPayment',
    );
    await _entry('plain', 'bank', '2024-03-30', 5000);
    final march = await _queries.movementsInTransit(_march);
    expect(
      march.facts.map((f) => (f.accountId, f.kind, f.signedAmount.paise)),
      [
        ('bank', TransactionKind.transfer, -10),
        ('bank', TransactionKind.cardPayment, -1000),
      ],
    );
    final april = await _queries.movementsInTransit(_april);
    expect(april.signedTotal(), const Money(1010));
    expect(april.facts.map((f) => f.accountId), ['card', 'cash']);
    final both = ReportPeriod.custom(
      LocalDate(2024, 3, 1),
      LocalDate(2024, 4, 30),
    );
    expect((await _queries.movementsInTransit(both)).facts, isEmpty);
  });

  test('integer overflow becomes ReportException(overflow)', () async {
    await _account('bank');
    await _entry('big1', 'bank', '2024-03-01', _max);
    await _entry('big2', 'bank', '2024-03-02', _max);
    final isOverflow = isA<ReportException>().having(
      (e) => e.code,
      'code',
      ReportErrorCode.overflow,
    );
    await expectLater(_queries.facts(_march), throwsA(isOverflow));
    await expectLater(_queries.balances(_march), throwsA(isOverflow));
  });

  test('other SQLite errors propagate unchanged', () async {
    await _db.customStatement('PRAGMA foreign_keys = OFF');
    await _db.customStatement('DROP TABLE ledger_entries');
    await expectLater(_queries.facts(_march), throwsA(isA<SqliteException>()));
    await expectLater(
      _queries.balances(_march),
      throwsA(isA<SqliteException>()),
    );
  });

  test(
    'snapshot runs the reads in one transaction and returns the result',
    () async {
      await _account('bank', opening: 7);
      final result = await _queries.snapshot(() async {
        final balances = await _queries.balances(_march);
        final facts = await _queries.facts(_march);
        return (balances.single.closing, facts.facts.length);
      });
      expect(result, (const Money(7), 0));
    },
  );

  group('PeriodBalance.change', () {
    PeriodBalance balance(int opening, int closing) => PeriodBalance(
      accountId: 'a',
      accountType: AccountType.bank,
      openingDate: LocalDate(2024, 1, 1),
      configuredOpening: Money.zero,
      opening: Money(opening),
      closing: Money(closing),
    );
    final isOverflow = isA<ReportException>().having(
      (e) => e.code,
      'code',
      ReportErrorCode.overflow,
    );

    test('is exact at the 64-bit edges', () {
      expect(balance(_min, -1).change, const Money(_max));
      expect(balance(-5, 7).change, const Money(12));
      expect(balance(_max, 0).change, const Money(-_max));
    });

    test('outside 64-bit throws ReportException, never RangeError', () {
      expect(() => balance(_min, 0).change, throwsA(isOverflow));
      expect(() => balance(-1, _max).change, throwsA(isOverflow));
    });
  });
}
