import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart';

void main() {
  late RepoFixture f;
  late PriceRepository prices;
  late String fund;
  late String other;

  Future<void> insertPrice(String instrumentId, String date, int micro) =>
      f.db.customStatement(
        'INSERT INTO prices (instrument_id, date, price_micro, source) '
        "VALUES (?, ?, ?, 'amfi')",
        [instrumentId, date, micro],
      );

  setUp(() async {
    f = await RepoFixture.create();
    prices = PriceRepository(f.db);
    fund = (await f.instrument(ValuationMethod.nav, name: 'Fund A')).id;
    other = (await f.instrument(ValuationMethod.nav, name: 'Fund B')).id;
    await insertPrice(fund, '2024-03-01', 10000000);
    await insertPrice(fund, '2024-03-05', 11000000);
    await insertPrice(fund, '2024-03-10', 12000000);
    await insertPrice(other, '2024-03-07', 99000000);
  });

  test('a price on the exact date is returned', () async {
    final p = await prices.priceOnOrBefore(fund, LocalDate(2024, 3, 5));
    expect(p, isNotNull);
    expect(p!.instrumentId, fund);
    expect(p.date, LocalDate(2024, 3, 5));
    expect(p.price, const UnitPrice(11000000));
  });

  test('otherwise the latest earlier date', () async {
    final p = await prices.priceOnOrBefore(fund, LocalDate(2024, 3, 9));
    expect(p!.date, LocalDate(2024, 3, 5));
    expect(p.price, const UnitPrice(11000000));
  });

  test('none on or before the date → null', () async {
    expect(await prices.priceOnOrBefore(fund, LocalDate(2024, 2, 29)), isNull);
  });

  test('a later price is never returned', () async {
    final p = await prices.priceOnOrBefore(fund, LocalDate(2024, 3, 4));
    expect(p!.date, LocalDate(2024, 3, 1));
    final latest = await prices.priceOnOrBefore(fund, LocalDate(2030, 1, 1));
    expect(latest!.date, LocalDate(2024, 3, 10));
  });

  test("another instrument's price is ignored", () async {
    // other's 03-07 price is later than fund's 03-05 one but must not win.
    final p = await prices.priceOnOrBefore(fund, LocalDate(2024, 3, 8));
    expect(p!.instrumentId, fund);
    expect(p.date, LocalDate(2024, 3, 5));
    expect(await prices.priceOnOrBefore(other, LocalDate(2024, 3, 6)), isNull);
    expect(
      await prices.priceOnOrBefore('missing', LocalDate(2024, 3, 8)),
      isNull,
    );
  });

  Future<List<Map<String, Object?>>> dumpPrices() async => [
    for (final r
        in await f.db
            .customSelect('SELECT * FROM prices ORDER BY instrument_id, date')
            .get())
      r.data,
  ];

  group('upsertFeedPrice', () {
    test('inserts a new row', () async {
      await prices.upsertFeedPrice(
        instrumentId: other,
        date: LocalDate(2024, 3, 8),
        price: const UnitPrice(98000000),
        source: PriceSource.nse,
      );
      final p = await prices.priceOnOrBefore(other, LocalDate(2024, 3, 8));
      expect(p!.date, LocalDate(2024, 3, 8));
      expect(p.price, const UnitPrice(98000000));
      final rows = await dumpPrices();
      expect(rows, hasLength(5));
      expect(
        rows.where((r) => r['date'] == '2024-03-08').single['source'],
        'nse',
      );
    });

    test(
      'same (instrument, date) replaces price and source (cas → nse)',
      () async {
        await f.db.customStatement(
          'INSERT INTO prices (instrument_id, date, price_micro, source) '
          "VALUES (?, '2024-03-20', 5000000, 'cas')",
          [fund],
        );
        await prices.upsertFeedPrice(
          instrumentId: fund,
          date: LocalDate(2024, 3, 20),
          price: const UnitPrice(13000000),
          source: PriceSource.nse,
        );
        final same = (await dumpPrices()).where(
          (r) => r['instrument_id'] == fund && r['date'] == '2024-03-20',
        );
        expect(same.single['price_micro'], 13000000);
        expect(same.single['source'], 'nse');
        expect(await dumpPrices(), hasLength(5));
      },
    );

    test('an older feed price for the same date is replaced', () async {
      await prices.upsertFeedPrice(
        instrumentId: fund,
        date: LocalDate(2024, 3, 5),
        price: const UnitPrice(11500000),
        source: PriceSource.amfi,
      );
      final p = await prices.priceOnOrBefore(fund, LocalDate(2024, 3, 5));
      expect(p!.price, const UnitPrice(11500000));
      expect(await dumpPrices(), hasLength(4));
    });

    test('source cas → ArgumentError and nothing written', () async {
      final before = await dumpPrices();
      await expectLater(
        prices.upsertFeedPrice(
          instrumentId: fund,
          date: LocalDate(2024, 3, 5),
          price: const UnitPrice(1),
          source: PriceSource.cas,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Feed prices cannot be cas.',
          ),
        ),
      );
      expect(await dumpPrices(), before);
    });

    test('price 0 or negative → ArgumentError and nothing written', () async {
      final before = await dumpPrices();
      for (final micro in [0, -5]) {
        await expectLater(
          prices.upsertFeedPrice(
            instrumentId: fund,
            date: LocalDate(2024, 3, 21),
            price: UnitPrice(micro),
            source: PriceSource.amfi,
          ),
          throwsArgumentError,
        );
      }
      expect(await dumpPrices(), before);
    });

    test('an unknown instrument fails through the foreign key', () async {
      final before = await dumpPrices();
      await expectLater(
        prices.upsertFeedPrice(
          instrumentId: 'missing',
          date: LocalDate(2024, 3, 21),
          price: const UnitPrice(1000000),
          source: PriceSource.amfi,
        ),
        throwsA(anything),
      );
      expect(await dumpPrices(), before);
    });

    test(
      'inside a transaction that later throws, prices are unchanged',
      () async {
        final before = await dumpPrices();
        await expectLater(
          f.db.transaction(() async {
            await prices.upsertFeedPrice(
              instrumentId: fund,
              date: LocalDate(2024, 3, 5),
              price: const UnitPrice(77000000),
              source: PriceSource.amfi,
            );
            await prices.upsertFeedPrice(
              instrumentId: other,
              date: LocalDate(2024, 3, 22),
              price: const UnitPrice(77000000),
              source: PriceSource.bse,
            );
            throw StateError('later failure');
          }),
          throwsStateError,
        );
        expect(await dumpPrices(), before);
      },
    );
  });

  group('priceBefore', () {
    test('excludes the same date', () async {
      final p = await prices.priceBefore(fund, LocalDate(2024, 3, 5));
      expect(p!.date, LocalDate(2024, 3, 1));
      expect(p.price, const UnitPrice(10000000));
      expect(p.instrumentId, fund);
    });
    test(
      'latest strictly earlier; none → null; other instruments ignored',
      () async {
        expect(
          (await prices.priceBefore(fund, LocalDate(2024, 3, 9)))!.date,
          LocalDate(2024, 3, 5),
        );
        expect(await prices.priceBefore(fund, LocalDate(2024, 3, 1)), isNull);
        expect(await prices.priceBefore(other, LocalDate(2024, 3, 7)), isNull);
        expect(
          await prices.priceBefore('missing', LocalDate(2030, 1, 1)),
          isNull,
        );
      },
    );
  });

  group('priceDates', () {
    test('ascending per id; unknown ids map to an empty list', () async {
      // Insert out of order to prove the sort.
      await insertPrice(other, '2024-01-02', 1000000);
      final dates = await prices.priceDates([other, fund, 'missing']);
      expect(dates.keys.toSet(), {other, fund, 'missing'});
      expect(dates[fund], [
        LocalDate(2024, 3, 1),
        LocalDate(2024, 3, 5),
        LocalDate(2024, 3, 10),
      ]);
      expect(dates[other], [LocalDate(2024, 1, 2), LocalDate(2024, 3, 7)]);
      expect(dates['missing'], isEmpty);
    });
    test('no ids → empty map; only requested ids are returned', () async {
      expect(await prices.priceDates(const []), isEmpty);
      expect((await prices.priceDates([fund])).keys, [fund]);
    });
  });

  group('isEmpty', () {
    test('false with rows, true with none', () async {
      expect(await prices.isEmpty(), isFalse);
      await f.db.customStatement('DELETE FROM prices');
      expect(await prices.isEmpty(), isTrue);
    });
  });

  group('insertCasPriceIfAbsent', () {
    Map<String, Object?> rowOf(
      List<Map<String, Object?>> rows,
      String id,
      String date,
    ) => rows.singleWhere((r) => r['instrument_id'] == id && r['date'] == date);

    test('inserts a new row with source cas (true)', () async {
      final inserted = await prices.insertCasPriceIfAbsent(
        instrumentId: fund,
        date: LocalDate(2024, 3, 20),
        price: const UnitPrice(13000000),
      );
      expect(inserted, isTrue);
      final row = rowOf(await dumpPrices(), fund, '2024-03-20');
      expect(row['source'], 'cas');
      expect(row['price_micro'], 13000000);
      expect(await dumpPrices(), hasLength(5));
    });

    test(
      'an existing feed (amfi) row on that date is untouched (false)',
      () async {
        final before = await dumpPrices();
        final inserted = await prices.insertCasPriceIfAbsent(
          instrumentId: fund,
          date: LocalDate(2024, 3, 5),
          price: const UnitPrice(1),
        );
        expect(inserted, isFalse);
        expect(await dumpPrices(), before);
      },
    );

    test('an existing cas row is untouched (false)', () async {
      await prices.insertCasPriceIfAbsent(
        instrumentId: fund,
        date: LocalDate(2024, 3, 20),
        price: const UnitPrice(13000000),
      );
      final before = await dumpPrices();
      final inserted = await prices.insertCasPriceIfAbsent(
        instrumentId: fund,
        date: LocalDate(2024, 3, 20),
        price: const UnitPrice(14000000),
      );
      expect(inserted, isFalse);
      expect(await dumpPrices(), before);
    });

    test('price 0 or negative → ArgumentError and nothing written', () async {
      final before = await dumpPrices();
      for (final micro in [0, -5]) {
        await expectLater(
          prices.insertCasPriceIfAbsent(
            instrumentId: fund,
            date: LocalDate(2024, 3, 21),
            price: UnitPrice(micro),
          ),
          throwsArgumentError,
        );
      }
      expect(await dumpPrices(), before);
    });

    test('an unknown instrument fails through the foreign key', () async {
      final before = await dumpPrices();
      await expectLater(
        prices.insertCasPriceIfAbsent(
          instrumentId: 'missing',
          date: LocalDate(2024, 3, 21),
          price: const UnitPrice(1000000),
        ),
        throwsA(anything),
      );
      expect(await dumpPrices(), before);
    });
  });

  group('deleteCasPrice', () {
    test('deletes a cas row', () async {
      await prices.insertCasPriceIfAbsent(
        instrumentId: fund,
        date: LocalDate(2024, 3, 20),
        price: const UnitPrice(13000000),
      );
      await prices.deleteCasPrice(fund, LocalDate(2024, 3, 20));
      expect(
        (await dumpPrices()).where((r) => r['date'] == '2024-03-20'),
        isEmpty,
      );
      expect(await dumpPrices(), hasLength(4));
    });

    test('leaves an amfi row (also one that replaced a cas row)', () async {
      await prices.insertCasPriceIfAbsent(
        instrumentId: fund,
        date: LocalDate(2024, 3, 20),
        price: const UnitPrice(13000000),
      );
      await prices.upsertFeedPrice(
        instrumentId: fund,
        date: LocalDate(2024, 3, 20),
        price: const UnitPrice(13500000),
        source: PriceSource.amfi,
      );
      final before = await dumpPrices();
      await prices.deleteCasPrice(fund, LocalDate(2024, 3, 20));
      await prices.deleteCasPrice(fund, LocalDate(2024, 3, 5));
      expect(await dumpPrices(), before);
    });

    test('a missing row is a no-op', () async {
      final before = await dumpPrices();
      await prices.deleteCasPrice(fund, LocalDate(2030, 1, 1));
      await prices.deleteCasPrice('missing', LocalDate(2024, 3, 5));
      expect(await dumpPrices(), before);
    });
  });
}
