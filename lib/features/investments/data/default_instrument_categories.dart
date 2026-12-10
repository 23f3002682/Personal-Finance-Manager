import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../domain/investment_codes.dart';

/// A seeded instrument category. Ids are stable so tests and later cards can refer to them.
typedef DefaultInstrumentCategory = ({
  String id,
  String name,
  AssetClass assetClass,
});

/// D-055 d. No RD (the user can add categories later).
final List<DefaultInstrumentCategory>
defaultInstrumentCategories = List.unmodifiable(<DefaultInstrumentCategory>[
  (id: 'equity_mf', name: 'Equity mutual funds', assetClass: AssetClass.equity),
  (id: 'debt_mf', name: 'Debt mutual funds', assetClass: AssetClass.debt),
  (id: 'hybrid_mf', name: 'Hybrid mutual funds', assetClass: AssetClass.hybrid),
  (id: 'stocks', name: 'Stocks', assetClass: AssetClass.equity),
  (id: 'etf', name: 'ETFs', assetClass: AssetClass.equity),
  (id: 'fd', name: 'Fixed deposits', assetClass: AssetClass.debt),
  (id: 'ppf', name: 'PPF', assetClass: AssetClass.debt),
  (id: 'epf', name: 'EPF', assetClass: AssetClass.debt),
  (id: 'nps', name: 'NPS', assetClass: AssetClass.hybrid),
  (id: 'gold', name: 'Gold & SGB', assetClass: AssetClass.gold),
  (id: 'bonds', name: 'Bonds', assetClass: AssetClass.debt),
  (id: 'crypto', name: 'Crypto', assetClass: AssetClass.other),
  (id: 'real_estate', name: 'Real estate', assetClass: AssetClass.realEstate),
  (id: 'loans_given', name: 'Loans given', assetClass: AssetClass.debt),
  (
    id: 'other_investments',
    name: 'Other investments',
    assetClass: AssetClass.other,
  ),
]);

/// Inserts the defaults in list order with `insertOrIgnore`, in one
/// transaction. Existing rows (renames, archived flags) are left untouched.
Future<void> seedInstrumentCategories(AppDatabase database) =>
    database.transaction(() async {
      for (final entry in defaultInstrumentCategories) {
        await database
            .into(database.instrumentCategories)
            .insert(
              InstrumentCategoriesCompanion.insert(
                id: entry.id,
                name: entry.name,
                assetClass: entry.assetClass.wire,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
    });
