import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
  });

  Future<List<InstrumentCategoryRow>> rows() => db
      .customSelect('SELECT * FROM instrument_categories ORDER BY rowid')
      .map((r) => db.instrumentCategories.map(r.data))
      .get();

  test('exactly the 15 D-055 defaults, ids, names and classes in '
      'order', () {
    expect(
      [
        for (final c in defaultInstrumentCategories)
          (c.id, c.name, c.assetClass),
      ],
      [
        ('equity_mf', 'Equity mutual funds', AssetClass.equity),
        ('debt_mf', 'Debt mutual funds', AssetClass.debt),
        ('hybrid_mf', 'Hybrid mutual funds', AssetClass.hybrid),
        ('stocks', 'Stocks', AssetClass.equity),
        ('etf', 'ETFs', AssetClass.equity),
        ('fd', 'Fixed deposits', AssetClass.debt),
        ('ppf', 'PPF', AssetClass.debt),
        ('epf', 'EPF', AssetClass.debt),
        ('nps', 'NPS', AssetClass.hybrid),
        ('gold', 'Gold & SGB', AssetClass.gold),
        ('bonds', 'Bonds', AssetClass.debt),
        ('crypto', 'Crypto', AssetClass.other),
        ('real_estate', 'Real estate', AssetClass.realEstate),
        ('loans_given', 'Loans given', AssetClass.debt),
        ('other_investments', 'Other investments', AssetClass.other),
      ],
    );
  });

  test('loans_given is debt; there is no RD category; the list is '
      'unmodifiable', () {
    expect(
      defaultInstrumentCategories
          .singleWhere((c) => c.id == 'loans_given')
          .assetClass,
      AssetClass.debt,
    );
    expect(
      defaultInstrumentCategories.where((c) => c.id.contains('rd')),
      isEmpty,
    );
    expect(
      () => defaultInstrumentCategories.add((
        id: 'rd',
        name: 'RD',
        assetClass: AssetClass.debt,
      )),
      throwsUnsupportedError,
    );
  });

  test('seeding inserts the 15 rows in list order, not archived', () async {
    await seedInstrumentCategories(db);
    final seeded = await rows();
    expect(seeded.map((r) => r.id), [
      for (final c in defaultInstrumentCategories) c.id,
    ]);
    for (final (i, row) in seeded.indexed) {
      expect(row.name, defaultInstrumentCategories[i].name);
      expect(row.assetClass, defaultInstrumentCategories[i].assetClass.wire);
      expect(row.archived, isFalse);
    }
  });

  test('seeding twice keeps 15 rows', () async {
    await seedInstrumentCategories(db);
    await seedInstrumentCategories(db);
    expect(await rows(), hasLength(15));
  });

  test('a renamed and an archived default stay as the user left them, and a '
      'user category is untouched', () async {
    await seedInstrumentCategories(db);
    await db.customStatement(
      "UPDATE instrument_categories SET name = 'My funds', asset_class = 'hybrid' "
      "WHERE id = 'equity_mf'",
    );
    await db.customStatement(
      "UPDATE instrument_categories SET archived = 1 WHERE id = 'crypto'",
    );
    await db.customStatement(
      'INSERT INTO instrument_categories (id, name, asset_class) '
      "VALUES ('user-art', 'Art', 'other')",
    );
    await seedInstrumentCategories(db);
    final byId = {for (final r in await rows()) r.id: r};
    expect(byId, hasLength(16));
    expect(byId['equity_mf']!.name, 'My funds');
    expect(byId['equity_mf']!.assetClass, 'hybrid');
    expect(byId['crypto']!.archived, isTrue);
    expect(byId['user-art']!.name, 'Art');
    expect(byId['user-art']!.assetClass, 'other');
  });

  test('a deleted default comes back on the next seeding', () async {
    await seedInstrumentCategories(db);
    await db.customStatement(
      "DELETE FROM instrument_categories WHERE id = 'nps'",
    );
    await seedInstrumentCategories(db);
    expect(await rows(), hasLength(15));
  });
}
