import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/cash_flow.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = 9223372036854775807;

late AppDatabase _db;
late ReportQueries _queries;

final _march = ReportPeriod.month(YearMonth(2024, 3));

Future<void> _account(
  String id, {
  String type = 'bank',
  String owner = defaultProfileId,
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  'archived, owner_id) VALUES (?, ?, ?, 0, ?, 0, ?)',
  [id, 'Account $id', type, '2024-01-01', owner],
);

Future<void> _entry(
  String id,
  String account,
  String date,
  int paise, {
  String direction = 'debit',
  String kind = 'expense',
  String? merchant,
  String? link,
  String owner = defaultProfileId,
}) => _db.customStatement(
  'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
  'direction, kind, merchant, link_group_id, owner_id, source, created_at, '
  "updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'manual', ?, ?)",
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

Future<void> _pair(
  String link,
  String from,
  String debitDate,
  String to,
  String creditDate,
  int paise, {
  String owner = defaultProfileId,
}) async {
  await _db.customStatement(
    'INSERT INTO movement_links (id, kind) VALUES (?, ?)',
    [link, 'transfer'],
  );
  await _entry(
    '$link-d',
    from,
    debitDate,
    paise,
    kind: 'transfer',
    link: link,
    owner: owner,
  );
  await _entry(
    '$link-c',
    to,
    creditDate,
    paise,
    direction: 'credit',
    kind: 'transfer',
    link: link,
    owner: owner,
  );
}

(String, AccountType, EntryDirection, AccountType, bool, String, int, int) _row(
  CashTransferLeg l,
) => (
  l.accountId,
  l.accountType,
  l.direction,
  l.counterpartType,
  l.counterpartOutside,
  l.month.toString(),
  l.amount.paise,
  l.count,
);

void main() {
  setUp(() {
    _db = AppDatabase(NativeDatabase.memory());
    _queries = ReportQueries(_db);
  });
  tearDown(() => _db.close());

  test('RPT-6: movementsInTransit overflow becomes ReportException', () async {
    await _account('bank');
    await _account('cash', type: 'cash');
    await _pair('t1', 'bank', '2024-03-05', 'cash', '2024-04-02', _max);
    await _pair('t2', 'bank', '2024-03-06', 'cash', '2024-04-03', _max);
    await expectLater(
      _queries.movementsInTransit(_march),
      throwsA(
        isA<ReportException>().having(
          (e) => e.code,
          'code',
          ReportErrorCode.overflow,
        ),
      ),
    );
  });

  test('TEST-1 d: cashTransferLegs ignores another profile', () async {
    await _account('c1', type: 'cash');
    await _account('c2', type: 'cash');
    await _pair('d-link', 'c1', '2024-03-05', 'c2', '2024-03-05', 700);
    final before = (await _queries.cashTransferLegs(_march)).map(_row).toList();
    expect(before, hasLength(2));

    await _db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await _account('o1', type: 'cash', owner: 'other');
    await _account('o2', type: 'cash', owner: 'other');
    await _pair(
      'o-link',
      'o1',
      '2024-03-07',
      'o2',
      '2024-03-07',
      900,
      owner: 'other',
    );

    final after = (await _queries.cashTransferLegs(_march)).map(_row).toList();
    expect(after, before);
  });

  test('TEST-1 e: merchantFacts keeps case-distinct merchants apart', () async {
    await _account('bank');
    await _entry('m1', 'bank', '2024-03-02', 300, merchant: 'Swiggy');
    await _entry('m2', 'bank', '2024-03-03', 500, merchant: 'SWIGGY');
    final facts = await _queries.merchantFacts(_march);
    expect(facts.map((f) => (f.merchant, f.amount.paise, f.count)).toSet(), {
      ('Swiggy', 300, 1),
      ('SWIGGY', 500, 1),
    });
    expect(facts, hasLength(2));
  });
}
