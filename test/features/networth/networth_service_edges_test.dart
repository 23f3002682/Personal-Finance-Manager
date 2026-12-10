import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:expense_manager/features/networth/services/networth_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;

FixedClock _clock(LocalDate today) =>
    FixedClock(DateTime.utc(2024, 1, 1), today: today);

InvestmentRepository _investments() => InvestmentRepository(
  database: _db,
  clock: _clock(LocalDate(2024, 1, 1)),
  ids: SequentialIdGenerator(prefix: 'inv'),
);

/// The service with [clock] as its own clock; the import repository gets a
/// separate clock so only the service's reads of "today" go to [clock].
NetWorthService _service(Clock clock, LocalDate today) => NetWorthService(
  queries: ReportQueries(_db),
  valuation: ValuationService(
    investments: _investments(),
    prices: PriceRepository(_db),
  ),
  imports: ImportRepository(
    _db,
    clock: _clock(today),
    ids: SequentialIdGenerator(),
  ),
  clock: clock,
);

/// Counts every `today()` read; the date is fixed at 2024-06-30.
final class _CountingClock implements Clock {
  int todayCalls = 0;

  @override
  DateTime nowUtc() => DateTime.utc(2024, 6, 30);

  @override
  LocalDate today() {
    todayCalls++;
    return LocalDate(2024, 6, 30);
  }
}

Future<void> _account(
  String id,
  String type, {
  int opening = 0,
  String tracking = 'manual',
  String owner = defaultProfileId,
}) => _db.customStatement(
  'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
  "tracking, archived, owner_id) VALUES (?, ?, ?, ?, '2024-01-01', ?, 0, ?)",
  [id, 'Account $id', type, opening, tracking, owner],
);

void main() {
  setUp(() => _db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => _db.close());

  test('RPT-1: another profile\'s statement account is ignored', () async {
    await _db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await _account('o-st', 'bank', tracking: 'statement', owner: 'other');
    await _account('d-bank', 'bank', opening: 1000);
    await _account('d-st', 'bank', opening: 500, tracking: 'statement');
    final today = LocalDate(2024, 6, 30);
    final sheet = await _service(
      _clock(today),
      today,
    ).at(LocalDate(2024, 3, 31));
    expect(
      [for (final a in sheet.assetAccounts) a.accountId],
      ['d-bank', 'd-st'],
    );
    expect(sheet.liabilityAccounts, isEmpty);
    expect(sheet.netWorth, const Money(1500));
    // d-st has no statements for February and March 2024.
    expect(sheet.flags.missingStatementMonths, 2);
  });

  group('NW-2 (a): timeline at the year 1 and year 9999 edges', () {
    setUp(() async {
      await _account('n-bank', 'bank', opening: 1000);
      await _account('st-bank', 'bank', tracking: 'statement');
    });

    test('November and December 9999 (today 9999-12-31)', () async {
      final today = LocalDate(9999, 12, 31);
      final sheets = await _service(
        _clock(today),
        today,
      ).timeline(YearMonth(9999, 11), YearMonth(9999, 12));
      expect(sheets.map((s) => s.date), [
        LocalDate(9999, 11, 30),
        LocalDate(9999, 12, 31),
      ]);
      expect(sheets.last.netWorth, const Money(1000));
    });

    test('January and February of year 1 (today 2024-06-30)', () async {
      final today = LocalDate(2024, 6, 30);
      final sheets = await _service(
        _clock(today),
        today,
      ).timeline(YearMonth(1, 1), YearMonth(1, 2));
      expect(sheets.map((s) => s.date), [
        LocalDate(1, 1, 31),
        LocalDate(1, 2, 28),
      ]);
      expect(sheets.first.netWorth, Money.zero);
    });
  });

  group('NW-2 (b): today is read once per call', () {
    final today = LocalDate(2024, 6, 30);
    late _CountingClock clock;
    late NetWorthService service;

    setUp(() async {
      await _account('n-bank', 'bank', opening: 1000);
      await _account('st-bank', 'bank', tracking: 'statement');
      clock = _CountingClock();
      service = _service(clock, today);
    });

    test('at()', () async {
      await service.at(LocalDate(2024, 3, 31));
      expect(clock.todayCalls, 1);
    });

    test('now()', () async {
      expect((await service.now()).date, today);
      expect(clock.todayCalls, 1);
    });

    test('timeline()', () async {
      final sheets = await service.timeline(
        YearMonth(2024, 1),
        YearMonth(2024, 6),
      );
      expect(sheets, hasLength(6));
      expect(clock.todayCalls, 1);
    });
  });

  test('NW-2 (c): a portfolio overflow is ReportException(overflow)', () async {
    await seedInstrumentCategories(_db);
    final repo = _investments();
    final opened = LocalDate(2024, 1, 1);
    for (final name in const ['Synthetic plot A', 'Synthetic plot B']) {
      final instrument = await repo.createInstrument(
        categoryId: 'real_estate',
        name: name,
        valuationMethod: ValuationMethod.manual,
      );
      final holding = await repo.createHolding(
        instrumentId: instrument.id,
        openedOn: opened,
      );
      await repo.addValuation(
        holdingId: holding.id,
        date: LocalDate(2024, 3, 1),
        value: const Money(5000000000000000000),
      );
    }
    final today = LocalDate(2024, 6, 30);
    await expectLater(
      _service(_clock(today), today).at(LocalDate(2024, 3, 31)),
      throwsA(
        isA<ReportException>().having(
          (e) => e.code,
          'code',
          ReportErrorCode.overflow,
        ),
      ),
    );
  });
}
