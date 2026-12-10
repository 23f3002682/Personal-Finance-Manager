import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart';

const _isinA = 'INF000A01012';

void main() {
  late RepoFixture f;

  setUp(() async {
    f = await RepoFixture.create();
  });

  group('categories', () {
    test('the 15 seeded ones are listed in name order', () async {
      final all = await f.repo.categories();
      expect(all, hasLength(15));
      final names = all.map((c) => c.name.toLowerCase()).toList();
      expect(names, [...names]..sort());
    });

    test('includeArchived: false hides an archived one', () async {
      final c = (await f.repo.category('crypto'))!;
      await f.repo.updateCategory(
        InstrumentCategory(
          id: c.id,
          name: c.name,
          assetClass: c.assetClass,
          archived: true,
        ),
      );
      final visible = await f.repo.categories(includeArchived: false);
      expect(visible, hasLength(14));
      expect(visible.any((x) => x.id == 'crypto'), isFalse);
      expect(await f.repo.categories(), hasLength(15));
    });

    test(
      'create trims the name; blank is refused and writes nothing',
      () async {
        final made = await f.repo.createCategory(
          name: '  Art  ',
          assetClass: AssetClass.other,
        );
        expect(made.name, 'Art');
        expect(made.archived, isFalse);
        expect((await f.repo.category(made.id))!.name, 'Art');

        final before = await dumpInvestmentTables(f.db);
        await expectLater(
          f.repo.createCategory(name: '   ', assetClass: AssetClass.other),
          refuses(InvestmentProblem.blankName),
        );
        expect(await dumpInvestmentTables(f.db), before);
      },
    );

    test('update of an unknown id is notFound', () async {
      await expectLater(
        f.repo.updateCategory(
          InstrumentCategory(
            id: 'nope',
            name: 'X',
            assetClass: AssetClass.other,
          ),
        ),
        refuses(InvestmentProblem.notFound),
      );
    });

    test('update replaces name, class and archived flag', () async {
      final updated = await f.repo.updateCategory(
        InstrumentCategory(
          id: 'gold',
          name: 'Bullion',
          assetClass: AssetClass.other,
          archived: true,
        ),
      );
      final read = (await f.repo.category('gold'))!;
      expect(read.name, updated.name);
      expect(read.assetClass, AssetClass.other);
      expect(read.archived, isTrue);
    });

    test('two categories with the same name are both kept', () async {
      await f.repo.createCategory(name: 'Twin', assetClass: AssetClass.cash);
      await f.repo.createCategory(name: 'Twin', assetClass: AssetClass.cash);
      final twins = (await f.repo.categories()).where((c) => c.name == 'Twin');
      expect(twins, hasLength(2));
    });
  });

  group('instruments', () {
    test('create in an unknown or archived category', () async {
      await expectLater(
        f.instrument(ValuationMethod.nav, categoryId: 'missing'),
        refuses(InvestmentProblem.notFound),
      );
      await f.repo.updateCategory(
        InstrumentCategory(
          id: 'crypto',
          name: 'Crypto',
          assetClass: AssetClass.other,
          archived: true,
        ),
      );
      await expectLater(
        f.instrument(ValuationMethod.nav, categoryId: 'crypto'),
        refuses(InvestmentProblem.archivedCategory),
      );
      expect(await f.repo.instruments(), isEmpty);
    });

    test(
      'duplicate ISIN and duplicate AMFI code leave the table unchanged',
      () async {
        await f.instrument(ValuationMethod.nav, isin: _isinA, amfiCode: '100');
        final before = await dumpInvestmentTables(f.db);
        await expectLater(
          f.instrument(ValuationMethod.nav, name: 'Other', isin: _isinA),
          refuses(InvestmentProblem.duplicateIsin),
        );
        await expectLater(
          f.instrument(ValuationMethod.nav, name: 'Other', amfiCode: '100'),
          refuses(InvestmentProblem.duplicateAmfiCode),
        );
        expect(await dumpInvestmentTables(f.db), before);
      },
    );

    test(
      'an invalid ISIN is refused before duplicates are looked up',
      () async {
        await expectLater(
          f.instrument(ValuationMethod.nav, isin: 'bad'),
          refuses(InvestmentProblem.invalidIsin),
        );
        expect(await f.repo.instruments(), isEmpty);
      },
    );

    test('update keeping its own ISIN and AMFI code succeeds', () async {
      final i = await f.instrument(
        ValuationMethod.nav,
        isin: _isinA,
        amfiCode: '100',
      );
      final updated = await f.repo.updateInstrument(
        Instrument(
          id: i.id,
          categoryId: i.categoryId,
          name: 'Renamed',
          isin: _isinA,
          amfiCode: '100',
          symbol: 'SYN',
          valuationMethod: ValuationMethod.nav,
        ),
      );
      final read = (await f.repo.instrument(i.id))!;
      expect(read.name, updated.name);
      expect(read.symbol, 'SYN');
    });

    test('update to another instrument\'s ISIN is duplicateIsin', () async {
      await f.instrument(ValuationMethod.nav, name: 'A', isin: _isinA);
      final b = await f.instrument(ValuationMethod.nav, name: 'B');
      await expectLater(
        f.repo.updateInstrument(
          Instrument(
            id: b.id,
            categoryId: b.categoryId,
            name: 'B',
            isin: _isinA,
            valuationMethod: ValuationMethod.nav,
          ),
        ),
        refuses(InvestmentProblem.duplicateIsin),
      );
    });

    test('update of an unknown instrument is notFound', () async {
      await expectLater(
        f.repo.updateInstrument(
          Instrument(
            id: 'nope',
            categoryId: 'gold',
            name: 'X',
            valuationMethod: ValuationMethod.nav,
          ),
        ),
        refuses(InvestmentProblem.notFound),
      );
    });

    test(
      'method change is refused with a holding and allowed without',
      () async {
        final used = await f.instrument(ValuationMethod.nav, name: 'Used');
        await f.repo.createHolding(
          instrumentId: used.id,
          openedOn: LocalDate(2026, 1, 1),
        );
        Instrument asManual(Instrument i) => Instrument(
          id: i.id,
          categoryId: i.categoryId,
          name: i.name,
          valuationMethod: ValuationMethod.manual,
        );
        await expectLater(
          f.repo.updateInstrument(asManual(used)),
          refuses(InvestmentProblem.instrumentInUse),
        );
        expect(
          (await f.repo.instrument(used.id))!.valuationMethod,
          ValuationMethod.nav,
        );

        final free = await f.instrument(ValuationMethod.nav, name: 'Free');
        await f.repo.updateInstrument(asManual(free));
        expect(
          (await f.repo.instrument(free.id))!.valuationMethod,
          ValuationMethod.manual,
        );
      },
    );

    test('moving to an archived category is refused; staying in one is fine', () async {
      final i = await f.instrument(ValuationMethod.nav);
      Instrument inCategory(String id, {bool archived = false}) => Instrument(
        id: i.id,
        categoryId: id,
        name: i.name,
        valuationMethod: ValuationMethod.nav,
        archived: archived,
      );
      await f.repo.updateCategory(
        InstrumentCategory(
          id: 'crypto',
          name: 'Crypto',
          assetClass: AssetClass.other,
          archived: true,
        ),
      );
      await expectLater(
        f.repo.updateInstrument(inCategory('crypto')),
        refuses(InvestmentProblem.archivedCategory),
      );
      // Archive the category the instrument is already in, then keep it there.
      await f.repo.updateCategory(
        InstrumentCategory(
          id: i.categoryId,
          name: 'Other investments',
          assetClass: AssetClass.other,
          archived: true,
        ),
      );
      final stayed = await f.repo.updateInstrument(
        inCategory(i.categoryId, archived: true),
      );
      expect(stayed.archived, isTrue);
      expect((await f.repo.instrument(i.id))!.archived, isTrue);
    });

    test(
      'delete with a holding is refused; without removes it and its prices',
      () async {
        final used = await f.instrument(ValuationMethod.nav, name: 'Used');
        await f.repo.createHolding(
          instrumentId: used.id,
          openedOn: LocalDate(2026, 1, 1),
        );
        await expectLater(
          f.repo.deleteInstrument(used.id),
          refuses(InvestmentProblem.instrumentInUse),
        );
        expect(await f.repo.instrument(used.id), isNotNull);

        final free = await f.instrument(ValuationMethod.nav, name: 'Free');
        await f.db.customInsert(
          'INSERT INTO prices (instrument_id, date, price_micro, source) '
          "VALUES ('${free.id}', '2026-01-02', 1000000, 'amfi')",
        );
        await f.repo.deleteInstrument(free.id);
        expect(await f.repo.instrument(free.id), isNull);
        final prices = await f.db.customSelect('SELECT * FROM prices').get();
        expect(prices, isEmpty);
        await expectLater(
          f.repo.deleteInstrument(free.id),
          refuses(InvestmentProblem.notFound),
        );
      },
    );

    test('the categoryId filter and includeArchived', () async {
      await f.instrument(ValuationMethod.nav, name: 'In other');
      final gold = await f.instrument(
        ValuationMethod.price,
        name: 'In gold',
        categoryId: 'gold',
      );
      expect(await f.repo.instruments(), hasLength(2));
      final onlyGold = await f.repo.instruments(categoryId: 'gold');
      expect(onlyGold.map((i) => i.id), [gold.id]);
      await f.repo.updateInstrument(
        Instrument(
          id: gold.id,
          categoryId: 'gold',
          name: gold.name,
          valuationMethod: ValuationMethod.price,
          archived: true,
        ),
      );
      expect(await f.repo.instruments(includeArchived: false), hasLength(1));
    });
  });

  group('fillAmfiCode', () {
    test('fills a null code → true, and instrument() shows it', () async {
      final i = await f.instrument(ValuationMethod.nav, isin: _isinA);
      expect(await f.repo.fillAmfiCode(i.id, '100001'), isTrue);
      final stored = (await f.repo.instrument(i.id))!;
      expect(stored.amfiCode, '100001');
      expect(stored.isin, _isinA);
      expect(stored.name, i.name);
      expect(stored.valuationMethod, ValuationMethod.nav);
    });

    test('already set → false, unchanged', () async {
      final i = await f.instrument(
        ValuationMethod.nav,
        isin: _isinA,
        amfiCode: '100001',
      );
      final before = await dumpInvestmentTables(f.db);
      expect(await f.repo.fillAmfiCode(i.id, '100002'), isFalse);
      expect((await f.repo.instrument(i.id))!.amfiCode, '100001');
      expect(await dumpInvestmentTables(f.db), before);
    });

    test('code used by another instrument → false, unchanged', () async {
      await f.instrument(
        ValuationMethod.nav,
        name: 'Owner',
        amfiCode: '100001',
      );
      final i = await f.instrument(ValuationMethod.nav, isin: _isinA);
      final before = await dumpInvestmentTables(f.db);
      expect(await f.repo.fillAmfiCode(i.id, '100001'), isFalse);
      expect((await f.repo.instrument(i.id))!.amfiCode, isNull);
      expect(await dumpInvestmentTables(f.db), before);
    });

    test('unknown id → notFound', () async {
      await expectLater(
        f.repo.fillAmfiCode('missing', '100001'),
        refuses(InvestmentProblem.notFound),
      );
    });

    test("'12a' → invalidAmfiCode, nothing written", () async {
      final i = await f.instrument(ValuationMethod.nav, isin: _isinA);
      final before = await dumpInvestmentTables(f.db);
      await expectLater(
        f.repo.fillAmfiCode(i.id, '12a'),
        refuses(InvestmentProblem.invalidAmfiCode),
      );
      expect(await dumpInvestmentTables(f.db), before);
    });
  });
}
