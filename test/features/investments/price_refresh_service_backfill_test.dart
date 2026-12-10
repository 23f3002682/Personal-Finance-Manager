import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_plan.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_records.dart';
import 'package:expense_manager/features/investments/services/price_refresh_service.dart';
import 'package:flutter_test/flutter_test.dart';

// Shared fixture and file builders (that file's own tests are not imported).
import 'price_refresh_service_test.dart' hide main;

/// The `(method, date)` of every call on a fake feed.
List<(String, LocalDate?)> callsOf(RefreshFixture f, String feedId) => [
  for (final c in (feedId == amfiFeedId ? f.amfiFeed : f.exchangeFeed).calls)
    (c.method, c.date),
];

void main() {
  late RefreshFixture f;

  setUp(() async {
    f = await RefreshFixture.create();
  });

  group('backfill', () {
    late Instrument a;

    /// Answers every 2028 month-end up to May with [isin]'s price dated on it
    /// (plus a row of an instrument that is not held).
    void scriptMonthEnds(String isin) {
      for (var month = 1; month <= 5; month++) {
        final monthEnd = YearMonth(2028, month).lastDay;
        f.amfi.history[monthEnd] = [
          amfiFile([
            row(isinOther, monthEnd, '1'),
            row(isin, monthEnd, '$month'),
          ]),
        ];
      }
    }

    setUp(() async {
      a = await f.fund(isinA);
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10')]),
      ];
    });

    test('held since 2028-01-15 with no prices: newest 3, then the 2 older, '
        'then none', () async {
      await f.hold(a, day(1, 15));
      scriptMonthEnds(isinA);

      final first = await f.service.refresh();
      expect(callsOf(f, amfiFeedId), [
        ('latest', null),
        ('onOrBefore', day(5, 31)),
        ('onOrBefore', day(4, 30)),
        ('onOrBefore', day(3, 31)),
      ]);
      expect(
        f.amfiFeed.calls.skip(1).map((c) => c.wantedIsins),
        everyElement({isinA}),
      );
      final r1 = feedResult(first, amfiFeedId);
      expect(r1.outcome, FeedRefreshOutcome.refreshed);
      expect(r1.backfillDates, 3);
      expect(r1.rowsWritten, 4);
      // The records count the latest step only.
      expect((await f.lastOk(amfiFeedId))!.rowsWritten, 1);
      // Only the held instrument's rows are written.
      expect(await f.prices.priceDates([a.id]), {
        a.id: [day(3, 31), day(4, 30), day(5, 31), day(6, 14)],
      });
      expect(await f.priceRows(), hasLength(4));

      f.clock.advance(const Duration(hours: 1));
      final second = await f.service.refresh();
      expect(callsOf(f, amfiFeedId).skip(4), [
        ('onOrBefore', day(2, 29)),
        ('onOrBefore', day(1, 31)),
      ]);
      final r2 = feedResult(second, amfiFeedId);
      expect(r2.outcome, FeedRefreshOutcome.skipped);
      expect(r2.backfillDates, 2);
      expect(r2.rowsWritten, 2);

      f.clock.advance(const Duration(hours: 1));
      final third = await f.service.refresh();
      expect(f.amfiFeed.calls, hasLength(6));
      expect(feedResult(third, amfiFeedId).backfillDates, 0);
      expect(
        backfillMissesFromJson(
          await f.settings.read(backfillMissesKey(amfiFeedId)),
        ),
        isEmpty,
      );
    });

    test('a month-end whose file lacks the instrument is recorded and not '
        'asked again', () async {
      await f.hold(a, day(5, 10));
      f.amfi.history[day(5, 31)] = [
        amfiFile([row(isinOther, day(5, 31), '1')]),
      ];
      final first = await f.service.refresh();
      expect(feedResult(first, amfiFeedId).backfillDates, 1);
      expect(await f.settings.read(backfillMissesKey(amfiFeedId)), {
        '2028-05-31': [a.id],
      });

      f.clock.advance(const Duration(hours: 1));
      await f.service.refresh();
      expect(callsOf(f, amfiFeedId), [
        ('latest', null),
        ('onOrBefore', day(5, 31)),
      ]);
    });

    test(
      'a row dated before M − 6 is stored, but M is still recorded as missed',
      () async {
        await f.hold(a, day(5, 10));
        f.amfi.history[day(5, 31)] = [
          amfiFile([row(isinA, day(5, 24), '9')]),
        ];
        await f.service.refresh();
        expect(await f.prices.priceDates([a.id]), {
          a.id: [day(5, 24), day(6, 14)],
        });
        expect(await f.settings.read(backfillMissesKey(amfiFeedId)), {
          '2028-05-31': [a.id],
        });
      },
    );

    test(
      'notFound → every target id recorded, the next target still tried',
      () async {
        final b = await f.fund(isinB);
        await f.hold(a, day(4, 10));
        await f.hold(b, day(4, 10));
        f.amfi.latest = [
          amfiFile([
            row(isinA, day(6, 14), '10'),
            row(isinB, day(6, 14), '20'),
          ]),
        ];
        f.amfi.history[day(5, 31)] = const PriceFeedException(
          PriceFeedError.notFound,
        );
        f.amfi.history[day(4, 30)] = [
          amfiFile([row(isinA, day(4, 30), '8'), row(isinB, day(4, 29), '18')]),
        ];
        final report = await f.service.refresh();
        final result = feedResult(report, amfiFeedId);
        expect(result.backfillDates, 2);
        expect(result.rowsWritten, 4);
        expect(f.amfiFeed.calls[1].wantedIsins, {isinA, isinB});
        expect(await f.settings.read(backfillMissesKey(amfiFeedId)), {
          '2028-05-31': [a.id, b.id]..sort(),
        });

        f.clock.advance(const Duration(hours: 1));
        await f.service.refresh();
        expect(f.amfiFeed.calls, hasLength(3));
      },
    );

    test(
      'timeout on the first target: no further targets, no misses written',
      () async {
        await f.hold(a, day(1, 15));
        scriptMonthEnds(isinA);
        f.amfi.history[day(5, 31)] = const PriceFeedException(
          PriceFeedError.timeout,
        );
        final report = await f.service.refresh();
        expect(callsOf(f, amfiFeedId), [
          ('latest', null),
          ('onOrBefore', day(5, 31)),
        ]);
        final result = feedResult(report, amfiFeedId);
        expect(result.outcome, FeedRefreshOutcome.refreshed);
        expect(result.error, isNull);
        expect(result.backfillDates, 0);
        expect(result.rowsWritten, 1);
        expect(await f.settings.read(backfillMissesKey(amfiFeedId)), isNull);
        // The records describe the latest step only.
        expect(FeedAttempt.fromJson(await f.last(amfiFeedId))!.result, 'ok');

        // Nothing was recorded, so the next run asks for 05-31 again.
        f.amfi.history[day(5, 31)] = [
          amfiFile([row(isinA, day(5, 31), '5')]),
        ];
        f.clock.advance(const Duration(hours: 1));
        await f.service.refresh();
        expect(callsOf(f, amfiFeedId)[2], ('onOrBefore', day(5, 31)));
      },
    );

    test('nothing needed today: the backfill still runs', () async {
      await f.hold(a, day(4, 10), soldOn: day(6, 5));
      scriptMonthEnds(isinA);
      final report = await f.service.refresh();
      expect(callsOf(f, amfiFeedId), [
        ('onOrBefore', day(5, 31)),
        ('onOrBefore', day(4, 30)),
      ]);
      final result = feedResult(report, amfiFeedId);
      expect(result.outcome, FeedRefreshOutcome.nothingNeeded);
      expect(result.backfillDates, 2);
      // Backfill attempts never write the latest-step records.
      expect(await f.last(amfiFeedId), isNull);
      expect(await f.lastOk(amfiFeedId), isNull);
    });

    test(
      'a price already stored on M − 3: that month-end is not fetched',
      () async {
        await f.hold(a, day(4, 10));
        scriptMonthEnds(isinA);
        await f.storePrice(a.id, day(5, 28), '9');
        await f.service.refresh();
        expect(callsOf(f, amfiFeedId), [
          ('latest', null),
          ('onOrBefore', day(4, 30)),
        ]);
      },
    );

    test('exchange backfill asks with the stock ISIN and stores nse', () async {
      final s = await f.stock(isinS);
      await f.hold(s, day(5, 10));
      f.exchange.latest = [
        priceFile(PriceSource.nse, [row(isinS, day(6, 14), '100')]),
      ];
      f.exchange.history[day(5, 31)] = [
        priceFile(PriceSource.nse, [row(isinS, day(5, 31), '90')]),
      ];
      await f.service.refresh();
      expect(f.exchangeFeed.calls.last.method, 'onOrBefore');
      expect(f.exchangeFeed.calls.last.wantedIsins, {isinS});
      expect(await f.priceRows(), [
        priceText(s.id, day(5, 31), '90', 'nse'),
        priceText(s.id, day(6, 14), '100', 'nse'),
      ]);
    });

    test(
      'moves of latest and backfill rows are reported in write order',
      () async {
        await f.hold(a, day(5, 10));
        await f.storePrice(a.id, day(5, 20), '1'); // outside [05-25, 05-31]
        f.amfi.history[day(5, 31)] = [
          amfiFile([row(isinA, day(5, 31), '5')]),
        ];
        final report = await f.service.refresh();
        expect(report.moves, [
          (
            instrumentId: a.id,
            fromDate: day(5, 20),
            from: px('1'),
            toDate: day(6, 14),
            to: px('10'),
          ),
          (
            instrumentId: a.id,
            fromDate: day(5, 20),
            from: px('1'),
            toDate: day(5, 31),
            to: px('5'),
          ),
        ]);
      },
    );
    test('latest fills amfiCode; a same-run backfill row with a conflicting '
        'amfiCode is rejected and reported in conflictIds', () async {
      // Fund has ISIN only (amfiCode == null) held since May.
      await f.hold(a, day(5, 10));
      f.amfi.latest = [
        amfiFile([row(isinA, day(6, 14), '10', code: '100123')]),
      ];
      f.amfi.history[day(5, 31)] = [
        amfiFile([row(isinA, day(5, 29), '99', code: '999999')]),
      ];

      final report = await f.service.refresh();
      final result = feedResult(report, amfiFeedId);

      expect(result.outcome, FeedRefreshOutcome.refreshed);
      expect(result.rowsWritten, 1);
      expect(result.codesFilled, 1);
      expect(result.conflictIds, [a.id]);
      expect((await f.repo.instrument(a.id))!.amfiCode, '100123');
      expect(await f.priceRows(), [priceText(a.id, day(6, 14), '10', 'amfi')]);
    });
  });

  group('failures', () {
    test('offline: nothing written, last records the code, lastOk unchanged, '
        'no backfill, the other feed still runs', () async {
      final a = await f.fund(isinA);
      final s = await f.stock(isinS);
      await f.hold(a, day(3, 10)); // held month-ends exist
      await f.hold(s, day(6, 1));
      await f.storePrice(a.id, day(6, 9), '10', source: 'amfi');
      final oldOk = FeedSuccess(
        atUtc: DateTime.utc(2028, 6, 10, 6),
        fileDate: day(6, 9),
        rowsWritten: 1,
        instrumentIds: [a.id],
      ).toJson();
      await f.settings.write(lastOkKey(amfiFeedId), oldOk);
      f.amfi.latest = const PriceFeedException(PriceFeedError.offline);
      f.exchange.latest = [
        priceFile(PriceSource.nse, [row(isinS, day(6, 14), '100')]),
      ];

      final report = await f.service.refresh();

      final amfi = feedResult(report, amfiFeedId);
      expect(amfi.outcome, FeedRefreshOutcome.failed);
      expect(amfi.error, PriceFeedError.offline);
      expect(amfi.problem, isNull);
      expect(amfi.rowsWritten, 0);
      expect(amfi.backfillDates, 0);
      expect(f.amfiFeed.calls.map((c) => c.method), ['latest']);
      expect(await f.prices.priceDates([a.id]), {
        a.id: [day(6, 9)],
      });
      expect(await f.last(amfiFeedId), {
        'atUtc': '2028-06-15T06:00:00.000Z',
        'result': 'offline',
        'problem': null,
        'fileDate': null,
        'rowsWritten': 0,
      });
      expect(await f.settings.read(lastOkKey(amfiFeedId)), oldOk);
      expect(await f.settings.read(backfillMissesKey(amfiFeedId)), isNull);

      final exchange = feedResult(report, exchangeFeedId);
      expect(exchange.outcome, FeedRefreshOutcome.refreshed);
      expect(await f.prices.priceDates([s.id]), {
        s.id: [day(6, 14)],
      });
    });

    test('invalid + tooFewRows is recorded with its problem', () async {
      final a = await f.fund(isinA);
      await f.hold(a, day(6, 1));
      f.amfi.latest = const PriceFeedException(
        PriceFeedError.invalid,
        problem: PriceFileProblem.tooFewRows,
      );
      final report = await f.service.refresh();
      final result = feedResult(report, amfiFeedId);
      expect(result.outcome, FeedRefreshOutcome.failed);
      expect(result.error, PriceFeedError.invalid);
      expect(result.problem, PriceFileProblem.tooFewRows);
      final attempt = FeedAttempt.fromJson(await f.last(amfiFeedId))!;
      expect(attempt.result, 'invalid');
      expect(attempt.problem, 'tooFewRows');
      expect(attempt.rowsWritten, 0);
      expect(await f.lastOk(amfiFeedId), isNull);
      expect(await f.priceRows(), isEmpty);
    });

    test(
      'a fault on the 2nd price insert of a file: refresh throws, that file '
      'leaves the database unchanged, the earlier feed keeps its rows',
      () async {
        final a = await f.fund(isinA);
        final s = await f.stock(isinS);
        final t = await f.stock(isinT);
        await f.hold(a, day(6, 1));
        await f.hold(s, day(6, 1));
        await f.hold(t, day(6, 1));
        f.amfi.latest = [
          amfiFile([row(isinA, day(6, 14), '10')]),
        ];
        f.exchange.latest = [
          priceFile(PriceSource.nse, [
            row(isinS, day(6, 14), '100'),
            row(isinT, day(6, 14), '200'),
          ]),
        ];
        // Matches are written in id order: fail the second one.
        final second = ([s.id, t.id]..sort()).last;
        await f.failPriceInsertWhen("NEW.instrument_id = '$second'");
        Map<String, Object?>? before;
        f.exchange.beforeLatest = () async => before = await f.dump();

        await expectLater(
          f.service.refresh(),
          throwsA(
            isA<Exception>().having((e) => '$e', 'text', contains('test')),
          ),
        );

        expect(before, isNotNull);
        expect(await f.dump(), before);
        expect(await f.priceRows(), [
          priceText(a.id, day(6, 14), '10', 'amfi'),
        ]);
        expect(await f.lastOk(amfiFeedId), isNotNull);
        expect(await f.lastOk(exchangeFeedId), isNull);
        expect(await f.last(exchangeFeedId), isNull);
      },
    );

    test('a fault on the code fill rolls back the file prices too', () async {
      final a = await f.fund(isinA);
      final b = await f.fund(isinB);
      await f.hold(a, day(6, 1));
      await f.hold(b, day(6, 1));
      await f.storePrice(b.id, day(6, 14), '9');
      f.amfi.latest = [
        amfiFile([
          row(isinA, day(6, 14), '10', code: '100123'),
          row(isinB, day(6, 14), '20'),
        ]),
      ];
      await f.db.customStatement(
        'CREATE TRIGGER t_fail BEFORE UPDATE ON instruments '
        "BEGIN SELECT RAISE(ABORT, 'test'); END",
      );
      final before = await f.dump();
      await expectLater(f.service.refresh(), throwsA(anything));
      expect(await f.dump(), before);
      expect(await f.lastOk(amfiFeedId), isNull);
    });
  });

  group('restore rule', () {
    test(
      'BackupService.restore clears prices.* settings while preserving other '
      'settings, and a post-restore CAS price does not suppress refresh',
      () async {
        final a = await f.fund(isinA);
        await f.hold(a, day(4, 10));
        await f.storePrice(a.id, day(6, 14), '10');
        await f.settings.write('financialYearStartMonth', 4);
        await f.settings.write(
          lastOkKey(amfiFeedId),
          FeedSuccess(
            atUtc: now.subtract(const Duration(hours: 1)),
            fileDate: day(6, 14),
            rowsWritten: 1,
            instrumentIds: [a.id],
          ).toJson(),
        );
        await f.settings.write(
          backfillMissesKey(amfiFeedId),
          backfillMissesToJson({
            day(5, 31): {a.id},
            day(4, 30): {a.id},
          }),
        );
        await f.settings.write(
          lastAttemptKey(exchangeFeedId),
          FeedAttempt(atUtc: now, result: 'offline', rowsWritten: 0).toJson(),
        );

        final srcDir = await Directory.systemTemp.createTemp('pfm_pr2_src_');
        final dstDir = await Directory.systemTemp.createTemp('pfm_pr2_dst_');
        addTearDown(() => srcDir.delete(recursive: true));
        addTearDown(() => dstDir.delete(recursive: true));
        final srcBackup = BackupService(
          database: f.db,
          files: EncryptedFileStore(
            directory: srcDir,
            keyStore: InMemoryKeyStore(),
          ),
        );
        const passphrase = 'correct horse battery staple';
        final exported = await srcBackup.export(passphrase: passphrase);

        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        addTearDown(
          () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false,
        );
        final restored = await RefreshFixture.create();
        final dstBackup = BackupService(
          database: restored.db,
          files: EncryptedFileStore(
            directory: dstDir,
            keyStore: InMemoryKeyStore(),
          ),
        );
        await dstBackup.restore(bytes: exported, passphrase: passphrase);

        expect(await restored.prices.isEmpty(), isTrue);
        expect(await restored.priceSettingKeys(), isEmpty);
        expect(await restored.settings.read('financialYearStartMonth'), 4);

        // A post-restore CAS import inserts a cas-sourced price before refresh.
        expect(
          await restored.prices.insertCasPriceIfAbsent(
            instrumentId: a.id,
            date: day(4, 10),
            price: px('8'),
          ),
          isTrue,
        );
        expect(await restored.prices.isEmpty(), isFalse);

        restored.amfi.latest = [
          amfiFile([row(isinA, day(6, 14), '10')]),
        ];
        restored.amfi.history[day(5, 31)] = [
          amfiFile([row(isinA, day(5, 29), '9')]),
        ];
        restored.amfi.history[day(4, 30)] = [
          amfiFile([row(isinA, day(4, 28), '8.5')]),
        ];

        final report = await restored.service.refresh();

        expect(callsOf(restored, amfiFeedId), [
          ('latest', null),
          ('onOrBefore', day(5, 31)),
          ('onOrBefore', day(4, 30)),
        ]);
        final result = feedResult(report, amfiFeedId);
        expect(result.outcome, FeedRefreshOutcome.refreshed);
        expect(result.rowsWritten, 3);
        expect(result.backfillDates, 2);
        expect(
          backfillMissesFromJson(
            await restored.settings.read(backfillMissesKey(amfiFeedId)),
          ),
          isEmpty,
        );
        expect(await restored.last(exchangeFeedId), isNull);
      },
    );
  });
}
