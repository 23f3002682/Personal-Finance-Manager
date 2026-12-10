import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import '../domain/investment_codes.dart';
import '../domain/valuation.dart';

/// Reads stored prices; [upsertFeedPrice] is called only by the price refresh
/// service, [insertCasPriceIfAbsent] and [deleteCasPrice] only by
/// `CasImportService`. The write methods open no transaction of their own, so
/// each service can group its writes inside one `database.transaction`.
final class PriceRepository {
  /// Creates a repository over [database].
  PriceRepository(this.database);

  final AppDatabase database;

  /// Latest stored price of [instrumentId] dated on or before [date], or null.
  Future<PricePoint?> priceOnOrBefore(
    String instrumentId,
    LocalDate date,
  ) async {
    // ISO dates sort as text; (instrument_id, date) is the primary key.
    final row =
        await (database.select(database.prices)
              ..where(
                (t) =>
                    t.instrumentId.equals(instrumentId) &
                    t.date.isSmallerOrEqualValue(date.toIso()),
              )
              ..orderBy([(t) => OrderingTerm.desc(t.date)])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _pointOf(row);
  }

  /// Latest stored price strictly before [date], or null.
  Future<PricePoint?> priceBefore(String instrumentId, LocalDate date) async {
    final row =
        await (database.select(database.prices)
              ..where(
                (t) =>
                    t.instrumentId.equals(instrumentId) &
                    t.date.isSmallerThanValue(date.toIso()),
              )
              ..orderBy([(t) => OrderingTerm.desc(t.date)])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _pointOf(row);
  }

  /// Every stored price date per id, ascending; every requested id is a key (empty list when none).
  Future<Map<String, List<LocalDate>>> priceDates(
    Iterable<String> instrumentIds,
  ) async {
    final ids = instrumentIds.toSet();
    final result = {for (final id in ids) id: <LocalDate>[]};
    if (ids.isEmpty) return result;
    final rows =
        await (database.select(database.prices)
              ..where((t) => t.instrumentId.isIn(ids))
              ..orderBy([
                (t) => OrderingTerm.asc(t.instrumentId),
                (t) => OrderingTerm.asc(t.date),
              ]))
            .get();
    for (final row in rows) {
      result[row.instrumentId]!.add(LocalDate.parse(row.date));
    }
    return result;
  }

  /// True when `prices` holds no row at all.
  Future<bool> isEmpty() async {
    final rows = await (database.select(database.prices)..limit(1)).get();
    return rows.isEmpty;
  }

  /// Inserts or replaces the price of ([instrumentId], [date]) (design §8.3 upsert): a feed price replaces a cas price
  /// or an older feed price for the same date. [source] cas → ArgumentError('Feed prices cannot be cas.'); price ≤ 0 → ArgumentError.
  Future<void> upsertFeedPrice({
    required String instrumentId,
    required LocalDate date,
    required UnitPrice price,
    required PriceSource source,
  }) async {
    if (source == PriceSource.cas) {
      throw ArgumentError('Feed prices cannot be cas.');
    }
    if (price.micro <= 0) throw ArgumentError('Price must be positive.');
    // An unknown instrument fails through the foreign key.
    await database
        .into(database.prices)
        .insert(
          PricesCompanion.insert(
            instrumentId: instrumentId,
            date: date.toIso(),
            priceMicro: price.micro,
            source: source.wire,
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  /// Caches a CAS NAV when ([instrumentId], [date]) has no row; never replaces any row (design §9.6). True when inserted.
  Future<bool> insertCasPriceIfAbsent({
    required String instrumentId,
    required LocalDate date,
    required UnitPrice price,
  }) async {
    if (price.micro <= 0) throw ArgumentError('Price must be positive.');
    final existing =
        await (database.select(database.prices)..where(
              (t) =>
                  t.instrumentId.equals(instrumentId) &
                  t.date.equals(date.toIso()),
            ))
            .getSingleOrNull();
    if (existing != null) return false;
    // A plain insert: an unknown instrument fails through the foreign key.
    await database
        .into(database.prices)
        .insert(
          PricesCompanion.insert(
            instrumentId: instrumentId,
            date: date.toIso(),
            priceMicro: price.micro,
            source: PriceSource.cas.wire,
          ),
        );
    return true;
  }

  /// Deletes the row of ([instrumentId], [date]) only while its source is still cas (a feed price that replaced it stays).
  Future<void> deleteCasPrice(String instrumentId, LocalDate date) async {
    await (database.delete(database.prices)..where(
          (t) =>
              t.instrumentId.equals(instrumentId) &
              t.date.equals(date.toIso()) &
              t.source.equals(PriceSource.cas.wire),
        ))
        .go();
  }

  PricePoint _pointOf(StoredPriceRow row) => PricePoint(
    instrumentId: row.instrumentId,
    date: LocalDate.parse(row.date),
    price: UnitPrice(row.priceMicro),
  );
}
