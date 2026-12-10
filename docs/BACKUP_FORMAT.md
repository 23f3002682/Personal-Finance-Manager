# Local logical backup — format 1 / database schema 1

Implemented by `lib/features/backup/backup_service.dart`.
This is a **replacement**, not a merge, SQLite-file copy, ZIP, or sync protocol.
All 28 backed-up tables (including schema-only tables and orphan attachment
metadata) and every metadata-referenced attachment are required. The database
has 30 tables: the re-downloadable `prices` cache and the regenerable `ai_insights`
AI text cache are deliberately **excluded**
(never exported, emptied by a restore; see *Excluded tables* below). Missing/corrupt receipts,
incomplete movements, or invalid data cause failure, never omission or repair.
Unreferenced files without attachment metadata are not exported.

## Application API and ownership

```dart
BackupService({required AppDatabase database, required EncryptedFileStore files});
Future<Uint8List> export({required String passphrase});
Future<void> restore({required Uint8List bytes, required String passphrase});
```

Import `package:expense_manager/features/backup/backup_service.dart`.
The public `BackupException.code` is a `BackupError`: `invalidPassphrase`,
`tooLarge`, `invalidFormat`, `unsupportedVersion`, `authenticationFailed`,
`invalidData`, `storageFailure`, or `databaseFailure`. Errors contain only a
stable category, with no underlying SQL, path, identifiers, financial content,
passphrase, or key material. Wrong passwords and authentication tampering are
intentionally indistinguishable. There is no logging in the backup implementation.

**Single-owner contract:** own one service per active database/file store in the
main isolate. Before calling either API, stop and await all other database
readers/writers, attachment operations, import work, and orphan collection.
Keep them stopped until the returned future completes. The service serializes
its own calls, including recovery after a failed call, but cannot lock independent
repositories, services, isolates, or processes. Do not call inside another DB
transaction. UI must arrange this exclusive maintenance state; there is no UI
integration or background-worker lock in this feature. The input bytes are
copied at restore invocation (after checking their length), so later caller
mutation does not affect the operation. Export returns independent bytes.

## Passphrase and cryptography

- Minimum **12 Unicode scalar values**, maximum **1,024 UTF-8 bytes**; malformed
  surrogate input is rejected. Whitespace counts and is significant. No trimming,
  Unicode normalization, truncation, or silent substitution is performed.
  Use a strong randomly generated multiword passphrase, not merely 12 predictable
  characters. There is no recovery if it is lost.
- `cryptography` PBKDF2-HMAC-SHA256, **exactly 210,000 iterations**, 256-bit output,
  fresh cryptographically random 128-bit salt per export. Version 1 has one fixed
  work factor, not an attacker-supplied range. Higher costs require a reviewed
  future format/version. The fixed value meets the Phase 1 minimum; it does not
  replace passphrase entropy or claim immunity to offline guessing.
- `cryptography` AES-256-GCM, fresh random 96-bit nonce, full 128-bit tag.
  The entire JSON payload, including all attachment bytes and metadata, is
  encrypted. The entire 46-byte header is supplied verbatim as GCM AAD.
- Database and attachment **device keys are not read or exported** by this
  service. Attachment plaintext is obtained only through `EncryptedFileStore.read`.
  On restore the target store encrypts it under its own local attachment key and
  fresh per-file nonces and file IDs. No source file encryption envelopes are
  copied. Existing target keys are neither replaced nor deleted.
- No compression, network, telemetry, external API, or plaintext temporary file.
  Export bytes are already encrypted; file selection/writing/sharing remains the
  caller's responsibility. Treat the in-memory decrypted content as sensitive.

## Binary envelope

All numeric header fields are unsigned big-endian. Offsets are zero-based.

| Offset | Bytes | Value |
|---|---:|---|
| 0 | 4 | ASCII `EMBK` (`45 4d 42 4b` hex) |
| 4 | 1 | Envelope version: `1` |
| 5 | 1 | Cipher identifier: `1` = AES-256-GCM |
| 6 | 1 | KDF identifier: `1` = PBKDF2-HMAC-SHA256 |
| 7 | 1 | Flags: exactly `0` (no compression) |
| 8 | 4 | Iterations: exactly `210000` |
| 12 | 16 | Random salt |
| 28 | 12 | Random GCM nonce |
| 40 | 4 | Plaintext/ciphertext byte length `N` |
| 44 | 2 | Database schema version: exactly `1` |
| 46 | N | Ciphertext |
| 46 + N | 16 | GCM tag |

Exact file size is `N + 62`; no trailing bytes are accepted. Before any KDF work,
restore checks input size, minimum header/tag length, magic, version, cipher,
KDF, flags, **fixed** iteration count, schema, and exact bounded payload length.
It never runs a work factor taken from untrusted input. Salt and nonce tampering
pass these structural checks but fail authentication. Unsupported versions are
not guessed or downgraded. The header exposes only format/crypto parameters and
payload length; row counts, names, hashes, and file content remain encrypted.

## Logical JSON payload

UTF-8, compact canonical Dart `jsonEncode` representation, without a BOM,
insignificant whitespace, duplicate object keys, alternate numeric spellings,
or noncanonical escapes. Restore requires `jsonEncode(jsonDecode(text)) == text`.
This is format-specific canonicalization, **not** RFC 8785; object key order is
preserved rather than sorted. The manifest's field/table ordering below is fixed.
A writer for another language must reproduce these spellings and column order.
IDs/names containing NUL are rejected. All text is valid lossless UTF-8.

Top-level object has exactly these five keys:

```text
{
  "formatVersion": 1,
  "schemaVersion": 1,
  "manifest": {
    "rowCounts": { <all 28 backed-up table names in schema order>: <integer count> },
    "attachmentCount": <integer>,
    "attachmentBytes": <integer plaintext total>
  },
  "tables": {
    <table name>: {
      "columns": [<exact ordered SQL column names>],
      "rows": [ { <every column>: <primitive or explicit null> }, ... ]
    }, ...
  },
  "attachments": [
    { "attachmentId": <attachment metadata id>, "bytes": <standard padded base64> },
    ...
  ]
}
```

The example is structural notation, not literal JSON. Both version fields are
integers, not floating-point numbers or strings. Every table must be present,
even when empty. Every row must contain exactly the listed columns, including
explicit nulls for nullable values. Unknown/missing tables or columns are errors;
no implicit defaults or best-effort migrations. Attachment records form a
bijection with `attachments` table IDs: no duplicates, extras, or omissions.
Base64 must equal standard `base64Encode` output after decoding; each file's
plaintext size and lowercase SHA-256 must match its metadata. Manifest counts
and attachment totals must agree exactly with the validated content.

### Exact column/type schema

Order below is the wire/manifest order, independent of SQLite physical column
order. Unmarked columns are non-null **strings**. `:i` means signed SQLite
64-bit **integer** (never double/string); `:b` means JSON **boolean** (never 0/1).
`?` means nullable; these are the only nullable columns. Boolean values become
SQLite 0/1 only at insertion. JSON-valued DB columns stay **strings containing
valid JSON**, not nested JSON objects in the table rows.

| Table | Ordered columns |
|---|---|
| `profiles` | `id name` |
| `accounts` | `id name type opening_paise:i opening_date archived:b owner_id number_last4? tracking` |
| `categories` | `id name archived:b owner_id type parent_id?` |
| `bank_profiles` | `id owner_id name institution statement_type source_format config_json signature origin archived:b created_at updated_at` |
| `movement_links` | `id kind` |
| `import_batches` | `id account_id file_hash parser_id? status period_start? period_end? evidence_json created_at profile_id? source_name statement_type opening_paise:i? closing_paise:i? reconcile_status committed_at? undone_at?` |
| `income_sources` | `id owner_id name type archived:b` |
| `tags` | `id owner_id name archived:b` |
| `rules` | `id owner_id name source priority:i enabled:b conditions_json actions_json condition_key created_at updated_at` |
| `ledger_entries` | `id account_id date amount_paise:i direction kind category_id? link_group_id? original_transaction_id? import_batch_id? narration source created_at updated_at merchant? note reviewed:b owner_id rule_id? income_source_id?` |
| `import_rows` | `id batch_id ordinal:i evidence_json decision_json issues_json ledger_entry_id? matched_entry_id?` |
| `recurring_schedules` | `id owner_id type name day_of_month:i account_id counter_account_id? category_id? income_source_id? holding_id? match_key? amount_tolerance_bp:i start_month end_month? active:b created_at updated_at` |
| `schedule_changes` | `schedule_id effective_month amount_paise:i` |
| `expected_entries` | `id schedule_id month status ledger_entry_id? created_at` |
| `entry_tags` | `entry_id tag_id` |
| `budget_templates` | `category_id owner_id amount_paise:i` |
| `budgets` | `owner_id month category_id planned_paise:i` |
| `networth_snapshots` | `owner_id month totals_json closed_at` |
| `instrument_categories` | `id name asset_class archived:b` |
| `instruments` | `id category_id name isin? amfi_code? symbol? valuation_method archived:b` |
| `holdings` | `id owner_id instrument_id account_ref opened_on closed_on? rate_bp:i? maturity_date? compounding? payout?` |
| `cas_batches` | `id owner_id file_hash cas_type period_start period_end status evidence_json created_at undone_at?` |
| `investment_txns` | `id holding_id date type units_micro:i? price_micro:i? amount_paise:i? source cas_batch_id? ledger_entry_id? evidence_json note created_at updated_at` |
| `valuations` | `id holding_id date value_paise:i note` |
| `attachments` | `id file_id sha256 display_name media_type size_bytes:i created_at` |
| `attachment_links` | `id attachment_id ledger_entry_id` |
| `change_logs` | `id entity_type entity_id action previous_json created_at` |
| `app_settings` | `key value_json` |

Export orders rows by `id` (`key` for settings; `schedule_id`, `effective_month`
for `schedule_changes`, `entry_id`, `tag_id` for `entry_tags`, `category_id`
for `budget_templates`, `owner_id`, `month`, `category_id` for `budgets` and
`owner_id`, `month` for `networth_snapshots`, which have no `id`). Restore need not receive rows
in that order. `profiles` comes first so it is restored before the rows that
reference it, and `bank_profiles` comes before `import_batches` so profiles are
restored before batches referencing `profile_id` (and deleted in reverse order
after them); `income_sources` and `rules` come before `ledger_entries` for the
same reason, and the recurring tables (`recurring_schedules`, then
`schedule_changes` and `expected_entries`) come after `ledger_entries` and every
other table they reference. `tags` comes directly after `income_sources`,
and `entry_tags` directly after `expected_entries`, so it follows both tables
it references. `budget_templates` and then `budgets` come directly after
`entry_tags` (after `profiles` and `categories`, which they reference), and
`networth_snapshots` (close records, D-068 a) comes directly after `budgets`
(it references only `profiles`). The investment tables come directly after
`networth_snapshots`, in the
order `instrument_categories`, `instruments`, `holdings`, `cas_batches`,
`investment_txns`, `valuations` (every parent before the rows that reference
it, and deleted in reverse order). Pending expectations are computed, not stored:
`expected_entries` holds only `matched` and `skipped` outcomes, and no table
holds a schedule's amount other than `schedule_changes`.
Runtime schema checks compare the database's table names with this allowlist
**plus the excluded tables** (28 + 2 = 30 names), and the exact column names,
SQL primitive types, and nullability of the 28 allowlisted tables. A changed
schema fails closed, even if its database version was not bumped. Both
`formatVersion` and `schemaVersion` remain `1`; pre-C-01 `.embk` files (12-table
v1 schema), pre-Phase-D files (13-table schema with `category_rules`) and
14-table files from before the recurring tables (TASK-041), 17-table
files from before the tag tables (TASK-062) and 19-table files from before the
investment tables (TASK-069), 25-table files from before the budget tables
(TASK-100) and 27-table files (29 DB tables) from before `networth_snapshots` (TASK-118) are
**not** restorable after these schema updates because data is disposable until
the data freeze (D-025). No SQL identifiers are taken from an untrusted backup.

### Excluded tables

Re-downloadable or regenerable caches are never exported and are emptied by a restore. They
are listed in **one constant**, `_excludedTables` in
`lib/features/backup/src/backup_payload.dart`; today it holds `prices`
(D-055 c: downloaded NAVs and closing prices; a hand-entered value lives in
`valuations`, which is backed up) and `ai_insights` (D-067 d: AI text over
the app's own insights, a regenerable cache; the user can ask for it again).
Rules:

- The schema check accepts a database whose tables are exactly the allowlist
  above plus the excluded tables; column checks run only over the allowlist.
- Export never reads an excluded table: it has no `tables` entry and no
  `rowCounts` entry. A payload that contains a `prices` or `ai_insights` table is rejected like
  any other unknown table (`invalidData`).
- A successful restore first deletes every row of each excluded table (before
  the reverse-order deletion of the allowlisted tables) and never inserts into
  one, so `prices` is empty afterwards and is downloaded again, and
  `ai_insights` is empty until a review is asked for again. Inside the same
  transaction, after inserting `app_settings`, restore also deletes every
  re-downloadable `prices.*` key from `app_settings` (leaving all other
  settings, such as `financialYearStartMonth`, untouched) so price refresh
  fetches fresh quotes and month-ends immediately after restore. A failed
  restore rolls back and leaves the existing `prices` and `ai_insights` rows and `app_settings`
  unchanged.

## Validation and atomic restore

1. Bound and copy encrypted input. Validate the fixed header before KDF, then
   authenticate/decrypt the whole payload before parsing any of it.
2. Bound JSON lexical nesting/token count before decoding; check canonical JSON,
   exact structural schema, row/text limits, primitives, manifest, and files.
   Dates must be real canonical `YYYY-MM-DD` (years 0001–9999). Audits (`created_at`,
   `updated_at`, and non-null `import_batches.committed_at`/`undone_at` and
   `cas_batches.undone_at`) must exactly
   equal Dart UTC `toIso8601String()` output:
   `YYYY-MM-DDTHH:mm:ss.SSSZ`, or six fractional digits when microseconds are
   nonzero. No local/offset timestamps or normalized invalid calendar dates.
   Updated audit time cannot predate creation, `import_batches` timestamps must
   be ordered `created_at <= committed_at <= undone_at`, and `cas_batches`
   timestamps must satisfy `created_at <= undone_at`. Restore also enforces
   Dart `.trim()` checks on `instrument_categories.name`,
   `instruments.{name,symbol}`, and `holdings.account_ref`. Batch-status consistency
   (`staged`/`committed`/`undone` vs `reconcile_status`, `committed_at`, `undone_at`),
   `accounts.number_last4`/`tracking`, `bank_profiles` enums/non-blank name,
   `ledger_entries.source` pairing with `import_batch_id`, and `import_rows`
   mutual exclusion (`ledger_entry_id IS NULL OR matched_entry_id IS NULL`) mirror
   the SQL checks before staging. Nested JSON strings must parse. Phase D rows
   are checked here too: `rules.source` ∈ `manual`/`learned`/`builtin`, non-blank
   `name`, `priority` in −1000…1000, non-blank `condition_key`, `source = 'builtin'`
   exactly when the id starts with `builtin.`, one rule per
   `(owner_id, source, condition_key)`; `conditions_json` / `actions_json` decode
   with the current rule codec (`version` 1, no unknown keys or condition types),
   the decoded rule passes the `Rule` constructor, and `condition_key` equals the
   key `Rule` recomputes from the conditions; `income_sources.type` is one of
   `salary`/`bonus`/`interest`/`dividend`/`rent`/`freelance`/`business`/`other`,
   `name` is non-blank and unique per `owner_id`; `ledger_entries.rule_id` is
   null or the entry has `source = 'import'`; `income_source_id` is null or the
   entry has `kind = 'income'`. The recurring tables mirror their SQL checks:
   months (`start_month`, `end_month`, `effective_month`, `month`) are `YYYY-MM`
   with month 01–12; `recurring_schedules.type` is one of
   `sip`/`salary`/`income`/`emi`/`rent`/`insurance`/`subscription`/`other`, `name`
   is non-blank, `day_of_month` is 1–31, `amount_tolerance_bp` is 0–10000,
   `end_month` is null or not before `start_month`, `match_key` is null or
   non-blank **and already equal to its payee key `normalizePayee(match_key)`**
   (one spelling in the database), `salary`/`income` schedules have a `match_key`,
   `counter_account_id` is set exactly for `emi` and differs from `account_id`,
   `income_source_id` is set only on `salary`/`income`, `holding_id` only on
   `sip` (TASK-087);
   `schedule_changes.amount_paise` is a positive integer with one row per
   `(schedule_id, effective_month)`; `expected_entries.status` is
   `matched`/`skipped`, `ledger_entry_id` is set exactly when `matched`, with at
   most one row per `(schedule_id, month)` and per `ledger_entry_id`.
   Tags (D-040, `lib/features/backup/src/backup_tags.dart`): `tags.name` must
   pass `normalizeTagName` (whitespace runs collapsed to one space and trimmed,
   non-blank, no rune in U+0000–U+001F or U+007F–U+009F, at most 40 runes)
   **and already equal its result** (one spelling in the database); one tag
   per `(owner_id, tagNameKey(name))`, where `tagNameKey` folds ASCII `A`–`Z`
   only, exactly like SQLite `NOCASE` ("Éclair" and "éclair" are two tags);
   one `entry_tags` row per `(entry_id, tag_id)`. The name never appears in an
   error. Archived tags are valid, also when linked, and a tag with no links is
   valid.
   Budgets (D-065, `lib/features/backup/src/backup_budgets.dart`):
   `budget_templates.amount_paise` and `budgets.planned_paise` are `>= 0`,
   `budgets.month` is `YYYY-MM` (year `0001`–`9999`, month `01`–`12`), one template per
   `category_id` and one month row per `(owner_id, month, category_id)`.
   Close records (D-068 a, `lib/features/backup/src/backup_close.dart`):
   `networth_snapshots.month` is `YYYY-MM` (year `0001`–`9999`, month
   `01`–`12`); `closed_at` is a UTC timestamp (the `created_at` rule);
   `totals_json` passes the strict `CloseTotals` version-1 parser
   (`CloseTotals.tryParse`, the same one `CloseRecordRepository` reads with:
   exact keys, JSON integers, totals ≥ 0, both identities and every map sum
   checked in `BigInt`, sorted unknown-category list, all seven flags), is
   byte-identical to its own canonical `encode()` (no duplicate keys or extra
   whitespace, CL-3) and its `date` is the month's last day; one row per
   `(owner_id, month)`. The owner is checked by the foreign-key check; no
   business rule is needed.
   Import JSON (P2-7, `lib/features/backup/src/backup_imports.dart`) decodes
   with the app's own readers; any failure is `invalidData` and no JSON text or
   id reaches an error: `bank_profiles.config_json` passes `decodeProfileConfig`
   for the row's `source_format`, and a PDF profile's layout `statementType`
   equals the row's `statement_type` (the `BankProfile` invariant);
   `import_batches.evidence_json` passes the import repository's batch-evidence
   decoder (`checkBatchEvidenceJson`: non-blank `parserId`, `metadata`,
   `issues`, optional `cardDue`/`summary`/`ai`); `import_rows.evidence_json` is
   an object passing `ParsedRow.fromJson` whose `ordinal` equals the row's
   `ordinal`, `decision_json` is an object passing `RowDecision.fromJson`, and
   `issues_json` is a list of objects each passing `ImportIssue.fromJson`.
3. Load all rows into an independent `AppDatabase(NativeDatabase.memory())`
   through a private subclass. Enable deferred foreign keys **inside** its
   transaction, insert complete rows, and run `foreign_key_check`. The real
   schema enforces enums, CHECKs, PK/unique/partial-unique index constraints, and all FKs.
4. Validate cross-row business rules in staging:
   - Every movement link has exactly two same-amount, opposite-direction
     legs with distinct accounts, the link's kind, and dates **at most 7 days apart**
     (D-035). Card payments debit a bank, cash or wallet account and credit a
     credit card; transfers never touch a credit card (loans are allowed on either
     side: EMIs and disbursements).
   - `investment` entries are on bank, cash or wallet accounts only (no category,
     enforced by SQL). `profiles` contains the `default` profile.
   - Categories nest two levels: a parent exists, is top level and has the same
     type. Expense/refund/reimbursement entries use `expense` categories; income
     entries use `income` categories.
   - Entries do not predate account opening. Only refunds/reimbursements may
     reference an original, which must be an expense/debit no later than the
     return. Refund sums use `BigInt` and cannot exceed the original amount.
     Reimbursements are **not** capped by the refund allowance, matching the
     existing repository. Unlinked returns remain allowed, also matching it.
   - Ledger rows with `source = 'import'` require an `import_batch_id` and must
     use their batch's account. Ledger rows with `source = 'derived'` must have
     an `import_batch_id` and be a leg of a movement link whose other leg is a
     `source = 'import'` row of the **same** batch on a different account.
     Both `import` and `derived` rows require their batch to be `committed`.
   - An import row's `ledger_entry_id` (when set) must point to an entry of its
     own batch; its `matched_entry_id` (when set) must reference an existing entry
     that was **not** created by the same batch (a `manual` entry or an entry of
     another batch).
   - The account of every `committed` import batch has `tracking = 'statement'`
     (D-044); staged and undone batches impose nothing.
   - Every `import_rows` row of an `undone` batch has `matched_entry_id` NULL
     (D-041: undo releases its claims).
   - Per-batch claims, as the import review allows them (P2-7): a row's
     `matched_entry_id` entry is on the batch's account, and within one batch
     each non-null `matched_entry_id` and each non-null `ledger_entry_id`
     appears on at most one row.
   - Every `ledger_entries.rule_id` points at an existing rule and its entry is
     `source = 'import'`; every `income_source_id` points at an existing income
     source and its entry is `kind = 'income'`. A rule's `categoryId`,
     `incomeSourceId` and `movementHint.counterAccountId`, when present, point at
     existing categories, income sources and accounts; archived targets are
     allowed (the rule is then simply inapplicable), as is an entry that still
     uses an archived income source.
   - Every schedule's account, counter account, category and income source, a
     change's schedule, and an outcome's schedule and ledger entry exist. Each
     schedule together with its `schedule_changes` rows must construct a valid
     `RecurringSchedule` (`lib/features/recurring/domain/schedule.dart`): at
     least one change, the earliest equal to `start_month`, none after
     `end_month`, unique months. Every outcome's `month` lies within its
     schedule's `start_month`..`end_month` (`active` is not part of the rule:
     pausing keeps history). A `matched` outcome's ledger entry is not a
     `derived` leg (`source = 'derived'`, the rule `_checkMatchEntry`
     enforces), is on the schedule's `account_id` and has the schedule's
     direction (`salary`/`income`
     → `credit`, every other type → `debit`); if that entry is a leg of a
     movement link, it is a `transfer`, the schedule is an `emi`, and the
     link's other leg is on the schedule's `counter_account_id` (NA-1,
     D-058 f; the rule `RecurringService.confirmMatch` enforces); if that
     entry has an `import_batch_id`, the batch is `committed`.
   - Every `entry_tags` row's tag and ledger entry have the same `owner_id`
     (dangling ids are already refused by `foreign_key_check`).
   - Budgets (D-065 a): every `budget_templates` and `budgets` row's category
     has `type = 'expense'`, no `parent_id` (top level) and the **same
     `owner_id`** as the row. Archived categories are allowed: they keep their
     budget history. This is the rule `BudgetRepository` enforces on write and
     `CategoryRepository.editCategory` guards.
   - Investments (D-055, `lib/features/backup/src/backup_investments.dart`,
     reusing the shape rules of
     `lib/features/investments/domain/investment_codes.dart`; an unknown code
     or unparsable date is `invalidData`, and no row value reaches an error):
     1. **Holding terms:** every holding passes `holdingTermsProblem` for its
        instrument's valuation method (`fd_accrual`: `rate_bp`, `compounding`,
        `payout = cumulative` and a `maturity_date`; `principal`: terms only
        with `payout = payout`; `nav`/`price`/`manual`: no terms). The
        `maturity_date` alone is allowed on any method.
     2. **Transaction shape:** every transaction passes `txnShapeProblem` for
        its holding's instrument's method (unit-only types only on `nav`/`price`;
        units required or forbidden by the type and only on `nav`/`price`;
        price only next to units; amount required, forbidden or optional by the
        type's cash effect).
     3. **Dates:** no transaction and no valuation is dated before its holding's
        `opened_on` (no upper bound: a payout can follow a closure).
     4. **Units never negative:** for every `nav`/`price` holding,
        `firstNegativeUnitsDate` of its transactions is null (all movements of
        one date apply together, so row order never matters).
     5. **CAS rows:** a transaction with `cas_batch_id` belongs to a
        `committed` batch whose `owner_id` equals the holding's `owner_id`,
        and its `evidence_json` is exactly what the CAS commit writes
        (`isCasTxnEvidenceJson`): `{"derived":"opening"}` for an `opening`
        row, otherwise `{"line":<integer ≥ 1>,"raw":<string>}`; `manual`
        rows' evidence is not checked.
     6. **Ledger links (design §10, TASK-086):** the transactions linked to
        one ledger entry form its group, checked with `ledgerLinkProblem`
        (`lib/features/investments/domain/ledger_links.dart`, the same check
        `InvestmentRepository.linkLedgerEntry` runs) in `(date, id)` order: an
        `investment` entry links only `buy`/`sip`/`sell`/`maturity`/`charge`,
        an `income` entry only `dividend_payout`/`interest`; every amount is
        set and every date within 7 days of the entry's; the entry is on a
        `bank`/`cash`/`wallet` account; the group's net cash (inflows −
        outflows, integer paise) is non-zero, matches the entry's direction
        (negative = debit) and equals its amount exactly. Every linked
        transaction's holding has the entry's `owner_id`.
     7. **Valuations:** only on holdings whose method is `manual`.
     8. **SIP schedule holding (TASK-087):** a `recurring_schedules` row with
        a `holding_id` names a holding whose `owner_id` equals the schedule's.
     9. **CAS batch evidence (TASK-090):** every `cas_batches.evidence_json`,
        committed or undone, passes `CasBatchEvidence.tryParse`
        (`lib/features/investments/domain/cas_evidence.dart`: version 1,
        exact keys, non-negative counts, known issue codes, real dates).
   - `financialYearStartMonth`, if present, is a JSON integer 1–12. Other settings
     remain generic valid JSON, as allowed by the current settings repository.
   - Import coverage dates, when both present, are ordered; file hashes are
     lowercase SHA-256. File IDs are 32 lowercase hex characters, receipt names
     are nonempty basenames, and media types are nonempty.
   Historical rows on now-archived accounts/categories are **allowed**: applying
   new-entry restrictions to history would reject legitimate existing data.
   Unknown future workflow semantics are not invented.
5. Only after complete validation, store every receipt through the target
   encrypted store under a **new** file ID and rewrite `attachments.file_id` in
   the staged logical rows. Staged files are encrypted, but already committed
   at the file-store level; until the DB commit they are unreferenced orphans.
6. Replace **all** active tables in a single SQLite transaction: FK-safe reverse
   deletion order (after emptying the excluded tables), allowlisted insertion
   order, clearing re-downloadable `prices.*` rows in `app_settings`,
   `PRAGMA defer_foreign_keys = ON`
   for import references and self-referencing originals, final FK check, commit.
   FKs are never disabled. Deferral remains on until commit/rollback, where
   SQLite resets it. Drift table invalidations are delivered transactionally.
   Old receipt files are retained throughout, including failed insert/commit.
7. If storing or SQL replacement fails, roll back and best-effort remove new
   files. The existing logical DB and old file references/content stay unchanged.
   After successful DB commit, best-effort delete only old metadata-referenced
   files. **Cleanup failures do not report restore failure.** They leave encrypted
   orphans for later explicit collection, never links to unwritten new files.

Export snapshots all backed-up tables (never `prices` or `ai_insights`) in one read transaction, performs the same staging
and business validation, authenticates every referenced source file, and checks
its size/hash before encrypting. It does not mutate logical data. The exclusive
owner contract also keeps files consistent after the read transaction ends.

## Bounds and memory model

All limits are inclusive; they are format 1 policy, not caller-supplied headers.

| Resource | Limit |
|---|---:|
| Encrypted backup input/output | 160 MiB + 62 bytes (167,772,222 bytes) |
| Decrypted JSON payload | 160 MiB (167,772,160 bytes) |
| Sum of compact JSON-encoded **row objects**, all tables | 96 MiB (100,663,296 bytes) |
| Individual DB text value | 64 KiB UTF-8 |
| Rows, all tables | 500,000 |
| Rows, one table | 150,000 |
| Attachment metadata/content records | 1,000 |
| One plaintext attachment | 10 MiB (10,485,760 bytes) |
| All plaintext attachments | 48 MiB (50,331,648 bytes) |
| JSON nesting, outer document or embedded JSON string | 32 |
| JSON lexical tokens (quotes/containers/separators), each document | 30,000,000 |

Limits were sized against a deterministic 5-year synthetic history (test/features/backup/backup_scale_test.dart), which uses ≤ 40% of each.

The row-object budget excludes table wrappers, column lists, and manifest; the
160 MiB payload cap includes everything, including base64's approximately 4/3
expansion. A snapshot meeting individual limits can still exceed a combined
limit and is rejected. Export checks row counts and raw text cell/total sizes
inside SQLite **before** fetching whole table values, then enforces serialized
row size. Output JSON is encoded through a bounded byte sink. Restore bounds
base64 lengths and declared/actual attachment sizes; no decompression occurs.

**This is in-memory, not streaming backup.** It can simultaneously retain the
caller buffer, an input snapshot, crypto buffers, decoded UTF-8 strings, canonical
re-encoding, JSON objects, attachment buffers, SQLite staging pages, and batch
parameters. The 160 MiB file limit is **not** a 160 MiB RAM promise. Peak usage
scales with the payload: modest for typical data (the 5-year synthetic history is
a ~12 MiB payload), but a backup near the 160 MiB cap may need **well over 1 GiB**
(depending on Dart/crypto/SQLite allocation and GC). There is no measured, hard
RSS ceiling or universal low-memory-device guarantee; a chunked/streaming format
is the planned fix for very large archives (D-020).
Lexical token limits bound adversarial container allocation as well as depth,
but do not turn JSON parsing into constant-memory processing. Inputs must be
bounded by the caller's file-reading UI too, before allocating the initial buffer.
A future large-data format should use authenticated streaming/chunks, not raise
these limits without profiling and new validation tests. Dart does not guarantee
zeroization of strings or crypto/parser copies; plaintext is never written to
backup staging files but exists in process RAM.

SQLite commit/rollback and file-before-DB ordering protect against ordinary
handled errors. Process death/power loss can leave encrypted unreferenced staged
or old files. Filesystem rename/directory durability is limited by the existing
file-store contract; this feature does not add directory fsync, crash recovery,
secure erasure, or a cross-filesystem atomic transaction. The staging database
uses SQLite's in-memory database; plaintext exists in SQLite process memory.
Never run the app's garbage collector concurrently with restore.

## Verification and deliberate exclusions

`test/features/backup/backup_service_test.dart` covers populated all-table
round-trip across independent attachment keys, exact signed int64 preservation,
archived history, originals encountered before their expenses, imports, loans,
investments, category type/parent rules, rules of every source with their codec
JSON, income sources (one archived and still in use), ledger `rule_id` /
`income_source_id` provenance, recurring schedules with their amount changes and
matched/skipped outcomes (one rejecting test per restore rule), investment
holdings, transactions, CAS batches and valuations (one rejecting test per
investment restore rule, passing controls, and the `prices` exclusion), empty receipts/DBs, new file IDs, retained target keys, randomized exports,
ciphertext privacy, malformed/truncated/tampered/unknown headers, wrong passwords,
authenticated malicious logical data, size/count/parser bounds, write failure
after a staged file, active SQL rollback, harmless post-commit cleanup failure,
input mutation, queued-call recovery, and sanitized/log-free failure paths.
`test/features/backup/backup_scale_test.dart` round-trips a deterministic 5-year
synthetic history and checks it stays within 40% of every size limit.

The Settings UI now wires encrypted export/restore through the file-picker adapter,
with replacement confirmation, passphrase confirmation on export, bounded file reads,
and no concurrent editing while the operation runs. Widget tests exercise this wiring;
Android Keystore behavior is verified on the Tab S8+ (B-02, TASK-013), while native
picker UX and iOS Keychain behavior still require device checks (iPhone is Later, D-027).
No migrations/older-format support, partial restore, or compression is included. Future schema changes require an explicit
reviewed logical format/migration; they must not silently drop new tables.
