import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;

FixedClock _clock(LocalDate today) =>
    FixedClock(DateTime.utc(2024, 1, 1), today: today);

ImportRepository _imports(LocalDate today) =>
    ImportRepository(_db, clock: _clock(today), ids: SequentialIdGenerator());

ReportService _service(LocalDate today) => ReportService(
  queries: ReportQueries(_db),
  imports: _imports(today),
  clock: _clock(today),
);

Future<void> _account(
  String id,
  String type, {
  int opening = 0,
  String openingDate = '2024-01-01',
  String tracking = 'manual',
  String owner = defaultProfileId,
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  'tracking, archived, owner_id) VALUES (?, ?, ?, ?, ?, ?, 0, ?)',
  [id, 'Account $id', type, opening, openingDate, tracking, owner],
);

Future<void> _batch(
  String id,
  String account,
  String start,
  String end,
  String reconcile,
) => _db.customStatement(
  'INSERT INTO import_batches (id, account_id, file_hash, status, '
  'statement_type, reconcile_status, period_start, period_end, '
  'created_at, committed_at) VALUES '
  "(?, ?, ?, 'committed', 'bank', ?, ?, ?, ?, ?)",
  [
    id,
    account,
    'hash-$id',
    reconcile,
    start,
    end,
    '2024-01-01T12:00:00.000Z',
    '2024-01-01T12:00:00.000Z',
  ],
);

Future<void> _otherProfileStatementAccount() async {
  await _db.customStatement(
    "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
  );
  await _account('o-st', 'bank', tracking: 'statement', owner: 'other');
}

void main() {
  setUp(() => _db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => _db.close());

  group('RPT-1: another profile\'s statement accounts', () {
    final today = LocalDate(2024, 6, 30);
    final march = ReportPeriod.month(YearMonth(2024, 3));

    setUp(() async {
      await _account('d-bank', 'bank', opening: 1000);
      await _otherProfileStatementAccount();
    });

    test('reports succeed and count only default statement accounts', () async {
      final service = _service(today);
      final statement = await service.incomeExpenditure(march);
      expect(statement.income, Money.zero);
      expect(statement.flags.missingStatementMonths, 0);
      expect((await service.flags(march)).missingStatementMonths, 0);

      await _account('d-st', 'bank', tracking: 'statement');
      expect((await service.flags(march)).missingStatementMonths, 1);
      expect(
        (await service.incomeExpenditure(march)).flags.missingStatementMonths,
        1,
      );
    });

    test('coverageGrid lists only default-profile accounts', () async {
      await _account('d-st', 'bank', tracking: 'statement');
      final grid = await _imports(today).coverageGrid(
        firstMonth: LocalDate(2024, 3, 1),
        lastMonth: LocalDate(2024, 3, 31),
      );
      expect(grid.accountIds, ['d-st']);
    });
  });

  group('RPT-3: year 1 and year 9999 periods', () {
    test('year 1 months never throw RangeError', () async {
      await _account(
        'st-bank',
        'bank',
        openingDate: '0001-01-01',
        tracking: 'statement',
      );
      await _batch('b-1', 'st-bank', '0001-01-01', '0001-01-31', 'reconciled');
      final service = _service(LocalDate(2024, 6, 30));
      final january = await service.flags(ReportPeriod.month(YearMonth(1, 1)));
      expect(january.missingStatementMonths, 0);
      expect(january.incompleteStatementMonths, 0);
      final february = await service.flags(ReportPeriod.month(YearMonth(1, 2)));
      expect(february.missingStatementMonths, 1);
    });

    test('December 9999 never throws RangeError', () async {
      await _account('st-bank', 'bank', tracking: 'statement');
      final service = _service(LocalDate(9999, 12, 31));
      final flags = await service.flags(
        ReportPeriod.month(YearMonth(9999, 12)),
      );
      // December 9999 has not ended on 9999-12-31.
      expect(flags.missingStatementMonths, 0);
      expect(flags.incompleteStatementMonths, 0);
    });
  });
}
