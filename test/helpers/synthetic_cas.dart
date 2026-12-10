import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/cas_batch_repository.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/data/investment_repository.dart';
import 'package:expense_manager/features/investments/data/price_repository.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/cas_plan.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/services/cas_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Synthetic CAS values (TASK-083). Invented folios, ISINs, names and
/// numbers only; never anything from a real statement.
///
/// Units and prices are micro values (1 unit = 1000000), amounts are paise.

/// Invented ISINs (valid shape, no real fund).
const String synIsin = 'INF000S01AB2';
const String synIsin2 = 'INF000S01CD4';
const String synIsin3 = 'INF000S01EF6';

/// Invented folios.
const String synFolio = '9990001234/00';
const String synFolio2 = '9990005678/11';

/// Invented scheme names.
const String synSchemeName = 'Synthetic Flexi Cap Fund - Direct Growth';
const String synSchemeName2 = 'Synthetic Liquid Fund - Direct Growth';

/// Invented raw row text.
const String synRawText = 'SYNTHETIC PURCHASE ROW 0001';

/// Default statement period.
const String synStart = '2026-04-01';
const String synEnd = '2026-09-30';

/// 1 unit / ₹1 in micro.
const int unit = 1000000;

LocalDate d(String iso) => LocalDate.parse(iso);

/// One parsed row. [units]/[price]/[balanceAfter] micro, [amount] paise.
ParsedCasTxn casRow(
  String date,
  InvestmentTxnType type, {
  int? units,
  int? price,
  int? amount,
  int? balanceAfter,
  int line = 10,
  String rawText = synRawText,
}) => ParsedCasTxn(
  date: d(date),
  type: type,
  units: units == null ? null : Units(units),
  price: price == null ? null : UnitPrice(price),
  amount: amount == null ? null : Money(amount),
  balanceAfter: balanceAfter == null ? null : Units(balanceAfter),
  sourceLine: line,
  rawText: rawText,
);

/// One parsed scheme. Units micro, [nav] micro, [valuation] paise.
ParsedCasScheme casScheme({
  String name = synSchemeName,
  String? isin = synIsin,
  int opening = 0,
  required int closing,
  List<ParsedCasTxn> txns = const [],
  String? navDate,
  int? nav,
  int? valuation,
  List<CasParseIssue> issues = const [],
}) => ParsedCasScheme(
  name: name,
  isin: isin,
  openingUnits: Units(opening),
  closingUnits: Units(closing),
  txns: txns,
  navDate: navDate == null ? null : d(navDate),
  nav: nav == null ? null : UnitPrice(nav),
  valuation: valuation == null ? null : Money(valuation),
  issues: issues,
);

/// One folio holding [schemes].
ParsedCasFolio casFolio(
  List<ParsedCasScheme> schemes, {
  String folio = synFolio,
}) => ParsedCasFolio(folio: folio, amc: 'Synthetic AMC', schemes: schemes);

/// A whole parsed CAS.
ParsedCas casFile(
  List<ParsedCasFolio> folios, {
  String start = synStart,
  String end = synEnd,
}) => ParsedCas(
  periodStart: d(start),
  periodEnd: d(end),
  folios: folios,
  parserVersion: 'synthetic-1',
);

/// A CAS with one folio and one scheme.
ParsedCas casOne(
  ParsedCasScheme scheme, {
  String folio = synFolio,
  String start = synStart,
  String end = synEnd,
}) => casFile(
  [
    casFolio([scheme], folio: folio),
  ],
  start: start,
  end: end,
);

/// A stored instrument.
Instrument storedInstrument({
  String id = 'i1',
  String? isin = synIsin,
  ValuationMethod method = ValuationMethod.nav,
  bool archived = false,
}) => Instrument(
  id: id,
  categoryId: 'c1',
  name: 'Synthetic stored fund',
  isin: isin,
  valuationMethod: method,
  archived: archived,
);

/// A stored holding.
Holding storedHolding({
  String id = 'h1',
  String instrumentId = 'i1',
  String accountRef = synFolio,
  String openedOn = '2020-01-01',
}) => Holding(
  id: id,
  instrumentId: instrumentId,
  accountRef: accountRef,
  openedOn: d(openedOn),
);

/// A stored transaction; `cas` rows get batch `b1`.
InvestmentTxn storedTxn(
  String id,
  String date,
  InvestmentTxnType type, {
  int? units,
  int? price,
  int? amount,
  TxnSource source = TxnSource.manual,
  String holdingId = 'h1',
}) => InvestmentTxn(
  id: id,
  holdingId: holdingId,
  date: d(date),
  type: type,
  units: units == null ? null : Units(units),
  price: price == null ? null : UnitPrice(price),
  amount: amount == null ? null : Money(amount),
  source: source,
  casBatchId: source == TxnSource.cas ? 'b1' : null,
);

/// A stored holding with its records.
CasHoldingRecords storedRecords(
  Holding holding, {
  List<InvestmentTxn> txns = const [],
  List<Valuation> valuations = const [],
}) => CasHoldingRecords(holding: holding, txns: txns, valuations: valuations);

/// Nothing stored.
const CasStoredState emptyStored = CasStoredState(
  instruments: [],
  holdings: [],
  committedCasPeriodEnds: {},
);

// ---------------------------------------------------------------- TASK-084

/// A synthetic file hash: 64 lower-case hex characters made from [n].
String synHash(int n) => n.toRadixString(16).padLeft(64, '0');

/// One file SIP row of 1 unit at ₹50.00 (₹50.00 amount), price printed.
ParsedCasTxn casSip(
  String date, {
  int line = 10,
  String rawText = synRawText,
}) => casRow(
  date,
  InvestmentTxnType.sip,
  units: unit,
  price: 50 * unit,
  amount: 5000,
  line: line,
  rawText: rawText,
);

/// An in-memory database with the default categories, a fixed clock,
/// sequential ids, the three repositories and the CAS import service.
final class CasServiceFixture {
  CasServiceFixture._(
    this.db,
    this.clock,
    this.ids,
    this.investments,
    this.prices,
    this.batches,
    this.service,
  );

  /// Opens the database (closed on tear-down) and seeds the categories.
  static Future<CasServiceFixture> create() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedInstrumentCategories(db);
    final clock = FixedClock(DateTime.utc(2026, 11, 20, 10));
    final ids = SequentialIdGenerator(prefix: 'cas');
    final investments = InvestmentRepository(
      database: db,
      clock: clock,
      ids: ids,
    );
    final prices = PriceRepository(db);
    final batches = CasBatchRepository(database: db, clock: clock, ids: ids);
    return CasServiceFixture._(
      db,
      clock,
      ids,
      investments,
      prices,
      batches,
      CasImportService(
        investments: investments,
        prices: prices,
        batches: batches,
      ),
    );
  }

  final AppDatabase db;
  final FixedClock clock;
  final SequentialIdGenerator ids;
  final InvestmentRepository investments;
  final PriceRepository prices;
  final CasBatchRepository batches;
  final CasImportService service;

  /// Reviews [cas] with [synHash] of [hash] and commits it; new ISINs go to equity_mf.
  Future<CasCommitResult> import(ParsedCas cas, {int hash = 1}) async {
    final review = await service.review(cas, fileHash: synHash(hash));
    return service.commit(
      review,
      categoryIdByIsin: {
        for (final isin in review.plan.newInstrumentIsins) isin: 'equity_mf',
      },
    );
  }

  /// Full, ordered rows of the CAS-related tables.
  Future<Map<String, List<Map<String, Object?>>>> dump() async {
    const orderBy = {
      'instruments': 'id',
      'holdings': 'id',
      'investment_txns': 'id',
      'valuations': 'id',
      'prices': 'instrument_id, date',
      'cas_batches': 'id',
    };
    return {
      for (final e in orderBy.entries)
        e.key: [
          for (final r
              in await db
                  .customSelect('SELECT * FROM "${e.key}" ORDER BY ${e.value}')
                  .get())
            r.data,
        ],
    };
  }

  /// [dump] without cas_batches (undo keeps the batch row as `undone`).
  Future<Map<String, List<Map<String, Object?>>>> dumpRecords() async =>
      (await dump())..remove('cas_batches');
}
