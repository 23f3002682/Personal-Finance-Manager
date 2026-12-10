import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import '../../personal/data/change_log_writer.dart';
import '../../personal/domain/models.dart'
    show AccountType, EntryDirection, TransactionKind;
import '../domain/holding_rules.dart';
import '../domain/investment_codes.dart';
import '../domain/investment_errors.dart';
import '../domain/ledger_links.dart';
import '../domain/models.dart';
import 'investment_row_mapping.dart';

part 'investment_repository_holdings.dart';
part 'investment_repository_links.dart';
part 'investment_repository_records.dart';

InvestmentException _refuse(InvestmentProblem problem) =>
    InvestmentException(problem);

/// Persistence boundary for investments of the default profile (D-055).
/// Only writer of instrument_categories, instruments, holdings, valuations and
/// **manual** investment_txns; `CasBatchRepository` writes `cas` rows and
/// cas_batches. Also the only writer of `investment_txns.ledger_entry_id`
/// links (design §10, [ledgerLinkProblem]); `CasBatchRepository` only clears
/// them on undo. Errors are [InvestmentException] codes; texts never carry data.
final class InvestmentRepository {
  /// Creates a repository over [database].
  InvestmentRepository({
    required this.database,
    required this.clock,
    required this.ids,
  });

  final AppDatabase database;
  final Clock clock;
  final IdGenerator ids;

  String _now() => clock.nowUtc().toIso8601String();

  // ---------------------------------------------------------------- categories

  /// Categories by name (case-insensitive), then name, then id.
  Future<List<InstrumentCategory>> categories({
    bool includeArchived = true,
  }) async {
    final rows =
        await (database.select(database.instrumentCategories)
              ..where(
                (t) => includeArchived
                    ? const Constant(true)
                    : t.archived.equals(false),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name.collate(Collate.noCase)),
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(categoryFromRow).toList();
  }

  /// The category with [id], or null.
  Future<InstrumentCategory?> category(String id) async {
    final row = await _categoryRow(id);
    return row == null ? null : categoryFromRow(row);
  }

  /// Creates an unarchived category.
  Future<InstrumentCategory> createCategory({
    required String name,
    required AssetClass assetClass,
  }) => database.transaction(() async {
    final category = InstrumentCategory(
      id: ids.newId(),
      name: name,
      assetClass: assetClass,
    );
    await database
        .into(database.instrumentCategories)
        .insert(
          InstrumentCategoriesCompanion.insert(
            id: category.id,
            name: category.name,
            assetClass: category.assetClass.wire,
          ),
        );
    return category;
  });

  /// Replaces name, asset class and archived flag of an existing category.
  Future<InstrumentCategory> updateCategory(InstrumentCategory category) =>
      database.transaction(() async {
        if (await _categoryRow(category.id) == null) {
          throw _refuse(InvestmentProblem.notFound);
        }
        await (database.update(
          database.instrumentCategories,
        )..where((t) => t.id.equals(category.id))).write(
          InstrumentCategoriesCompanion(
            name: Value(category.name),
            assetClass: Value(category.assetClass.wire),
            archived: Value(category.archived),
          ),
        );
        return category;
      });

  Future<InstrumentCategoryRow?> _categoryRow(String id) => (database.select(
    database.instrumentCategories,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  // --------------------------------------------------------------- instruments

  /// Instruments by name (case-insensitive), then name, then id.
  Future<List<Instrument>> instruments({
    bool includeArchived = true,
    String? categoryId,
  }) async {
    final rows =
        await (database.select(database.instruments)
              ..where(
                (t) =>
                    (includeArchived
                        ? const Constant(true)
                        : t.archived.equals(false)) &
                    (categoryId == null
                        ? const Constant(true)
                        : t.categoryId.equals(categoryId)),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name.collate(Collate.noCase)),
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(instrumentFromRow).toList();
  }

  /// The instrument with [id], or null.
  Future<Instrument?> instrument(String id) async {
    final row = await _instrumentRow(id);
    return row == null ? null : instrumentFromRow(row);
  }

  /// Creates an unarchived instrument in an existing, unarchived category.
  Future<Instrument> createInstrument({
    required String categoryId,
    required String name,
    String? isin,
    String? amfiCode,
    String? symbol,
    required ValuationMethod valuationMethod,
  }) => database.transaction(() async {
    final instrument = Instrument(
      id: ids.newId(),
      categoryId: categoryId,
      name: name,
      isin: isin,
      amfiCode: amfiCode,
      symbol: symbol,
      valuationMethod: valuationMethod,
    );
    await _requireUsableCategory(this, categoryId);
    await _requireUniqueCodes(this, instrument);
    await database
        .into(database.instruments)
        .insert(
          InstrumentsCompanion.insert(
            id: instrument.id,
            categoryId: instrument.categoryId,
            name: instrument.name,
            isin: Value(instrument.isin),
            amfiCode: Value(instrument.amfiCode),
            symbol: Value(instrument.symbol),
            valuationMethod: instrument.valuationMethod.wire,
          ),
        );
    return instrument;
  });

  /// Replaces every editable field of an existing instrument.
  Future<Instrument> updateInstrument(Instrument instrument) =>
      database.transaction(() async {
        final stored = await _instrumentRow(instrument.id);
        if (stored == null) throw _refuse(InvestmentProblem.notFound);
        if (stored.categoryId != instrument.categoryId) {
          await _requireUsableCategory(this, instrument.categoryId);
        }
        await _requireUniqueCodes(this, instrument);
        if (stored.valuationMethod != instrument.valuationMethod.wire &&
            await _instrumentHasHolding(database, instrument.id)) {
          throw _refuse(InvestmentProblem.instrumentInUse);
        }
        await (database.update(
          database.instruments,
        )..where((t) => t.id.equals(instrument.id))).write(
          InstrumentsCompanion(
            categoryId: Value(instrument.categoryId),
            name: Value(instrument.name),
            isin: Value(instrument.isin),
            amfiCode: Value(instrument.amfiCode),
            symbol: Value(instrument.symbol),
            valuationMethod: Value(instrument.valuationMethod.wire),
            archived: Value(instrument.archived),
          ),
        );
        return instrument;
      });

  /// Deletes an instrument no holding uses; its cached prices go with it.
  Future<void> deleteInstrument(String id) => database.transaction(() async {
    if (await _instrumentRow(id) == null) {
      throw _refuse(InvestmentProblem.notFound);
    }
    if (await _instrumentHasHolding(database, id)) {
      throw _refuse(InvestmentProblem.instrumentInUse);
    }
    await (database.delete(
      database.instruments,
    )..where((t) => t.id.equals(id))).go();
  });

  /// True when a holding of any profile uses the instrument (instruments are shared reference data, D-055 c).
  Future<bool> instrumentHasAnyHolding(String instrumentId) =>
      _instrumentHasHolding(database, instrumentId);

  /// Sets the AMFI code of an instrument that has none ("first sight of an ISIN", design §8.3).
  /// False (no change) when the instrument already has a code or another instrument uses [amfiCode].
  Future<bool> fillAmfiCode(String instrumentId, String amfiCode) =>
      database.transaction(() => _fillAmfiCode(this, instrumentId, amfiCode));

  Future<InstrumentRow?> _instrumentRow(String id) => (database.select(
    database.instruments,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  // ------------------------------------------------------------------ holdings

  /// Default-profile holdings by opened date, then id.
  Future<List<Holding>> holdings({
    String? instrumentId,
    bool includeClosed = true,
  }) async {
    final rows =
        await (database.select(database.holdings)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    (instrumentId == null
                        ? const Constant(true)
                        : t.instrumentId.equals(instrumentId)) &
                    (includeClosed
                        ? const Constant(true)
                        : t.closedOn.isNull()),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.openedOn),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(holdingFromRow).toList();
  }

  /// The default-profile holding with [id], or null.
  Future<Holding?> holding(String id) async {
    final row = await _holdingRow(id);
    return row == null ? null : holdingFromRow(row);
  }

  /// Opens a holding on an existing, unarchived instrument.
  Future<Holding> createHolding({
    required String instrumentId,
    String accountRef = '',
    required LocalDate openedOn,
    LocalDate? closedOn,
    int? rateBp,
    Compounding? compounding,
    FdPayout? payout,
    LocalDate? maturityDate,
  }) => database.transaction(
    () => _createHolding(
      this,
      instrumentId: instrumentId,
      accountRef: accountRef,
      openedOn: openedOn,
      closedOn: closedOn,
      rateBp: rateBp,
      compounding: compounding,
      payout: payout,
      maturityDate: maturityDate,
    ),
  );

  /// Replaces every editable field of an existing holding; audited.
  Future<Holding> updateHolding(Holding holding) =>
      database.transaction(() => _updateHolding(this, holding));

  /// Deletes a holding without transactions or valuations; audited.
  Future<void> deleteHolding(String id) =>
      database.transaction(() => _deleteHolding(this, id));

  Future<HoldingRow?> _holdingRow(String id) =>
      (database.select(
            database.holdings,
          )..where((t) => t.id.equals(id) & t.ownerId.equals(defaultProfileId)))
          .getSingleOrNull();

  Future<HoldingRow> _requireHoldingRow(String id) async {
    final row = await _holdingRow(id);
    if (row == null) throw _refuse(InvestmentProblem.notFound);
    return row;
  }

  // ------------------------------------------------------------- transactions

  /// A holding's transactions by date, then id; only those on or before
  /// [onOrBefore] when given (the boundary day is included).
  Future<List<InvestmentTxn>> transactions(
    String holdingId, {
    LocalDate? onOrBefore,
  }) => _txnsOf(database, holdingId, onOrBefore: onOrBefore);

  /// Adds a manual transaction after validating the holding's full record set.
  Future<InvestmentTxn> addTransaction({
    required String holdingId,
    required LocalDate date,
    required InvestmentTxnType type,
    Units? units,
    UnitPrice? price,
    Money? amount,
    String note = '',
  }) => database.transaction(
    () => _addTransaction(
      this,
      holdingId: holdingId,
      date: date,
      type: type,
      units: units,
      price: price,
      amount: amount,
      note: note,
    ),
  );

  /// Replaces the editable fields of a manual transaction; audited.
  Future<InvestmentTxn> updateTransaction(InvestmentTxn txn) =>
      database.transaction(() => _updateTransaction(this, txn));

  /// Deletes a manual transaction if the rest of the set stays valid; audited.
  Future<void> deleteTransaction(String id) =>
      database.transaction(() => _deleteTransaction(this, id));

  // --------------------------------------------------------------- valuations

  /// A holding's valuations by date, then id.
  Future<List<Valuation>> valuations(String holdingId) =>
      _valuationsOf(database, holdingId);

  /// Adds a manual valuation after validating the holding's full record set.
  Future<Valuation> addValuation({
    required String holdingId,
    required LocalDate date,
    required Money value,
    String note = '',
  }) => database.transaction(
    () => _addValuation(
      this,
      holdingId: holdingId,
      date: date,
      value: value,
      note: note,
    ),
  );

  /// Replaces date, value and note of a valuation; audited.
  Future<Valuation> updateValuation(Valuation valuation) =>
      database.transaction(() => _updateValuation(this, valuation));

  /// Deletes a valuation; audited.
  Future<void> deleteValuation(String id) =>
      database.transaction(() => _deleteValuation(this, id));

  // -------------------------------------------------------------- ledger links

  /// Links [txnIds] to ledger entry [entryId] after checking the link rule on the whole group; audited per transaction.
  Future<void> linkLedgerEntry(String entryId, List<String> txnIds) =>
      database.transaction(() => _linkLedgerEntry(this, entryId, txnIds));

  /// Removes every link to [entryId]; the entry itself is not changed. Audited per transaction.
  Future<void> unlinkLedgerEntry(String entryId) =>
      database.transaction(() => _unlinkLedgerEntry(this, entryId));

  /// The transactions linked to [entryId], by date then id (empty when none).
  Future<List<InvestmentTxn>> linkedTransactions(String entryId) =>
      _linkedTransactions(database, entryId);
}
