import 'package:drift/drift.dart';

import 'app_database.dart';

// Investment tables (Phase E, D-055). Units, positions and totals are never
// stored: they are computed from `investment_txns`. Which valuation method
// needs which terms or transaction shapes is a restore rule (and later a
// repository rule) because it needs the instrument's method.

/// Grouping of instruments with a broad asset class. Shared reference data
/// (no `owner_id`, D-055 c); the defaults are seeded with stable ids.
@DataClassName('InstrumentCategoryRow')
class InstrumentCategories extends IdTable {
  TextColumn get name => text()();
  TextColumn get assetClass => text()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    "CHECK (asset_class IN ('equity','debt','hybrid','gold','realEstate','cash','other'))",
  ];
}

/// A fund, stock, deposit product or other investable thing. Shared reference
/// data (no `owner_id`, D-055 c). The ISIN check is a shape check only.
@DataClassName('InstrumentRow')
class Instruments extends IdTable {
  TextColumn get categoryId => text().references(InstrumentCategories, #id)();
  TextColumn get name => text()();
  TextColumn get isin => text().nullable()();
  TextColumn get amfiCode => text().nullable()();
  TextColumn get symbol => text().nullable()();
  TextColumn get valuationMethod => text()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    "CHECK (isin IS NULL OR (length(isin) = 12 AND isin GLOB '[A-Z][A-Z][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][0-9]'))",
    "CHECK (amfi_code IS NULL OR (length(amfi_code) BETWEEN 1 AND 10 AND amfi_code NOT GLOB '*[^0-9]*'))",
    'CHECK (symbol IS NULL OR (length(trim(symbol)) > 0 AND symbol = trim(symbol)))',
    "CHECK (valuation_method IN ('nav','price','manual','fd_accrual','principal'))",
  ];
}

/// One owner's position in one instrument under one folio / demat id /
/// deposit number (`account_ref`, `''` = none). The FD terms are all-or-none;
/// `maturity_date` is independent of them (D-055 c).
@DataClassName('HoldingRow')
class Holdings extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get instrumentId => text().references(Instruments, #id)();
  TextColumn get accountRef => text()();
  TextColumn get openedOn => text()();
  TextColumn get closedOn => text().nullable()();
  IntColumn get rateBp => integer().nullable()();
  TextColumn get maturityDate => text().nullable()();
  TextColumn get compounding => text().nullable()();
  TextColumn get payout => text().nullable()();
  @override
  List<String> get customConstraints => [
    'CHECK (account_ref = trim(account_ref))',
    'CHECK (length(account_ref) <= 40)',
    "CHECK (length(opened_on) = 10 AND opened_on GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(opened_on,1,4) BETWEEN '0001' AND '9999' AND date(opened_on, '+0 days') IS NOT NULL AND date(opened_on, '+0 days') = opened_on)",
    "CHECK (closed_on IS NULL OR (length(closed_on) = 10 AND closed_on GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(closed_on,1,4) BETWEEN '0001' AND '9999' AND date(closed_on, '+0 days') IS NOT NULL AND date(closed_on, '+0 days') = closed_on))",
    "CHECK (maturity_date IS NULL OR (length(maturity_date) = 10 AND maturity_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(maturity_date,1,4) BETWEEN '0001' AND '9999' AND date(maturity_date, '+0 days') IS NOT NULL AND date(maturity_date, '+0 days') = maturity_date))",
    'CHECK (closed_on IS NULL OR closed_on >= opened_on)',
    'CHECK (maturity_date IS NULL OR maturity_date > opened_on)',
    "CHECK (rate_bp IS NULL OR (typeof(rate_bp) = 'integer' AND rate_bp BETWEEN 1 AND 10000))",
    "CHECK (compounding IS NULL OR compounding IN ('quarterly','none'))",
    "CHECK (payout IS NULL OR payout IN ('cumulative','payout'))",
    'CHECK ((rate_bp IS NULL) = (compounding IS NULL) AND (rate_bp IS NULL) = (payout IS NULL))',
    'UNIQUE (owner_id, instrument_id, account_ref)',
  ];
}

/// One imported consolidated account statement. Undo keeps the row as
/// `undone`; only one committed batch per owner and file hash.
@DataClassName('CasBatchRow')
class CasBatches extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get fileHash => text()();
  TextColumn get casType => text()();
  TextColumn get periodStart => text()();
  TextColumn get periodEnd => text()();
  TextColumn get status => text()();
  TextColumn get evidenceJson => text().withDefault(const Constant('{}'))();
  TextColumn get createdAt => text()();
  TextColumn get undoneAt => text().nullable()();
  @override
  List<String> get customConstraints => [
    "CHECK (length(file_hash) = 64 AND file_hash NOT GLOB '*[^0-9a-f]*')",
    "CHECK (cas_type IN ('rta','depository'))",
    "CHECK (length(period_start) = 10 AND period_start GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(period_start,1,4) BETWEEN '0001' AND '9999' AND date(period_start, '+0 days') IS NOT NULL AND date(period_start, '+0 days') = period_start)",
    "CHECK (length(period_end) = 10 AND period_end GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(period_end,1,4) BETWEEN '0001' AND '9999' AND date(period_end, '+0 days') IS NOT NULL AND date(period_end, '+0 days') = period_end)",
    'CHECK (period_end >= period_start)',
    "CHECK (status IN ('committed','undone'))",
    "CHECK ((status = 'undone') = (undone_at IS NOT NULL))",
  ];
}

/// One investment transaction. Units and prices are micro integers; no
/// position, balance or total is stored (D-055 b). Neither the CAS batch nor
/// the ledger link has a delete action.
@DataClassName('InvestmentTxnRow')
class InvestmentTxns extends IdTable {
  TextColumn get holdingId => text().references(Holdings, #id)();
  TextColumn get date => text()();
  TextColumn get type => text()();
  IntColumn get unitsMicro => integer().nullable()();
  IntColumn get priceMicro => integer().nullable()();
  IntColumn get amountPaise => integer().nullable()();
  TextColumn get source => text()();
  TextColumn get casBatchId => text().nullable().references(CasBatches, #id)();
  TextColumn get ledgerEntryId =>
      text().nullable().references(LedgerEntries, #id)();
  TextColumn get evidenceJson => text().withDefault(const Constant('{}'))();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  @override
  List<String> get customConstraints => [
    "CHECK (length(date) = 10 AND date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(date,1,4) BETWEEN '0001' AND '9999' AND date(date, '+0 days') IS NOT NULL AND date(date, '+0 days') = date)",
    "CHECK (type IN ('buy','sip','sell','switch_in','switch_out','dividend_reinvest','dividend_payout','interest','maturity','charge','opening','adjust_add','adjust_remove'))",
    "CHECK (units_micro IS NULL OR (typeof(units_micro) = 'integer' AND units_micro > 0))",
    "CHECK (price_micro IS NULL OR (typeof(price_micro) = 'integer' AND price_micro > 0))",
    "CHECK (amount_paise IS NULL OR (typeof(amount_paise) = 'integer' AND amount_paise >= 0))",
    'CHECK (price_micro IS NULL OR units_micro IS NOT NULL)',
    "CHECK (source IN ('manual','cas'))",
    "CHECK ((source = 'cas') = (cas_batch_id IS NOT NULL))",
  ];
}

/// A manual valuation of a holding on a date (method `manual` only; restore
/// rule). One per holding and date.
@DataClassName('ValuationRow')
class Valuations extends IdTable {
  TextColumn get holdingId => text().references(Holdings, #id)();
  TextColumn get date => text()();
  IntColumn get valuePaise => integer()();
  TextColumn get note => text().withDefault(const Constant(''))();
  @override
  List<String> get customConstraints => [
    "CHECK (length(date) = 10 AND date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(date,1,4) BETWEEN '0001' AND '9999' AND date(date, '+0 days') IS NOT NULL AND date(date, '+0 days') = date)",
    "CHECK (typeof(value_paise) = 'integer' AND value_paise >= 0)",
    'UNIQUE (holding_id, date)',
  ];
}

/// Downloaded price cache: re-downloadable, so it is never backed up, a
/// restore empties it, and it is deleted with its instrument.
@DataClassName('StoredPriceRow')
class Prices extends Table {
  TextColumn get instrumentId =>
      text().references(Instruments, #id, onDelete: KeyAction.cascade)();
  TextColumn get date => text()();
  IntColumn get priceMicro => integer()();
  TextColumn get source => text()();
  @override
  Set<Column<Object>> get primaryKey => {instrumentId, date};
  @override
  List<String> get customConstraints => [
    "CHECK (length(date) = 10 AND date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(date,1,4) BETWEEN '0001' AND '9999' AND date(date, '+0 days') IS NOT NULL AND date(date, '+0 days') = date)",
    "CHECK (typeof(price_micro) = 'integer' AND price_micro > 0)",
    "CHECK (source IN ('amfi','bse','nse','cas'))",
  ];
}

/// Indexes of the investment tables, created in `onCreate` after `_indexes`.
/// `valuations` is served by its `UNIQUE (holding_id, date)` autoindex and
/// `prices` by its primary key.
const List<String> investmentIndexes = [
  'CREATE UNIQUE INDEX instrument_isin ON instruments (isin) WHERE isin IS NOT NULL',
  'CREATE UNIQUE INDEX instrument_amfi ON instruments (amfi_code) WHERE amfi_code IS NOT NULL',
  'CREATE INDEX instrument_category ON instruments (category_id)',
  'CREATE INDEX holding_instrument ON holdings (instrument_id)',
  "CREATE UNIQUE INDEX cas_live_hash ON cas_batches (owner_id, file_hash) WHERE status = 'committed'",
  'CREATE INDEX investment_txn_holding_date ON investment_txns (holding_id, date, id)',
  'CREATE INDEX investment_txn_ledger ON investment_txns (ledger_entry_id)',
  'CREATE INDEX investment_txn_cas ON investment_txns (cas_batch_id)',
];
