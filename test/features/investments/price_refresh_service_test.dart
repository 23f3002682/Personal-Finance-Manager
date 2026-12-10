import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_plan.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_records.dart';
import 'package:expense_manager/features/investments/services/price_refresh_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_price_feed.dart';

// Synthetic ISINs only.
const String isinA = 'INF100000011';
const String isinB = 'INF100000029';
const String isinOther = 'INF900000019';
const String isinS = 'INE100000014';
const String isinT = 'INE100000022';
const String isinU = 'INE900000017';

/// 2028-06-15 is a Thursday.
final LocalDate today = LocalDate(2028, 6, 15);
final DateTime now = DateTime.utc(2028, 6, 15, 6);

LocalDate day(int month, int d) => LocalDate(2028, month, d);

/// Scripted answers of one fake feed: [latest] and [history] hold either a
/// file list or a [PriceFeedException]; an unscripted call throws a
/// StateError (which propagates out of refresh and fails the test).
final class FeedScript {
  Object? latest;
  final Map<LocalDate, Object> history = {};

  /// When set, every call waits for it before answering.
  Completer<void>? gate;

  /// Runs before a `latest` answer (e.g. to dump the database).
  Future<void> Function()? beforeLatest;

  Future<List<PriceFile>> respond(FakePriceFeedCall call) async {
    final gate = this.gate;
    if (gate != null) await gate.future;
    final Object? answer;
    if (call.method == 'latest') {
      await beforeLatest?.call();
      answer = latest;
    } else {
      answer = history[call.date];
    }
    if (answer is PriceFeedException) throw answer;
    if (answer is List<PriceFile>) return answer;
    throw StateError('Unscripted feed call.');
  }
}

PriceFile priceFile(PriceSource source, List<PriceRow> rows) => PriceFile(
  source: source,
  kind: source == PriceSource.amfi
      ? PriceFileKind.amfiLatest
      : PriceFileKind.exchange,
  rows: rows,
  dataLines: rows.length,
  parsedLines: rows.length,
  naLines: 0,
  ambiguousLines: 0,
);

PriceFile amfiFile(List<PriceRow> rows) => priceFile(PriceSource.amfi, rows);

PriceRow row(String isin, LocalDate date, String price, {String? code}) =>
    PriceRow(
      amfiCode: code,
      isin: isin,
      date: date,
      price: UnitPrice.tryParse(price)!,
    );

UnitPrice px(String text) => UnitPrice.tryParse(text)!;

/// An in-memory database with both repositories, settings and two scripted feeds.
final class RefreshFixture {
  RefreshFixture._(this.db, this.clock, this.repo);

  static Future<RefreshFixture> create() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedInstrumentCategories(db);
    final clock = FixedClock(now, today: today);
    final repo = InvestmentRepository(
      database: db,
      clock: clock,
      ids: SequentialIdGenerator(prefix: 'inv'),
    );
    return RefreshFixture._(db, clock, repo);
  }

  final AppDatabase db;
  final FixedClock clock;
  final InvestmentRepository repo;
  late final PriceRepository prices = PriceRepository(db);
  late final SettingsRepository settings = SettingsRepository(db);
  final FeedScript amfi = FeedScript();
  final FeedScript exchange = FeedScript();
  late final FakePriceFeed amfiFeed = FakePriceFeed(
    feedId: amfiFeedId,
    respond: amfi.respond,
  );
  late final FakePriceFeed exchangeFeed = FakePriceFeed(
    feedId: exchangeFeedId,
    respond: exchange.respond,
  );
  late final PriceRefreshService service = PriceRefreshService(
    investments: repo,
    prices: prices,
    settings: settings,
    feeds: [amfiFeed, exchangeFeed],
    clock: clock,
  );

  void at(DateTime utc, LocalDate date) => clock.set(utc, today: date);

  Future<Instrument> fund(String? isin, {String? code}) =>
      repo.createInstrument(
        categoryId: 'equity_mf',
        name: 'Synthetic fund ${isin ?? code}',
        isin: isin,
        amfiCode: code,
        valuationMethod: ValuationMethod.nav,
      );

  Future<Instrument> stock(String isin) => repo.createInstrument(
    categoryId: 'stocks',
    name: 'Synthetic stock $isin',
    isin: isin,
    valuationMethod: ValuationMethod.price,
  );

  /// Buys 10 units on [boughtOn]; sells them all on [soldOn] when given.
  Future<Holding> hold(
    Instrument instrument,
    LocalDate boughtOn, {
    LocalDate? soldOn,
    String accountRef = '',
  }) async {
    final holding = await repo.createHolding(
      instrumentId: instrument.id,
      accountRef: accountRef,
      openedOn: boughtOn,
    );
    await repo.addTransaction(
      holdingId: holding.id,
      date: boughtOn,
      type: InvestmentTxnType.buy,
      units: Units.tryParse('10'),
      price: UnitPrice.tryParse('10'),
      amount: const Money(10000),
    );
    if (soldOn != null) {
      await repo.addTransaction(
        holdingId: holding.id,
        date: soldOn,
        type: InvestmentTxnType.sell,
        units: Units.tryParse('10'),
        price: UnitPrice.tryParse('10'),
        amount: const Money(10000),
      );
    }
    return holding;
  }

  Future<void> storePrice(
    String instrumentId,
    LocalDate date,
    String price, {
    String source = 'cas',
  }) => db.customStatement(
    'INSERT INTO prices (instrument_id, date, price_micro, source) '
    'VALUES (?, ?, ?, ?)',
    [instrumentId, date.toIso(), px(price).micro, source],
  );

  /// Every price row as `id|date|micro|source`, sorted.
  Future<List<String>> priceRows() async {
    final rows = await db
        .customSelect(
          'SELECT instrument_id, date, price_micro, source FROM prices '
          'ORDER BY instrument_id, date',
        )
        .get();
    return [
      for (final r in rows)
        '${r.data['instrument_id']}|${r.data['date']}|'
            '${r.data['price_micro']}|${r.data['source']}',
    ];
  }

  /// Deterministic dump of `prices` and `instruments`.
  Future<Map<String, List<Map<String, Object?>>>> dump() async => {
    'prices': [
      for (final r
          in await db
              .customSelect('SELECT * FROM prices ORDER BY instrument_id, date')
              .get())
        r.data,
    ],
    'instruments': [
      for (final r
          in await db
              .customSelect('SELECT * FROM instruments ORDER BY id')
              .get())
        r.data,
    ],
  };

  /// Keys of every stored `prices.*` setting, sorted.
  Future<List<String>> priceSettingKeys() async {
    final rows = await db
        .customSelect(
          "SELECT key FROM app_settings WHERE key LIKE 'prices.%' ORDER BY key",
        )
        .get();
    return [for (final r in rows) r.data['key']! as String];
  }

  Future<FeedSuccess?> lastOk(String feedId) async =>
      FeedSuccess.fromJson(await settings.read(lastOkKey(feedId)));

  Future<Object?> last(String feedId) => settings.read(lastAttemptKey(feedId));

  Future<void> failPriceInsertWhen(String condition) => db.customStatement(
    'CREATE TRIGGER t_fail BEFORE INSERT ON prices WHEN $condition '
    "BEGIN SELECT RAISE(ABORT, 'test'); END",
  );
}

String priceText(String id, LocalDate date, String price, String source) =>
    '$id|${date.toIso()}|${px(price).micro}|$source';

FeedRefreshResult feedResult(PriceRefreshReport report, String feedId) =>
    report.feeds.singleWhere((r) => r.feedId == feedId);

void main() {
  late RefreshFixture f;

  setUp(() async {
    f = await RefreshFixture.create();
  });

  group('needed set', () {
    test(
      'held fund and stock: one latest call each, only their rows written',
      () async {
        final a = await f.fund(isinA);
        final other = await f.fund(isinOther); // not held
        final s = await f.stock(isinS);
        final u = await f.stock(isinU); // not held
        await f.hold(a, day(6, 1));
        await f.hold(s, day(6, 1));
        f.amfi.latest = [
          amfiFile([
            row(isinOther, day(6, 14), '20'),
            row(isinA, day(6, 14), '10.5'),
          ]),
        ];
        f.exchange.latest = [
          priceFile(PriceSource.nse, [
            row(isinU, day(6, 14), '200'),
            row(isinS, day(6, 14), '100'),
          ]),
        ];

        final report = await f.service.refresh();

        expect(f.amfiFeed.calls, hasLength(1));
        expect(f.amfiFeed.calls.single.method, 'latest');
        expect(f.amfiFeed.calls.single.wantedIsins, {isinA});
        expect(f.exchangeFeed.calls, hasLength(1));
        expect(f.exchangeFeed.calls.single.method, 'latest');
        expect(f.exchangeFeed.calls.single.wantedIsins, {isinS});
        expect(
          await f.priceRows(),
          unorderedEquals([
            priceText(a.id, day(6, 14), '10.5', 'amfi'),
            priceText(s.id, day(6, 14), '100', 'nse'),
          ]),
        );
        expect(await f.prices.priceDates([other.id, u.id]), {
          other.id: <LocalDate>[],
          u.id: <LocalDate>[],
        });
        expect(report.feeds.map((r) => r.feedId), [amfiFeedId, exchangeFeedId]);
        for (final r in report.feeds) {
          expect(r.outcome, FeedRefreshOutcome.refreshed);
          expect(r.rowsWritten, 1);
          expect(r.backfillDates, 0);
          expect(r.error, isNull);
          expect(r.conflictIds, isEmpty);
        }
        expect(report.moves, isEmpty);
        final ok = (await f.lastOk(amfiFeedId))!;
        expect(ok.atUtc, now);
        expect(ok.fileDate, day(6, 14));
        expect(ok.rowsWritten, 1);
        expect(ok.instrumentIds, [a.id]);
        expect(await f.last(amfiFeedId), {
          'atUtc': '2028-06-15T06:00:00.000Z',
          'result': 'ok',
          'problem': null,
          'fileDate': '2028-06-14',
          'rowsWritten': 1,
        });
        expect((await f.lastOk(exchangeFeedId))!.instrumentIds, [s.id]);
      },
    );

    test('nothing held: no request and no record written', () async {
      // Fully sold within this month: no held month-end either.
      final sold = await f.fund(isinA);
      await f.hold(sold, day(6, 2), soldOn: day(6, 5));
      expect(await f.prices.isEmpty(), isTrue);
      // Unit-less methods never cause a call, even with an ISIN.
      final ppf = await f.repo.createInstrument(
        categoryId: 'ppf',
        name: 'Synthetic PPF',
        isin: isinB,
        valuationMethod: ValuationMethod.manual,
      );
      await f.repo.createHolding(instrumentId: ppf.id, openedOn: day(1, 1));
      final loan = await f.repo.createInstrument(
        categoryId: 'loans_given',
        name: 'Synthetic loan',
        valuationMethod: ValuationMethod.principal,
      );
      await f.repo.createHolding(instrumentId: loan.id, openedOn: day(1, 1));
      final fd = await f.repo.createInstrument(
        categoryId: 'fd',
        name: 'Synthetic FD',
        valuationMethod: ValuationMethod.fdAccrual,
      );
      await f.repo.createHolding(
        instrumentId: fd.id,
        openedOn: day(1, 1),
        rateBp: 700,
        compounding: Compounding.quarterly,
        payout: FdPayout.cumulative,
        maturityDate: LocalDate(2029, 1, 1),
      );

      final report = await f.service.refresh();

      expect(f.amfiFeed.calls, isEmpty);
      expect(f.exchangeFeed.calls, isEmpty);
      for (final r in report.feeds) {
        expect(r.outcome, FeedRefreshOutcome.nothingNeeded);
        expect(r.rowsWritten, 0);
        expect(r.backfillDates, 0);
        expect(r.codesFilled, 0);
        expect(r.conflictIds, isEmpty);
      }
      expect(await f.priceSettingKeys(), isEmpty);
    });
  });

  group('skip rule', () {
    late Instrument a;

    setUp(() async {
      a = await f.fund(isinA);
      await f.hold(a, day(6, 1));
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10')]),
      ];
    });

    test('a second refresh 1 h later is skipped; force fetches', () async {
      await f.service.refresh();
      expect(f.amfiFeed.calls, hasLength(1));

      f.clock.advance(const Duration(hours: 1));
      final skipped = await f.service.refresh();
      expect(f.amfiFeed.calls, hasLength(1));
      expect(
        feedResult(skipped, amfiFeedId).outcome,
        FeedRefreshOutcome.skipped,
      );
      expect(feedResult(skipped, amfiFeedId).rowsWritten, 0);
      // The records still describe the first fetch.
      expect((await f.lastOk(amfiFeedId))!.atUtc, now);

      final forced = await f.service.refresh(force: true);
      expect(f.amfiFeed.calls, hasLength(2));
      expect(
        feedResult(forced, amfiFeedId).outcome,
        FeedRefreshOutcome.refreshed,
      );
      expect(
        (await f.lastOk(amfiFeedId))!.atUtc,
        now.add(const Duration(hours: 1)),
      );
    });

    test('empty prices after rowsWritten: 0 still honours 12 h skip and backfillMisses', () async {
      // Fund held since April, absent from every AMFI file (prices stays empty).
      final missing = await f.fund(isinB);
      await f.hold(missing, day(4, 10));
      f.amfi.latest = [
        amfiFile([row(isinOther, day(6, 14), '10')]),
      ];
      f.amfi.history[day(5, 31)] = [
        amfiFile([row(isinOther, day(5, 31), '9')]),
      ];
      f.amfi.history[day(4, 30)] = [
        amfiFile([row(isinOther, day(4, 30), '8')]),
      ];

      final first = await f.service.refresh();
      expect(await f.prices.isEmpty(), isTrue);
      expect(
        feedResult(first, amfiFeedId).outcome,
        FeedRefreshOutcome.refreshed,
      );
      expect(feedResult(first, amfiFeedId).rowsWritten, 0);
      expect(feedResult(first, amfiFeedId).backfillDates, 2);
      expect(f.amfiFeed.calls, hasLength(3));

      // 1 h later: lastOk skips latest, and backfillMisses skips both month-ends.
      f.clock.advance(const Duration(hours: 1));
      final second = await f.service.refresh();
      expect(
        feedResult(second, amfiFeedId).outcome,
        FeedRefreshOutcome.skipped,
      );
      expect(feedResult(second, amfiFeedId).backfillDates, 0);
      expect(f.amfiFeed.calls, hasLength(3));

      // force fetches latest once, but recorded backfillMisses still skip May/Apr.
      final forced = await f.service.refresh(force: true);
      expect(
        feedResult(forced, amfiFeedId).outcome,
        FeedRefreshOutcome.refreshed,
      );
      expect(feedResult(forced, amfiFeedId).backfillDates, 0);
      expect(f.amfiFeed.calls, hasLength(4));
    });

    test(
      '13 h later with fileDate before the latest business day → fetched',
      () async {
        await f.service.refresh();
        // Friday 2028-06-16; the stored file is Wednesday's.
        f.at(now.add(const Duration(hours: 13)), day(6, 16));
        final report = await f.service.refresh();
        expect(f.amfiFeed.calls, hasLength(2));
        expect(
          feedResult(report, amfiFeedId).outcome,
          FeedRefreshOutcome.refreshed,
        );
      },
    );

    test(
      'on the Sunday after, with fileDate = that Friday → skipped',
      () async {
        await f.storePrice(a.id, day(6, 16), '10', source: 'amfi');
        await f.settings.write(
          lastOkKey(amfiFeedId),
          FeedSuccess(
            atUtc: DateTime.utc(2028, 6, 16, 13),
            fileDate: day(6, 16),
            rowsWritten: 1,
            instrumentIds: [a.id],
          ).toJson(),
        );
        f.at(DateTime.utc(2028, 6, 18, 23), day(6, 18)); // ~58 h later
        final report = await f.service.refresh();
        expect(f.amfiFeed.calls, isEmpty);
        expect(
          feedResult(report, amfiFeedId).outcome,
          FeedRefreshOutcome.skipped,
        );
      },
    );

    test('a newly held instrument is fetched within 12 h', () async {
      await f.service.refresh();
      final b = await f.fund(isinB);
      await f.hold(b, day(6, 1));
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10'), row(isinB, day(6, 14), '20')]),
      ];
      f.clock.advance(const Duration(hours: 1));
      final report = await f.service.refresh();
      expect(f.amfiFeed.calls, hasLength(2));
      expect(f.amfiFeed.calls.last.wantedIsins, {isinA, isinB});
      expect(
        feedResult(report, amfiFeedId).outcome,
        FeedRefreshOutcome.refreshed,
      );
      expect((await f.lastOk(amfiFeedId))!.instrumentIds, [a.id, b.id]..sort());
    });

    test('clock moved back: the 12 h rule does not skip', () async {
      await f.storePrice(a.id, day(6, 12), '10', source: 'amfi');
      await f.settings.write(
        lastOkKey(amfiFeedId),
        FeedSuccess(
          atUtc: now.add(const Duration(hours: 1)), // in the future
          fileDate: day(6, 12),
          rowsWritten: 1,
          instrumentIds: [a.id],
        ).toJson(),
      );
      final report = await f.service.refresh();
      expect(f.amfiFeed.calls, hasLength(1));
      expect(
        feedResult(report, amfiFeedId).outcome,
        FeedRefreshOutcome.refreshed,
      );
    });
  });

  group('write semantics', () {
    test(
      'a cas price on the same date is replaced by the feed price',
      () async {
        final a = await f.fund(isinA);
        await f.hold(a, day(6, 1));
        await f.storePrice(a.id, day(6, 14), '9');
        f.amfi.latest = [
          amfiFile([row(isinA, day(6, 14), '10.5')]),
        ];
        await f.service.refresh();
        expect(await f.priceRows(), [
          priceText(a.id, day(6, 14), '10.5', 'amfi'),
        ]);
      },
    );

    test(
      'a feed price on the same date is replaced; rows keep their own date',
      () async {
        final a = await f.fund(isinA);
        final s = await f.stock(isinS);
        await f.hold(a, day(6, 1));
        await f.hold(s, day(6, 1));
        await f.storePrice(a.id, day(6, 13), '9', source: 'amfi');
        await f.storePrice(s.id, day(6, 14), '99', source: 'bse');
        // An AMFI row dated two days before today.
        f.amfi.latest = [
          amfiFile([row(isinA, day(6, 13), '10')]),
        ];
        f.exchange.latest = [
          priceFile(PriceSource.nse, [row(isinS, day(6, 14), '101')]),
        ];
        await f.service.refresh();
        expect(
          await f.priceRows(),
          unorderedEquals([
            priceText(a.id, day(6, 13), '10', 'amfi'),
            priceText(s.id, day(6, 14), '101', 'nse'),
          ]),
        );
        expect((await f.lastOk(amfiFeedId))!.fileDate, day(6, 13));
      },
    );

    test('moves: 100 → 120 not flagged, 100 → 121 one move', () async {
      final a = await f.fund(isinA);
      final b = await f.fund(isinB);
      await f.hold(a, day(6, 1));
      await f.hold(b, day(6, 1));
      await f.storePrice(a.id, day(6, 10), '100');
      await f.storePrice(b.id, day(6, 9), '100', source: 'amfi');
      f.amfi.latest = [
        amfiFile([
          row(isinA, day(6, 14), '120'),
          row(isinB, day(6, 14), '121'),
        ]),
      ];
      final report = await f.service.refresh();
      expect(report.moves, [
        (
          instrumentId: b.id,
          fromDate: day(6, 9),
          from: px('100'),
          toDate: day(6, 14),
          to: px('121'),
        ),
      ]);
    });

    test('a move is not reported when its file rolled back', () async {
      final a = await f.fund(isinA);
      final b = await f.fund(isinB);
      await f.hold(a, day(6, 1));
      await f.hold(b, day(6, 1));
      await f.storePrice(a.id, day(6, 10), '100');
      await f.storePrice(b.id, day(6, 10), '100');
      // Matches are written in id order: the second insert fails.
      final failing = ([a.id, b.id]..sort()).last;
      f.amfi.latest = [
        amfiFile([
          row(isinA, day(6, 14), '150'),
          row(isinB, day(6, 14), '150'),
        ]),
      ];
      await f.failPriceInsertWhen("NEW.instrument_id = '$failing'");
      final before = await f.dump();
      await expectLater(f.service.refresh(), throwsA(anything));
      expect(await f.dump(), before);

      // With the fault gone the same file's moves are reported exactly once.
      await f.db.customStatement('DROP TRIGGER t_fail');
      final report = await f.service.refresh();
      expect(report.moves.map((m) => m.instrumentId), [
        for (final id in [a.id, b.id]..sort()) id,
      ]);
    });
  });

  group('AMFI code fill', () {
    test('an instrument with an ISIN and no code gets the row code', () async {
      final a = await f.fund(isinA);
      await f.hold(a, day(6, 1));
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10', code: '100123')]),
      ];
      final report = await f.service.refresh();
      expect((await f.repo.instrument(a.id))!.amfiCode, '100123');
      expect(feedResult(report, amfiFeedId).codesFilled, 1);
      expect(feedResult(report, amfiFeedId).rowsWritten, 1);
    });

    test(
      'a code already on another instrument: not filled, price written',
      () async {
        final a = await f.fund(isinA);
        await f.fund(null, code: '100123'); // not held
        await f.hold(a, day(6, 1));
        f.amfi.latest = [
          amfiFile([row(isinA, day(6, 14), '10', code: '100123')]),
        ];
        final report = await f.service.refresh();
        expect((await f.repo.instrument(a.id))!.amfiCode, isNull);
        expect(await f.priceRows(), [
          priceText(a.id, day(6, 14), '10', 'amfi'),
        ]);
        expect(feedResult(report, amfiFeedId).codesFilled, 0);
      },
    );

    test('a code conflict: no price for it, its id in conflictIds', () async {
      final a = await f.fund(isinA, code: '100111');
      final b = await f.fund(isinB);
      await f.hold(a, day(6, 1));
      await f.hold(b, day(6, 1));
      f.amfi.latest = [
        amfiFile([
          row(isinA, day(6, 14), '10', code: '100222'),
          row(isinB, day(6, 14), '20'),
        ]),
      ];
      final report = await f.service.refresh();
      final result = feedResult(report, amfiFeedId);
      expect(result.conflictIds, [a.id]);
      expect(result.rowsWritten, 1);
      expect(result.outcome, FeedRefreshOutcome.refreshed);
      expect(await f.priceRows(), [priceText(b.id, day(6, 14), '20', 'amfi')]);
      expect((await f.repo.instrument(a.id))!.amfiCode, '100111');
    });
  });

  group('exchange supplement', () {
    late Instrument s;
    late Instrument t;

    setUp(() async {
      s = await f.stock(isinS);
      t = await f.stock(isinT);
      await f.hold(s, day(6, 1));
      await f.hold(t, day(6, 1));
      f.exchange.latest = [
        priceFile(PriceSource.nse, [
          row(isinU, day(6, 14), '5'),
          row(isinS, day(6, 14), '100'),
        ]),
        priceFile(PriceSource.bse, [
          row(isinS, day(6, 14), '111'),
          row(isinT, day(6, 14), '200'),
        ]),
      ];
    });

    test(
      '[nse, bse]: NSE-matched rows stored as nse, the rest as bse',
      () async {
        final report = await f.service.refresh();
        expect(
          await f.priceRows(),
          unorderedEquals([
            priceText(s.id, day(6, 14), '100', 'nse'),
            priceText(t.id, day(6, 14), '200', 'bse'),
          ]),
        );
        expect(feedResult(report, exchangeFeedId).rowsWritten, 2);
        expect((await f.lastOk(exchangeFeedId))!.rowsWritten, 2);
      },
    );

    test(
      'one transaction per file: a fault in the bse file keeps the nse rows',
      () async {
        await f.failPriceInsertWhen("NEW.source = 'bse'");
        await expectLater(f.service.refresh(), throwsA(anything));
        expect(await f.priceRows(), [
          priceText(s.id, day(6, 14), '100', 'nse'),
        ]);
        expect(await f.lastOk(exchangeFeedId), isNull);
      },
    );
  });

  group('in-flight guard', () {
    test('two calls share one run; a later call starts a new run', () async {
      final a = await f.fund(isinA);
      await f.hold(a, day(6, 1));
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10')]),
      ];
      final gate = f.amfi.gate = Completer<void>();

      final first = f.service.refresh();
      final second = f.service.refresh(force: true);
      expect(identical(first, second), isTrue);
      gate.complete();
      final r1 = await first;
      final r2 = await second;
      expect(identical(r1, r2), isTrue);
      expect(f.amfiFeed.calls, hasLength(1));

      final third = f.service.refresh(force: true);
      expect(identical(third, first), isFalse);
      await third;
      expect(f.amfiFeed.calls, hasLength(2));
    });

    test('a run that throws releases the guard', () async {
      final a = await f.fund(isinA);
      await f.hold(a, day(6, 1));
      // Unscripted → StateError, which is not a PriceFeedException.
      await expectLater(f.service.refresh(), throwsStateError);
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10')]),
      ];
      final report = await f.service.refresh();
      expect(
        feedResult(report, amfiFeedId).outcome,
        FeedRefreshOutcome.refreshed,
      );
      expect(f.amfiFeed.calls, hasLength(2));
    });
  });

  group('constructor', () {
    PriceRefreshService build(
      List<PriceFeed> feeds, {
      PriceRepository? prices,
      SettingsRepository? settings,
    }) => PriceRefreshService(
      investments: f.repo,
      prices: prices ?? f.prices,
      settings: settings ?? f.settings,
      feeds: feeds,
      clock: f.clock,
    );

    test('unknown feed id → ArgumentError', () {
      final odd = FakePriceFeed(feedId: 'nav', respond: f.amfi.respond);
      expect(() => build([f.amfiFeed, odd]), throwsArgumentError);
    });

    test('duplicate feed ids → ArgumentError', () {
      final again = FakePriceFeed(feedId: amfiFeedId, respond: f.amfi.respond);
      expect(() => build([f.amfiFeed, again]), throwsArgumentError);
    });

    test('repositories over different databases → ArgumentError', () {
      // A second database on purpose; silence drift's debug warning.
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      addTearDown(
        () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false,
      );
      final other = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      expect(
        () => build([f.amfiFeed], prices: PriceRepository(other)),
        throwsArgumentError,
      );
      expect(
        () => build([f.amfiFeed], settings: SettingsRepository(other)),
        throwsArgumentError,
      );
    });

    test(
      'constructing the service makes no feed call and writes nothing',
      () async {
        final a = await f.fund(isinA);
        await f.hold(a, day(1, 15));
        build([f.amfiFeed, f.exchangeFeed]);
        await pumpEventQueue();
        expect(f.amfiFeed.calls, isEmpty);
        expect(f.exchangeFeed.calls, isEmpty);
        expect(await f.priceSettingKeys(), isEmpty);
      },
    );
  });
}
