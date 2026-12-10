import 'package:drift/drift.dart';

import 'ai_tables.dart';
import 'investment_tables.dart';

part 'app_database.g.dart';

/// Development schema. A retained database always requires a tested migration.
abstract class IdTable extends Table {
  TextColumn get id => text()();
  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// The single local profile until family profiles exist (D-012).
const defaultProfileId = 'default';

@DataClassName('ProfileRow')
class Profiles extends IdTable {
  TextColumn get name => text()();
  @override
  List<String> get customConstraints => ['CHECK (length(trim(name)) > 0)'];
}

@DataClassName('AccountRow')
class Accounts extends IdTable {
  TextColumn get name => text()();
  TextColumn get type => text()();
  IntColumn get openingPaise => integer().withDefault(const Constant(0))();
  TextColumn get openingDate => text()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get numberLast4 => text().nullable()();
  TextColumn get tracking => text().withDefault(const Constant('manual'))();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    "CHECK (type IN ('bank','cash','wallet','creditCard','loan'))",
    "CHECK (typeof(opening_paise) = 'integer')",
    "CHECK (length(opening_date) = 10 AND opening_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(opening_date,1,4) BETWEEN '0001' AND '9999' AND date(opening_date, '+0 days') IS NOT NULL AND date(opening_date, '+0 days') = opening_date)",
    "CHECK (number_last4 IS NULL OR (length(number_last4) = 4 AND number_last4 GLOB '[0-9][0-9][0-9][0-9]'))",
    "CHECK (tracking IN ('statement','manual'))",
  ];
}

@DataClassName('CategoryRow')
class Categories extends IdTable {
  TextColumn get name => text()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get type => text().withDefault(const Constant('expense'))();
  TextColumn get parentId => text().nullable().references(Categories, #id)();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    "CHECK (type IN ('expense','income'))",
    'CHECK (parent_id IS NULL OR parent_id != id)',
  ];
}

@DataClassName('BankProfileRow')
class BankProfiles extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get name => text()();
  TextColumn get institution => text().withDefault(const Constant(''))();
  TextColumn get statementType => text()();
  TextColumn get sourceFormat => text()();
  TextColumn get configJson => text().withDefault(const Constant('{}'))();
  TextColumn get signature => text().withDefault(const Constant(''))();
  TextColumn get origin => text().withDefault(const Constant('manual'))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    'UNIQUE (owner_id, name)',
    "CHECK (statement_type IN ('bank','creditCard'))",
    "CHECK (source_format IN ('csv','xlsx','pdf'))",
    "CHECK (origin IN ('manual','ai'))",
  ];
}

class ImportBatches extends IdTable {
  TextColumn get accountId => text().references(Accounts, #id)();
  TextColumn get fileHash => text()();
  TextColumn get parserId => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('staged'))();
  TextColumn get periodStart => text().nullable()();
  TextColumn get periodEnd => text().nullable()();
  TextColumn get evidenceJson => text().withDefault(const Constant('{}'))();
  TextColumn get createdAt => text()();
  TextColumn get profileId => text().nullable().references(BankProfiles, #id)();
  TextColumn get sourceName => text().withDefault(const Constant(''))();
  TextColumn get statementType => text().withDefault(const Constant('bank'))();
  IntColumn get openingPaise => integer().nullable()();
  IntColumn get closingPaise => integer().nullable()();
  TextColumn get reconcileStatus =>
      text().withDefault(const Constant('pending'))();
  TextColumn get committedAt => text().nullable()();
  TextColumn get undoneAt => text().nullable()();
  @override
  List<String> get customConstraints => [
    "CHECK (statement_type IN ('bank','creditCard'))",
    "CHECK (opening_paise IS NULL OR typeof(opening_paise) = 'integer')",
    "CHECK (closing_paise IS NULL OR typeof(closing_paise) = 'integer')",
    "CHECK (reconcile_status IN ('pending','reconciled','acceptedIncomplete'))",
    "CHECK (status IN ('staged','committed','undone'))",
    "CHECK (status != 'staged' OR (committed_at IS NULL AND undone_at IS NULL AND reconcile_status = 'pending'))",
    "CHECK (status != 'committed' OR (committed_at IS NOT NULL AND undone_at IS NULL AND reconcile_status != 'pending'))",
    "CHECK (status != 'undone' OR (committed_at IS NOT NULL AND undone_at IS NOT NULL))",
  ];
}

class MovementLinks extends IdTable {
  TextColumn get kind => text()();
  @override
  List<String> get customConstraints => [
    "CHECK (kind IN ('transfer','cardPayment'))",
  ];
}

/// Deterministic classification rules (Phase D, D-048). The JSON columns hold
/// the versioned objects of `rule_codec.dart`; `condition_key` is the
/// normalised condition set, so one rule exists per condition set and source.
@DataClassName('RuleRow')
class Rules extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get name => text()();
  TextColumn get source => text()();
  IntColumn get priority => integer().withDefault(const Constant(0))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  TextColumn get conditionsJson => text()();
  TextColumn get actionsJson => text()();
  TextColumn get conditionKey => text()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    "CHECK (source IN ('manual','learned','builtin'))",
    'CHECK (priority BETWEEN -1000 AND 1000)',
    'CHECK (length(condition_key) > 0)',
    'UNIQUE (owner_id, source, condition_key)',
    // GLOB, not LIKE: LIKE ignores case and the restore rule does not.
    "CHECK ((source = 'builtin') = (id GLOB 'builtin.*'))",
  ];
}

/// Where income comes from (D-03). Sources are archived, never deleted while
/// an entry uses them (no delete action on the ledger FK).
@DataClassName('IncomeSourceRow')
class IncomeSources extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get name => text()();
  TextColumn get type => text()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    "CHECK (type IN ('salary','bonus','interest','dividend','rent','freelance','business','other'))",
    'UNIQUE (owner_id, name)',
  ];
}

/// User labels on ledger entries (D-040). Names are stored normalised
/// (`normalizeTagName`) and unique per owner ignoring ASCII case.
@DataClassName('TagRow')
class Tags extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get name => text()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  @override
  List<String> get customConstraints => [
    'CHECK (length(trim(name)) > 0)',
    'CHECK (name = trim(name))',
    'CHECK (length(name) <= 40)',
    'UNIQUE (owner_id, name COLLATE NOCASE)',
  ];
}

@DataClassName('LedgerRow')
class LedgerEntries extends IdTable {
  TextColumn get accountId => text().references(Accounts, #id)();
  TextColumn get date => text()();
  IntColumn get amountPaise => integer()();
  TextColumn get direction => text()();
  TextColumn get kind => text()();
  TextColumn get categoryId => text().nullable().references(Categories, #id)();
  TextColumn get linkGroupId =>
      text().nullable().references(MovementLinks, #id)();
  TextColumn get originalTransactionId =>
      text().nullable().references(LedgerEntries, #id)();
  TextColumn get importBatchId =>
      text().nullable().references(ImportBatches, #id)();
  TextColumn get narration => text().withDefault(const Constant(''))();
  TextColumn get source => text().withDefault(const Constant('manual'))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get merchant => text().nullable()();
  TextColumn get note => text().withDefault(const Constant(''))();
  BoolColumn get reviewed => boolean().withDefault(const Constant(false))();
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  // Deleting a rule keeps the classification and drops only the provenance.
  TextColumn get ruleId =>
      text().nullable().references(Rules, #id, onDelete: KeyAction.setNull)();
  TextColumn get incomeSourceId =>
      text().nullable().references(IncomeSources, #id)();
  @override
  List<String> get customConstraints => [
    "CHECK (typeof(amount_paise) = 'integer' AND amount_paise > 0)",
    "CHECK (length(date) = 10 AND date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND substr(date,1,4) BETWEEN '0001' AND '9999' AND date(date, '+0 days') IS NOT NULL AND date(date, '+0 days') = date)",
    "CHECK (direction IN ('debit','credit'))",
    "CHECK (kind IN ('expense','income','transfer','cardPayment','refund','reimbursement','adjustment','investment','unclassified'))",
    "CHECK (kind != 'investment' OR category_id IS NULL)",
    'CHECK (merchant IS NULL OR length(trim(merchant)) > 0)',
    "CHECK (kind != 'expense' OR direction = 'debit')",
    "CHECK (kind NOT IN ('income','refund','reimbursement') OR direction = 'credit')",
    "CHECK ((kind IN ('transfer','cardPayment')) = (link_group_id IS NOT NULL))",
    'CHECK (original_transaction_id IS NULL OR original_transaction_id != id)',
    "CHECK (source IN ('manual','import','derived'))",
    "CHECK ((source = 'manual') = (import_batch_id IS NULL))",
    "CHECK (income_source_id IS NULL OR kind = 'income')",
    "CHECK (rule_id IS NULL OR source = 'import')",
  ];
}

class ImportRows extends IdTable {
  TextColumn get batchId =>
      text().references(ImportBatches, #id, onDelete: KeyAction.cascade)();
  IntColumn get ordinal => integer()();
  TextColumn get evidenceJson => text()();
  TextColumn get decisionJson => text().withDefault(const Constant('{}'))();
  TextColumn get issuesJson => text().withDefault(const Constant('[]'))();
  TextColumn get ledgerEntryId =>
      text().nullable().references(LedgerEntries, #id)();
  @ReferenceName('matchedImportRows')
  TextColumn get matchedEntryId =>
      text().nullable().references(LedgerEntries, #id)();
  @override
  List<String> get customConstraints => [
    'UNIQUE (batch_id, ordinal)',
    'CHECK (ordinal >= 0)',
    'CHECK (ledger_entry_id IS NULL OR matched_entry_id IS NULL)',
  ];
}

/// Recurring payments and receipts (Phase D, D-048). The row has no amount:
/// amounts live only in [ScheduleChanges]. Months are `YYYY-MM` text.
@DataClassName('RecurringScheduleRow')
class RecurringSchedules extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get type => text()();
  TextColumn get name => text()();
  IntColumn get dayOfMonth => integer()();
  TextColumn get accountId => text().references(Accounts, #id)();
  @ReferenceName('counterSchedules')
  TextColumn get counterAccountId =>
      text().nullable().references(Accounts, #id)();
  TextColumn get categoryId => text().nullable().references(Categories, #id)();
  TextColumn get incomeSourceId =>
      text().nullable().references(IncomeSources, #id)();
  // A link-suggestion hint, not money data: deleting the holding clears it.
  TextColumn get holdingId => text().nullable().references(
    Holdings,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get matchKey => text().nullable()();
  IntColumn get amountToleranceBp => integer().withDefault(const Constant(0))();
  TextColumn get startMonth => text()();
  TextColumn get endMonth => text().nullable()();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  @override
  List<String> get customConstraints => [
    "CHECK (type IN ('sip','salary','income','emi','rent','insurance','subscription','other'))",
    'CHECK (length(trim(name)) > 0)',
    'CHECK (day_of_month BETWEEN 1 AND 31)',
    'CHECK (match_key IS NULL OR length(trim(match_key)) > 0)',
    'CHECK (amount_tolerance_bp BETWEEN 0 AND 10000)',
    // GLOB, not LIKE: digits only, case-sensitive.
    "CHECK (length(start_month) = 7 AND start_month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(start_month, 6, 2) BETWEEN '01' AND '12')",
    "CHECK (end_month IS NULL OR (length(end_month) = 7 AND end_month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(end_month, 6, 2) BETWEEN '01' AND '12'))",
    'CHECK (end_month IS NULL OR end_month >= start_month)',
    "CHECK (type NOT IN ('salary','income') OR match_key IS NOT NULL)",
    "CHECK ((type = 'emi') = (counter_account_id IS NOT NULL))",
    'CHECK (counter_account_id IS NULL OR counter_account_id != account_id)',
    "CHECK (income_source_id IS NULL OR type IN ('salary','income'))",
    "CHECK (holding_id IS NULL OR type = 'sip')",
  ];
}

/// Amount history of a schedule: the amount from `effective_month` onward.
/// The amounts are part of the schedule, so they are deleted with it.
@DataClassName('ScheduleChangeRow')
class ScheduleChanges extends Table {
  TextColumn get scheduleId =>
      text().references(RecurringSchedules, #id, onDelete: KeyAction.cascade)();
  TextColumn get effectiveMonth => text()();
  IntColumn get amountPaise => integer()();
  @override
  Set<Column<Object>> get primaryKey => {scheduleId, effectiveMonth};
  @override
  List<String> get customConstraints => [
    "CHECK (length(effective_month) = 7 AND effective_month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(effective_month, 6, 2) BETWEEN '01' AND '12')",
    "CHECK (typeof(amount_paise) = 'integer' AND amount_paise > 0)",
  ];
}

/// Outcome of one schedule-month: matched to a ledger entry, or skipped.
/// Pending expectations are computed, not stored (D-048). Neither FK has a
/// delete action: a schedule with outcomes is deactivated, not deleted, and a
/// matched entry must be unmatched before it can be deleted.
@DataClassName('ExpectedEntryRow')
class ExpectedEntries extends IdTable {
  TextColumn get scheduleId => text().references(RecurringSchedules, #id)();
  TextColumn get month => text()();
  TextColumn get status => text()();
  TextColumn get ledgerEntryId =>
      text().nullable().references(LedgerEntries, #id)();
  TextColumn get createdAt => text()();
  @override
  List<String> get customConstraints => [
    'UNIQUE (schedule_id, month)',
    "CHECK (length(month) = 7 AND month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(month, 6, 2) BETWEEN '01' AND '12')",
    "CHECK (status IN ('matched','skipped'))",
    "CHECK ((status = 'matched') = (ledger_entry_id IS NOT NULL))",
  ];
}

/// Which ledger entries carry which tags (D-040). Deleting an entry or a tag
/// removes its links; the owner is the entry's and the tag's.
@DataClassName('EntryTagRow')
class EntryTags extends Table {
  TextColumn get entryId =>
      text().references(LedgerEntries, #id, onDelete: KeyAction.cascade)();
  TextColumn get tagId =>
      text().references(Tags, #id, onDelete: KeyAction.cascade)();
  @override
  Set<Column<Object>> get primaryKey => {entryId, tagId};
}

/// Planned monthly amount per top-level expense category, copied into
/// [Budgets] by `ensureMonth` (D-013, D-065).
@DataClassName('BudgetTemplateRow')
class BudgetTemplates extends Table {
  TextColumn get categoryId => text().references(Categories, #id)();
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  IntColumn get amountPaise => integer()();
  @override
  Set<Column<Object>> get primaryKey => {categoryId};
  @override
  List<String> get customConstraints => [
    "CHECK (typeof(amount_paise) = 'integer' AND amount_paise >= 0)",
  ];
}

/// One month's planned amount per top-level expense category (D-065).
@DataClassName('BudgetRow')
class Budgets extends Table {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get month => text()();
  TextColumn get categoryId => text().references(Categories, #id)();
  IntColumn get plannedPaise => integer()();
  @override
  Set<Column<Object>> get primaryKey => {ownerId, month, categoryId};
  @override
  List<String> get customConstraints => [
    "CHECK (length(month) = 7 AND month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(month, 1, 4) BETWEEN '0001' AND '9999' AND substr(month, 6, 2) BETWEEN '01' AND '12')",
    "CHECK (typeof(planned_paise) = 'integer' AND planned_paise >= 0)",
  ];
}

/// A closed month: a rebuildable copy of its month-end balance sheet (D-061 (5), D-068 a).
@DataClassName('NetWorthSnapshotRow')
class NetWorthSnapshots extends Table {
  @override
  String get tableName => 'networth_snapshots';
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get month => text()();
  TextColumn get totalsJson => text()();
  TextColumn get closedAt => text()();
  @override
  Set<Column<Object>> get primaryKey => {ownerId, month};
  @override
  List<String> get customConstraints => [
    // Same text as the Budgets month CHECK.
    "CHECK (length(month) = 7 AND month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(month, 1, 4) BETWEEN '0001' AND '9999' AND substr(month, 6, 2) BETWEEN '01' AND '12')",
    'CHECK (json_valid(totals_json))',
    'CHECK (length(closed_at) > 0)',
  ];
}

class Attachments extends IdTable {
  TextColumn get fileId => text().unique()();
  TextColumn get sha256 => text().unique()();
  TextColumn get displayName => text()();
  TextColumn get mediaType => text()();
  IntColumn get sizeBytes => integer()();
  TextColumn get createdAt => text()();
  @override
  List<String> get customConstraints => ['CHECK (size_bytes >= 0)'];
}

class AttachmentLinks extends IdTable {
  TextColumn get attachmentId => text().references(Attachments, #id)();
  TextColumn get ledgerEntryId =>
      text().references(LedgerEntries, #id, onDelete: KeyAction.cascade)();
  @override
  List<String> get customConstraints => [
    'UNIQUE (attachment_id, ledger_entry_id)',
  ];
}

class ChangeLogs extends IdTable {
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();
  TextColumn get action => text()();
  TextColumn get previousJson => text()();
  TextColumn get createdAt => text()();
}

class AppSettings extends Table {
  TextColumn get key => text()();
  TextColumn get valueJson => text()();
  @override
  Set<Column<Object>> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Profiles,
    Accounts,
    Categories,
    BankProfiles,
    MovementLinks,
    Rules,
    IncomeSources,
    Tags,
    LedgerEntries,
    ImportBatches,
    ImportRows,
    RecurringSchedules,
    ScheduleChanges,
    ExpectedEntries,
    EntryTags,
    BudgetTemplates,
    Budgets,
    NetWorthSnapshots,
    InstrumentCategories,
    Instruments,
    Holdings,
    CasBatches,
    InvestmentTxns,
    Valuations,
    Prices,
    Attachments,
    AttachmentLinks,
    ChangeLogs,
    AppSettings,
    AiInsights,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);
  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        "INSERT INTO profiles (id, name) VALUES ('$defaultProfileId', 'Me')",
      );
      for (final sql in [..._indexes, ...investmentIndexes]) {
        await customStatement(sql);
      }
    },
    onUpgrade: (m, from, to) async {
      throw StateError('No tested migration is available. Data was not reset.');
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      final row = await customSelect('PRAGMA foreign_keys').getSingle();
      if (row.read<int>('foreign_keys') != 1) {
        throw StateError('Foreign-key enforcement is unavailable.');
      }
    },
  );
}

const _indexes = [
  'CREATE INDEX ledger_account_date ON ledger_entries (account_id, date, id)',
  'CREATE INDEX ledger_category_date ON ledger_entries (category_id, date)',
  'CREATE INDEX ledger_date ON ledger_entries (date, id)',
  'CREATE INDEX ledger_import ON ledger_entries (import_batch_id)',
  'CREATE INDEX ledger_link ON ledger_entries (link_group_id)',
  'CREATE INDEX ledger_original ON ledger_entries (original_transaction_id)',
  'CREATE INDEX ledger_rule ON ledger_entries (rule_id)',
  'CREATE INDEX ledger_income_source ON ledger_entries (income_source_id, date)',
  'CREATE INDEX category_parent ON categories (parent_id)',
  'CREATE INDEX bank_profile_signature ON bank_profiles (owner_id, signature)',
  'CREATE INDEX import_hash ON import_batches (file_hash)',
  "CREATE UNIQUE INDEX import_live_hash ON import_batches (account_id, file_hash) WHERE status IN ('staged','committed')",
  "CREATE UNIQUE INDEX import_one_staged ON import_batches (account_id) WHERE status = 'staged'",
  'CREATE INDEX import_period ON import_batches (account_id, period_start, period_end)',
  'CREATE INDEX import_row_entry ON import_rows (ledger_entry_id)',
  'CREATE INDEX import_row_matched ON import_rows (matched_entry_id)',
  'CREATE INDEX changes_entity ON change_logs (entity_type, entity_id)',
  // One ledger entry serves at most one schedule-month.
  'CREATE UNIQUE INDEX expected_one_per_entry ON expected_entries (ledger_entry_id) WHERE ledger_entry_id IS NOT NULL',
  'CREATE INDEX schedule_account ON recurring_schedules (account_id)',
  'CREATE INDEX schedule_holding ON recurring_schedules (holding_id)',
  // Filter by tag (F-03); the primary key already serves lookups by entry.
  'CREATE INDEX entry_tags_tag ON entry_tags (tag_id, entry_id)',
  // Budgets by category (F-01); the primary key already serves lookups by month.
  'CREATE INDEX budgets_category ON budgets (category_id, month)',
];
