import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/services/valuation_service.dart';
import 'package:expense_manager/features/networth/data/close_record_repository.dart';
import 'package:expense_manager/features/networth/domain/close_record.dart';
import 'package:expense_manager/features/networth/domain/close_timeline.dart';
import 'package:expense_manager/features/networth/services/close_service.dart';
import 'package:expense_manager/features/networth/services/networth_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

late AppDatabase _db;
late FixedClock _clock;
late NetWorthService _netWorth;
late CloseService _service;
late InvestmentRepository _investments;

final _jan = YearMonth(2024, 1);
final _feb = YearMonth(2024, 2);
final _mar = YearMonth(2024, 3);

void _today(LocalDate today) =>
    _clock.set(_clock.nowUtc().add(const Duration(hours: 1)), today: today);

Future<void> _account(String id, String type, int opening, String date) =>
    _db.customStatement(
      'INSERT INTO accounts (id, name, type, opening_paise, opening_date, '
      "tracking) VALUES (?, ?, ?, ?, ?, 'manual')",
      [id, 'Account $id', type, opening, date],
    );

Future<void> _expense(String id, String account, String date, int paise) =>
    _db.customStatement(
      'INSERT INTO ledger_entries (id, account_id, date, amount_paise, '
      'direction, kind, owner_id, source, created_at, updated_at) '
      "VALUES (?, ?, ?, ?, 'debit', 'expense', 'default', 'manual', ?, ?)",
      [
        id,
        account,
        date,
        paise,
        '${date}T12:00:00.000Z',
        '${date}T12:00:00.000Z',
      ],
    );

Future<List<(String, String)>> _rows() async => [
  for (final r
      in await _db
          .customSelect(
            'SELECT month, closed_at FROM networth_snapshots ORDER BY month',
          )
          .get())
    (r.read<String>('month'), r.read<String>('closed_at')),
];

void main() {
  setUp(() async {
    _db = AppDatabase(NativeDatabase.memory());
    _clock = FixedClock(
      DateTime.utc(2024, 4, 1, 8),
      today: LocalDate(2024, 3, 31),
    );
    _investments = InvestmentRepository(
      database: _db,
      clock: _clock,
      ids: SequentialIdGenerator(prefix: 'inv'),
    );
    _netWorth = NetWorthService(
      queries: ReportQueries(_db),
      valuation: ValuationService(
        investments: _investments,
        prices: PriceRepository(_db),
      ),
      imports: ImportRepository(
        _db,
        clock: _clock,
        ids: SequentialIdGenerator(),
      ),
      clock: _clock,
    );
    _service = CloseService(
      netWorth: _netWorth,
      records: CloseRecordRepository(_db),
      clock: _clock,
    );
    await seedInstrumentCategories(_db);
    await _account('bank', 'bank', 500000, '2024-01-01');
    await _account('card', 'creditCard', 0, '2024-01-01');
    await _expense('x1', 'card', '2024-01-10', 30000);
    await _expense('x2', 'bank', '2024-02-20', 60000);
  });
  tearDown(() => _db.close());

  group('close', () {
    test('a month ending today closes from the live month-end sheet', () async {
      final record = await _service.close(_mar);
      final sheet = await _netWorth.at(_mar.lastDay);
      expect(record.month, _mar);
      expect(record.totals, CloseTotals.fromSheet(sheet));
      expect(record.closedAt, DateTime.utc(2024, 4, 1, 8));
      expect(await _service.record(_mar), record);
      expect(await _rows(), [('2024-03', '2024-04-01T08:00:00.000Z')]);
    });

    test('a month ending after today throws and writes nothing', () async {
      _today(LocalDate(2024, 3, 30));
      await expectLater(_service.close(_mar), throwsArgumentError);
      await expectLater(
        _service.close(YearMonth(2024, 4)),
        throwsArgumentError,
      );
      expect(await _rows(), isEmpty);
    });

    test('closing twice keeps one row with the later closedAt', () async {
      await _service.close(_feb);
      _clock.advance(const Duration(days: 3));
      await _expense('late', 'bank', '2024-02-27', 100);
      final second = await _service.close(_feb);
      expect(await _rows(), [('2024-02', '2024-04-04T08:00:00.000Z')]);
      expect(await _service.record(_feb), second);
      expect(
        second.totals,
        CloseTotals.fromSheet(await _netWorth.at(_feb.lastDay)),
      );
    });
  });

  test('late import: changed since close until rebuilt; rebuild equals '
      'first build', () async {
    final closed = await _service.close(_mar);
    var points = await _service.timeline(_jan, _mar);
    expect(points.map((p) => p.changedSinceClose), [false, false, false]);
    expect(points.map((p) => p.record), [null, null, closed]);

    await _expense('late', 'bank', '2024-03-10', 25000);
    points = await _service.timeline(_jan, _mar);
    final march = points.last;
    expect(march.source, TimelineSource.live);
    expect(march.changedSinceClose, isTrue);
    expect(march.record!.totals.netWorth, closed.totals.netWorth);
    expect(march.live.netWorth, closed.totals.netWorth - const Money(25000));
    expect(march.netWorth, march.live.netWorth);
    expect(points.first.changedSinceClose, isFalse);

    _clock.advance(const Duration(hours: 2));
    expect(await _service.rebuildAll(), [_mar]);
    expect(await _rows(), [('2024-03', '2024-04-01T10:00:00.000Z')]);
    points = await _service.timeline(_jan, _mar);
    expect(points.last.changedSinceClose, isFalse);
    expect(
      (await _service.record(_mar))!.totals,
      CloseTotals.fromSheet(await _netWorth.at(_mar.lastDay)),
    );

    _clock.advance(const Duration(hours: 2));
    expect(await _service.rebuildAll(), isEmpty);
    expect(await _rows(), [('2024-03', '2024-04-01T10:00:00.000Z')]);
  });

  test('rebuildAll with no records returns [] and writes nothing', () async {
    expect(await _service.rebuildAll(), isEmpty);
    expect(await _rows(), isEmpty);
  });

  test('rebuildAll leaves unchanged months alone and returns changed ones '
      'ascending', () async {
    for (final m in [_jan, _feb, _mar]) {
      await _service.close(m);
    }
    _clock.advance(const Duration(days: 1));
    await _expense('late-feb', 'bank', '2024-02-05', 10);
    expect(await _service.rebuildAll(), [_feb, _mar]);
    expect(await _rows(), [
      ('2024-01', '2024-04-01T08:00:00.000Z'),
      ('2024-02', '2024-04-02T08:00:00.000Z'),
      ('2024-03', '2024-04-02T08:00:00.000Z'),
    ]);
  });

  test(
    'rebuildAll: a month that overflows writes nothing and rethrows',
    () async {
      await _service.close(_jan);
      await _service.close(_feb);
      final before = await _rows();
      // January changes (would be rewritten); February no longer fits 64 bits.
      await _expense('late-jan', 'bank', '2024-01-15', 10);
      for (final id in ['huge-1', 'huge-2']) {
        await _account(id, 'bank', 9223372036854775807, '2024-02-01');
      }
      _clock.advance(const Duration(days: 1));
      await expectLater(
        _service.rebuildAll(),
        throwsA(
          isA<ReportException>().having(
            (e) => e.code,
            'code',
            ReportErrorCode.overflow,
          ),
        ),
      );
      expect(await _rows(), before);
    },
  );

  test('unknown fallback: an unknown live value shows the record, from '
      'close; a month without a record stays live', () async {
    final instrument = await _investments.createInstrument(
      categoryId: 'real_estate',
      name: 'Synthetic flat',
      valuationMethod: ValuationMethod.manual,
    );
    final holding = await _investments.createHolding(
      instrumentId: instrument.id,
      openedOn: LocalDate(2024, 1, 1),
    );
    final valuation = await _investments.addValuation(
      holdingId: holding.id,
      date: LocalDate(2024, 1, 15),
      value: const Money(9000000),
    );
    final closed = await _service.close(_mar);
    expect(closed.totals.flags.unknownValues, isFalse);
    expect(closed.totals.investments, const Money(9000000));

    // Deleting the only valuation makes the manual holding's value unknown.
    await _investments.deleteValuation(valuation.id);
    final points = await _service.timeline(_feb, _mar);
    final march = points.last;
    expect(march.live.flags.unknownValues, isTrue);
    expect(march.source, TimelineSource.fromClose);
    expect(march.netWorth, closed.totals.netWorth);
    expect(march.netWorth, isNot(march.live.netWorth));
    expect(march.flags, closed.totals.flags);
    expect(march.changedSinceClose, isFalse);
    final feb = points.first;
    expect(feb.record, isNull);
    expect(feb.source, TimelineSource.live);
    expect(feb.flags.unknownValues, isTrue);
    expect(feb.netWorth, feb.live.netWorth);

    // A record dated differently (running month) is attached, never shown.
    _today(LocalDate(2024, 3, 30));
    final running = (await _service.timeline(_mar, _mar)).single;
    expect(running.date, LocalDate(2024, 3, 30));
    expect(running.record, closed);
    expect(running.source, TimelineSource.live);
    expect(running.changedSinceClose, isFalse);
  });

  test('timeline never writes; a running-month record is attached but live '
      'and not changed', () async {
    await _service.close(_jan);
    await _service.close(_mar);
    final before = await _rows();
    _clock.advance(const Duration(days: 1));
    await _expense('late', 'bank', '2024-03-10', 25000);
    _today(LocalDate(2024, 3, 30));
    final points = await _service.timeline(_jan, _mar);
    expect(await _rows(), before);
    expect(points.map((p) => p.date), [
      _jan.lastDay,
      _feb.lastDay,
      LocalDate(2024, 3, 30),
    ]);
    final march = points.last;
    expect(march.record, isNotNull);
    expect(march.source, TimelineSource.live);
    expect(march.changedSinceClose, isFalse);
    expect(points[1].record, isNull);
    await expectLater(_service.timeline(_mar, _feb), throwsArgumentError);
    await expectLater(
      _service.timeline(_mar, YearMonth(2024, 4)),
      throwsArgumentError,
    );
    expect(await _rows(), before);
  });

  test('a holding opened later in a new category leaves closed months '
      'unchanged (CL-1)', () async {
    final equity = await _investments.createInstrument(
      categoryId: 'equity_mf',
      name: 'Synthetic equity fund',
      valuationMethod: ValuationMethod.nav,
    );
    final fund = await _investments.createHolding(
      instrumentId: equity.id,
      openedOn: LocalDate(2024, 1, 15),
    );
    await _investments.addTransaction(
      holdingId: fund.id,
      date: LocalDate(2024, 1, 15),
      type: InvestmentTxnType.buy,
      units: Units.tryParse('10'),
      amount: const Money(100000),
    );
    await _db.customStatement(
      'INSERT INTO prices (instrument_id, date, price_micro, source) '
      "VALUES (?, '2024-03-28', ?, 'amfi')",
      [equity.id, UnitPrice.tryParse('120')!.micro],
    );
    final closed = await _service.close(_mar);
    expect(closed.totals.investmentsByCategory.keys, ['equity_mf']);

    _today(LocalDate(2024, 5, 31));
    final gold = await _investments.createInstrument(
      categoryId: 'gold',
      name: 'Synthetic gold',
      valuationMethod: ValuationMethod.manual,
    );
    final bar = await _investments.createHolding(
      instrumentId: gold.id,
      openedOn: LocalDate(2024, 5, 1),
    );
    await _investments.addTransaction(
      holdingId: bar.id,
      date: LocalDate(2024, 5, 1),
      type: InvestmentTxnType.buy,
      amount: const Money(500000),
    );
    final points = await _service.timeline(_mar, YearMonth(2024, 5));
    expect(points.first.record, closed);
    expect(points.first.changedSinceClose, isFalse);
    expect(points.last.live.investmentsByCategory, contains('gold'));
    final before = await _rows();
    expect(await _service.rebuildAll(), isEmpty);
    expect(await _rows(), before);
  });

  test('timelinePoint rejects a record of another month', () async {
    final record = await _service.close(_feb);
    final sheet = await _netWorth.at(_mar.lastDay);
    expect(() => timelinePoint(sheet, record), throwsArgumentError);
    expect(timelinePoint(sheet, null).source, TimelineSource.live);
  });
}
