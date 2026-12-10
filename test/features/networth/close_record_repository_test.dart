import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/networth/data/close_record_repository.dart';
import 'package:expense_manager/features/networth/domain/close_record.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;
late CloseRecordRepository _repo;

CloseTotals _totals(LocalDate date, {int bank = 1000}) => CloseTotals(
  date: date,
  accountAssets: Money(bank),
  liabilities: Money.zero,
  investments: Money.zero,
  totalAssets: Money(bank),
  netWorth: Money(bank),
  assetsByAccountType: {AccountType.bank: Money(bank)},
  liabilitiesByAccountType: const {},
  investmentsByCategory: const {},
  categoriesWithUnknown: const [],
  investmentsAsOf: null,
  flags: ReportFlags(),
);

CloseRecord _record(
  int year,
  int month, {
  int bank = 1000,
  DateTime? closedAt,
  LocalDate? date,
}) {
  final ym = YearMonth(year, month);
  return CloseRecord(
    month: ym,
    totals: _totals(date ?? ym.lastDay, bank: bank),
    closedAt: closedAt ?? DateTime.utc(year, month, 28, 10),
  );
}

Future<void> _raw(String owner, String month, String json, String at) =>
    _db.customStatement(
      'INSERT INTO networth_snapshots (owner_id, month, totals_json, '
      'closed_at) VALUES (?, ?, ?, ?)',
      [owner, month, json, at],
    );

Future<List<Map<String, Object?>>> _rows() async => [
  for (final r
      in await _db
          .customSelect(
            'SELECT * FROM networth_snapshots ORDER BY owner_id, month',
          )
          .get())
    r.data,
];

final _invalid = isA<StateError>().having(
  (e) => e.message,
  'message',
  'Invalid close record.',
);

void main() {
  setUp(() {
    _db = AppDatabase(NativeDatabase.memory());
    _repo = CloseRecordRepository(_db);
  });
  tearDown(() => _db.close());

  test('put then record round-trips; absent months are null', () async {
    final record = _record(
      2024,
      2,
      closedAt: DateTime.utc(2024, 3, 1, 9, 30, 15, 123, 456),
    );
    await _repo.put(record);
    expect(await _repo.record(YearMonth(2024, 2)), record);
    expect(await _repo.record(YearMonth(2024, 3)), isNull);
    final rows = await _rows();
    expect(rows.single['owner_id'], defaultProfileId);
    expect(rows.single['totals_json'], record.totals.encode());
    expect(rows.single['closed_at'], '2024-03-01T09:30:15.123456Z');
  });

  test('putting a month twice replaces its row', () async {
    await _repo.put(_record(2024, 2));
    final later = _record(
      2024,
      2,
      bank: 2000,
      closedAt: DateTime.utc(2024, 4, 1),
    );
    await _repo.put(later);
    expect(await _rows(), hasLength(1));
    expect(await _repo.record(YearMonth(2024, 2)), later);
  });

  test('records: inclusive range, open ends, ascending', () async {
    await _repo.putAll([
      for (final m in [4, 1, 5, 3, 2]) _record(2024, m),
    ]);
    List<int> months(List<CloseRecord> list) => [
      for (final r in list) r.month.month,
    ];
    expect(months(await _repo.records()), [1, 2, 3, 4, 5]);
    expect(
      months(
        await _repo.records(from: YearMonth(2024, 2), to: YearMonth(2024, 4)),
      ),
      [2, 3, 4],
    );
    expect(months(await _repo.records(from: YearMonth(2024, 4))), [4, 5]);
    expect(months(await _repo.records(to: YearMonth(2024, 2))), [1, 2]);
    expect(
      months(
        await _repo.records(from: YearMonth(2024, 3), to: YearMonth(2024, 3)),
      ),
      [3],
    );
    expect(await _repo.records(from: YearMonth(2025, 1)), isEmpty);
  });

  test("another owner's rows are never returned or replaced", () async {
    await _db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    final theirs = _record(2024, 3, bank: 777);
    await _raw(
      'other',
      '2024-03',
      theirs.totals.encode(),
      '2024-04-01T10:00:00.000Z',
    );
    expect(await _repo.record(YearMonth(2024, 3)), isNull);
    expect(await _repo.records(), isEmpty);
    final mine = _record(2024, 3);
    await _repo.put(mine);
    expect(await _repo.records(), [mine]);
    final rows = await _rows();
    expect(rows, hasLength(2));
    final other = rows.singleWhere((r) => r['owner_id'] == 'other');
    expect(other['totals_json'], theirs.totals.encode());
    expect(other['closed_at'], '2024-04-01T10:00:00.000Z');
  });

  test('a non-UTC closedAt is rejected before writing', () async {
    final local = _record(2024, 2, closedAt: DateTime(2024, 3, 1));
    expect(() => _repo.put(local), throwsArgumentError);
    expect(await _rows(), isEmpty);
  });

  test('totals not dated the month\'s last day are rejected', () async {
    final early = _record(2024, 2, date: LocalDate(2024, 2, 28));
    final otherMonth = _record(2024, 2, date: LocalDate(2024, 3, 31));
    expect(() => _repo.put(early), throwsArgumentError);
    expect(() => _repo.put(otherMonth), throwsArgumentError);
    expect(await _rows(), isEmpty);
  });

  group('totals that would not read back are rejected (CL-2)', () {
    final date = LocalDate(2024, 2, 29);
    CloseRecord withTotals({
      int investments = 0,
      int netWorth = 1000,
      List<String> unknown = const [],
    }) => CloseRecord(
      month: YearMonth(2024, 2),
      totals: CloseTotals(
        date: date,
        accountAssets: const Money(1000),
        liabilities: Money.zero,
        investments: Money(investments),
        totalAssets: Money(1000 + investments),
        netWorth: Money(netWorth),
        assetsByAccountType: const {AccountType.bank: Money(1000)},
        liabilitiesByAccountType: const {},
        investmentsByCategory: {
          if (investments != 0) 'equity': Money(investments),
        },
        categoriesWithUnknown: unknown,
        investmentsAsOf: null,
        flags: ReportFlags(),
      ),
      closedAt: DateTime.utc(2024, 3, 1),
    );

    final bad = {
      'broken netWorth identity': withTotals(netWorth: 999),
      'unsorted categoriesWithUnknown': withTotals(unknown: ['gold', 'debt']),
      'duplicate categoriesWithUnknown': withTotals(unknown: ['gold', 'gold']),
      'negative investments': withTotals(investments: -100, netWorth: 900),
    };
    for (final entry in bad.entries) {
      test(entry.key, () async {
        await expectLater(_repo.put(entry.value), throwsArgumentError);
        await expectLater(
          _repo.putAll([_record(2024, 1), entry.value]),
          throwsArgumentError,
        );
        expect(await _rows(), isEmpty);
      });
    }

    test('the same shape with valid figures is written', () async {
      final good = withTotals(investments: 100, netWorth: 1100);
      await _repo.put(good);
      expect(await _repo.record(YearMonth(2024, 2)), good);
    });
  });

  test('a closedAt outside years 1–9999 is rejected (CL-2)', () async {
    for (final at in [DateTime.utc(10000, 1, 1), DateTime.utc(0, 12, 31)]) {
      await expectLater(
        _repo.put(_record(2024, 2, closedAt: at)),
        throwsArgumentError,
      );
    }
    expect(await _rows(), isEmpty);
    await _repo.put(_record(2024, 2, closedAt: DateTime.utc(9999, 12, 31)));
    expect(await _rows(), hasLength(1));
  });

  test('putAll with one bad record writes nothing', () async {
    final bad = _record(2024, 3, closedAt: DateTime(2024, 4, 1));
    expect(
      () => _repo.putAll([_record(2024, 1), _record(2024, 2), bad]),
      throwsArgumentError,
    );
    expect(await _rows(), isEmpty);
    await _repo.putAll([_record(2024, 1), _record(2024, 2)]);
    expect(await _rows(), hasLength(2));
  });

  group('an invalid stored row is an error on read, never skipped', () {
    final valid = _totals(LocalDate(2024, 2, 29)).encode();

    Future<void> expectInvalid() async {
      await expectLater(_repo.record(YearMonth(2024, 2)), throwsA(_invalid));
      await expectLater(_repo.records(), throwsA(_invalid));
    }

    test('valid JSON with version 2', () async {
      final json = jsonDecode(valid) as Map<String, Object?>;
      json['version'] = 2;
      await _raw(
        defaultProfileId,
        '2024-02',
        jsonEncode(json),
        '2024-03-01T10:00:00.000Z',
      );
      await expectInvalid();
    });

    test('closed_at that is not a UTC timestamp', () async {
      for (final at in ['2024-03-01T10:00:00+05:30', '2024-03-01', 'x']) {
        await _db.customStatement('DELETE FROM networth_snapshots');
        await _raw(defaultProfileId, '2024-02', valid, at);
        await expectInvalid();
      }
    });

    test('totals dated another day than the month end', () async {
      await _raw(
        defaultProfileId,
        '2024-02',
        _totals(LocalDate(2024, 2, 28)).encode(),
        '2024-03-01T10:00:00.000Z',
      );
      await expectInvalid();
    });
  });
}
