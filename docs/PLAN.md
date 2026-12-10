# PLAN.md: implementation plan (v2, post-pivot)

> Source of truth for **what** gets built. The rules for **how** are in `/AGENTS.md`, decisions in `DECISIONS.md`, progress in `CHECKLIST.md`.
> The pre-pivot plan is archived in `docs/archive/pre-pivot/`.

---

## 1. Product in one paragraph

A private Flutter app for the Android tablet (the only data-entry device, D-027; iPhone is Later) where, once a month, the user imports bank and credit-card statements (CSV/XLSX/PDF) and mutual-fund/demat CAS statements, adds manual entries, and confirms recurring items (SIPs, salary, EMIs). The app categorises everything automatically, detects income, values investments, compares spending with budgets, and produces dashboards and financial statements (Income & Expenditure, Balance Sheet, Cash Flow, net-worth timeline, investment growth). Optional Gemini AI assists with unfamiliar PDF layouts (pointers only, D-035), suggests categories, writes a monthly review, and answers questions from the typed reports (generic custom-report generation is deferred, D-026). **The app computes every number itself.**

---

## 2. Current codebase audit (what we inherit)

The pre-pivot work (Phases 0–1 done, Phase 2 engines partly written) is **good quality**: careful money handling, encryption, and about 450 tests. Verdict for each part:

| Area | Files | Verdict |
|---|---|---|
| Money / dates / clock / IDs | `lib/core/money`, `core/dates`, `core/common` | ✅ **Keep** |
| Key store, encrypted DB opener, encrypted files | `core/security`, `core/database/database_opener.dart`, `core/files` | ✅ **Keep** |
| Drift schema | `core/database/app_database.dart` | 🔁 **Rework** (§5): delete the group and budget-policy tables; add the new ones |
| Ledger domain + repository + calculator | `features/personal/*` | ✅ Keep, 🔁 extend (new kinds, `owner_id`, category type/parent, notes/merchant/tags; tags = `tags` + `entry_tags`, D-040) |
| Attachments | `features/personal/services/attachment_service.dart` | ✅ Keep (drop the group link) |
| Backup/restore | `features/backup/*` | ✅ Keep, 🔁 update for the new tables; **raise the caps** (currently 20k rows total / 10k per table, too low for years of data); skip re-downloadable price history |
| Settings | `features/settings` | ✅ Keep; FY default → April |
| PDF extraction + probe | `features/imports/data`, `tool/pdf_probe.dart` | ✅ Keep |
| Import engines: CSV parser, table parser, values/cells, reconciliation, duplicate detection, categorisation | `features/imports/parsing`, `features/imports/domain` | 🔍 **Verify** (written just before the credits ran out; status of their tests unknown). Keep if green; fix or rewrite if not |
| `SbiStatementParser` (unverified placeholder) | `imports/parsing/statement_parser.dart` | ❌ **Delete** (replaced by saved bank layouts) |
| Phase 1 UI | `lib/app/*` (≈ 60 KB, one large file) | 🔁 Keep as a **debug UI** until Phase H; remove the Groups screen; then replace it |
| Process tooling | `tools/progress.py`, `tools/test_portability.py`, `tools/backup_snapshot.py` | ❌ **Delete** (git replaces them) |
| `tools/check.ps1`, `check.sh` | | ✅ Keep |

---

## 3. Architecture

```mermaid
flowchart TD
    UI["UI: lib/app (debug) → lib/ui (Figma, H-02 in D / screens in H, D-032)"] --> P["Riverpod providers"]
    P --> S["Services"]
    S --> R["Repositories"] --> DB[("Encrypted SQLite (Drift)")]
    S --> AD["Adapters: PDF, XLSX/CSV, files, AiClient (Gemini REST), Prices (AMFI + exchange, D-034), KeyStore/SecretStore (D-029)"]
```

```text
lib/
  core/        money, dates (FY helpers), common, security, database, files
  features/
    personal/    accounts, categories, ledger entries, balances, cash-flow views   (existing)
    imports/     sources → parse → normalise → reconcile → tie-out → dedupe → review → commit
    rules/       rule engine (categorise, income detection, merchant clean-up, learning)
    recurring/   schedules, expected entries, matching
    investments/ instruments, holdings, txns, valuations, prices, CAS import, NAV feed, XIRR
    budgets/     templates, monthly plans, actual vs plan
    networth/    snapshots, allocation
    reports/     typed report services, built-in dashboards, export (generic engine deferred, D-026)
    ai/          AiClient, masking, prompts, insight/ask-report/categorise/extract services (D-026)
    backup/  settings/
  app/         debug UI (minimal until H-02, D-032)
  ui/          final UI (H-02 forward in D, screens in Phase H, D-032)
```

New packages (each needs a decision entry; all support Android and iOS): `excel` (XLSX), `http` (Gemini/AMFI/exchange prices, D-034), `fl_chart`, `local_auth`. `flutter_local_notifications` is removed (month-end notification cut, D-031). Check the latest versions on pub.dev when adding them.

---

## 4. Domain model

### 4.1 Ledger (extends the existing one)
- **Account types:** `bank, cash, wallet, creditCard, loan` (new). Credit-card and loan balances are negative = money owed.
- **Account tracking & movements (D-035):** `accounts.tracking` (`statement` or `manual`) controls pairing. Two statement-imported legs up to **7 days apart** may link (`transfer` or `cardPayment`); derived counter-legs are created only for `manual` accounts.
- **Cash (D-028):** ATM cash withdrawals count as spending (category "Cash spending") by default; no separate cash ledger is kept unless reclassified manually.
- **Entry kinds:** existing `expense, income, transfer, cardPayment, refund, reimbursement, adjustment, unclassified` + **`investment`** (money moving between cash and an investment holding, either direction; linked to an `investment_txn`; **never counted as spending or income**).
- **Loans:** an EMI is a `transfer` (bank → loan account). The interest part can be entered as an `expense` on the loan account. The outstanding balance comes from the records, and can be corrected with an `adjustment`.
- New columns on entries: `owner_id`, `merchant` (cleaned name), `note`, `income_source_id`, `expected_entry_id`, `rule_id` (which rule categorised it), `reviewed` flag.
- **Categories:** + `type` (expense/income), `parent_id` (two levels, e.g. Food › Delivery), `owner_id`. India-specific default list.

### 4.2 Rules
`rules(id, owner_id, priority, enabled, conditions_json, actions_json, source[manual|learned|builtin], hit_count, last_hit)`
- Conditions: narration contains/regex, account, direction, amount range, day-of-month range.
- Actions: set category, kind, merchant, income source; mark as transfer to account X.
- Learning: when the user corrects a category, offer "always do this for <merchant/pattern>?" → creates a `learned` rule.
- Built-in suggestion: a repeated monthly credit from the same sender above a threshold → "Mark as Salary?"

### 4.3 Income
`income_sources(id, owner_id, name, type[salary|bonus|interest|dividend|rent|freelance|business|other], match_hint)`. Reports group income by source.

### 4.4 Recurring
- `recurring_schedules(id, owner_id, type[sip|salary|emi|rent|insurance|subscription|other], name, amount_paise, day_of_month, account_id, category_id, holding_id?, income_source_id?, start_month, end_month?, active)` + `schedule_changes(schedule_id, effective_month, amount_paise)`.
- `expected_entries(id, schedule_id, month, amount_paise, status[pending|matched|skipped|changed], ledger_entry_id?)`, created for each month that has started.
- Import matching suggests ledger entry ↔ expected entry pairs (amount ± tolerance, date window); the user confirms.
- **Recurring-payment detector (D-036):** suggests new schedules from repeated ledger history.

### 4.5 Investments (one general model, D-007)
> **D-055 (2026-11-24) changes this section where they differ:** FD terms on `holdings`, own `cas_batches` table, a fifth valuation method `principal`, an independent `holdings.maturity_date`, transaction types `opening`/`adjust_add`/`adjust_remove`, no `manual` price source (`prices` is not backed up), a seeded "Loans given" category and no RD seed. Details: `docs/design/phase-E-investments.md` §4, §5, §15.

- `instrument_categories`: seeded with Equity MF, Debt MF, Hybrid MF, Stocks, ETF, FD, RD, PPF, EPF, NPS, Gold/SGB, Bonds, Crypto, Real estate, Other. The user can add more.
- `instruments(id, category_id, name, amfi_code?, isin?, symbol?, valuation_method[nav|price|manual|fd_accrual], interest_rate_bp?, maturity_date?)`
- `holdings(id, owner_id, instrument_id, account_ref /*folio/demat/FD no., masked*/, opened_on, closed_on?)`
- `investment_txns(id, holding_id, date, type[buy|sip|sell|switch_in|switch_out|dividend_payout|dividend_reinvest|interest|maturity|charge], units_micro?, price_micro?, amount_paise, ledger_entry_id?, import_batch_id?)`. Units and price are stored as integer micro-units (×10⁶). No doubles.
- `prices(instrument_id, date, price_micro, source)`: AMFI NAV (latest + history) / exchange end-of-day bulk files / CAS / manual (D-034).
- **Price updates (D-034):** end-of-day only, fetched on app open and on "Refresh" (no real-time or background work). Mutual funds use AMFI NAV (latest + history); stocks and ETFs use official exchange end-of-day bulk files matched by ISIN (chosen via E-00 probe). Bulk files never reveal holdings, and every valuation shows its "as of" date. Stocks are valued as quantity × price in v1 (broker trade-file import is Later).
- **CAS import:** deterministic CAMS/KFintech and NSDL/CDSL parsers run first, with pointer-based AI fallback, per-folio unit reconciliation, and idempotent re-import (D-008, E-06).
- `valuations(holding_id, date, value_paise, note)`: manual values (property, PPF, EPF…).
- **Value of a holding** on a date: units × latest price, or the latest manual valuation, or FD accrual.
- **XIRR:** a pure-Dart Newton-Raphson solver with bisection as a backup, on the cash flows. Calculations use doubles **only inside the solver**, and the result is a rate, never a stored money amount.

### 4.6 Budgets (D-013)
`budget_templates(category_id, amount_paise)`, `budgets(month, category_id, planned_paise)` copied from the template when a month opens. Top-level expense categories only in v1; actual = net spending in the category and its children, **always in the purchases view** (D-061; the Settings choice is dropped). Alert levels at 80% and 100%.

### 4.7 Net worth
`networth_snapshots(month, owner_id, totals_json, created_at)` = cash/bank + investments by category (using prices on or before month end, D-034) − cards − loans, at month end. Snapshots can always be rebuilt; the dashboard can also calculate "now" live, and reports include the net-worth change split and savings rate (D-036).

### 4.8 Reports (D-026, supersedes D-009's engine)
- **Typed report services (D-026):** Overview, Income & Expenditure, Balance Sheet, Cash Flow (operating/investing/financing), Spending analysis (category, merchant, month-over-month/year-over-year), Budget vs actual, Investments (invested vs value, XIRR, allocation, SIP tracker), Holding growth, Net-worth timeline (with net-worth change split and savings rate, D-036), and Income analysis are built as typed, tested Dart services using SQL aggregates.
- **Monthly close & controls (D-036):** checklist, "needs attention" list, backup-health reminder, card due-date tracker, and deterministic monthly insights.
- No `dashboards` table in v1 (D-061; the Overview layout is code, a table can come later by migration). **Export:** any report → CSV/XLSX through the share sheet.
- **Deferred / cut:** the generic JSON `report_definitions` engine and dataset query builder are deferred (built only if G-03 still needs them, otherwise Later, D-026). The Tax view (80C/80D) is cut from v1 (D-031).

### 4.9 AI (D-006, D-026, D-029, D-035)
- `AiClient` interface → `GeminiRestClient` (key from `SecretStore` (D-029), model name in Settings, JSON-schema structured output, timeouts, retry ×2, no logging of payloads).
- `MaskingService` runs before every call with a "what gets sent" preview before sending (D-035); tests prove that account numbers, UPI IDs, phone numbers, email addresses and names are removed.
- Services:
  1. **Statement extraction (D-035):** masked page text → **AI returns row/column pointers only** (two tiers, never computed numbers) → app reads values from its unmasked text → normal reconcile/tie-out/review pipeline. On success, offer "save layout for <bank>".
  2. **CAS extraction:** deterministic parser first; AI pointer fallback → validated (units × NAV ≈ value; per-folio unit reconciliation; totals match within ₹1) before saving.
  3. **Category suggestion:** cleaned business-like merchant strings only (never raw person-to-person narrations) + category list → suggestion → user confirms → rule.
  4. **Monthly review:** AI phrases the deterministic insights from dashboard aggregates (no raw rows) → short review text (stored in `ai_insights`).
  5. **Ask a question (D-026):** answered from the typed report services (generic report-definition engine only if still needed).
- `ai_insights(id, month?, kind, input_hash, model, text_or_json, created_at)`.

### 4.10 Shared expenses / family (future, D-012)
Reserved design: `entry_splits(entry_id, party, share_paise)` where "my share" counts toward personal spending, plus reimbursement links. **Not built in v1.** `owner_id` everywhere makes family profiles possible later.

---

## 5. Schema plan (Phase A + following phases)

| Action | Tables |
|---|---|
| **Delete** | `expense_groups`, `group_members`, `group_expenses`, `group_payments`, `group_shares`, `settlements`, `budget_policies`; `attachment_links.group_expense_id` |
| **Alter** | `accounts` (+loan type, owner_id; +`tracking` in C-01, D-035), `categories` (+type, parent_id, owner_id), `ledger_entries` (+investment kind, owner_id, merchant, note, income_source_id, expected_entry_id, rule_id, reviewed), `import_batches` / `import_rows` (partial unique hash, `matched_entry_id` in C-01, D-035), `category_rules` → replaced by `rules` |
| **Add (phase)** | `profiles` (A) · `bank_profiles` (C) · `rules`, `income_sources`, `recurring_schedules`, `schedule_changes`, `expected_entries` (D) · `instrument_categories`, `instruments`, `holdings`, `investment_txns`, `prices`, `valuations` (E) · `budget_templates`, `budgets`, `networth_snapshots` (no `dashboards` in v1, D-061), optional deferred `report_definitions` (F, D-026) · `ai_insights` (G) |

The schema is not frozen until the end of Phase F (D-010, D-025), so Phases A–F edit schema v1 directly. Until the freeze, tablet data is disposable (wipe and re-import from statements kept in Gmail if the schema changes), and dev/real builds are separated by the `.dev` application ID suffix and release keystore signing (D-024). Before the freeze, F-08 adds Drift schema snapshots, a migration test harness, and backup restore of the previous schema version (D-025).

---

## 6. Import pipeline (D-005, D-035)

Follows `docs/design/phase-C-import.md` (D-035).

```mermaid
flowchart LR
    F["Intake: Open with / Share or picker (D-033)<br/>remembered PDF password via SecretStore (D-029)"] --> ID{"Known bank profile?"}
    ID -->|"CSV/XLSX"| MAP["SheetTable + column mapping (saved per bank)"]
    ID -->|"PDF + saved layout"| TBL["Table parser with saved layout"]
    ID -->|"PDF, no layout"| AI["Manual column assignment (offline)<br/>or Mask + preview → Gemini pointers (D-035)"]
    MAP & TBL & AI --> STG["Stage draft in DB (import_batches/import_rows)"]
    STG --> REC{"Gate 1: reconciles?<br/>Gate 2: ledger tie-out?"}
    REC -->|no| FIX["Show difference; override / incomplete / cancel"]
    REC -->|yes| D["Dedupe (preselect skip) + pairing (≤ 7 days)<br/>(Phase D adds rules + recurring match)"]
    D --> RV["Review screen (rows default unclassified)"] --> C["Atomic commit + undo (if not depended upon)"]
```

- **Intake & storage (D-029, D-030, D-033):** statements reach the app via Android "Open with / Share" (e.g. from Gmail) or the file picker; no Gmail API/IMAP is built into the app (D-033). Original statement files are **not stored**; only row evidence, file hash, and file name are kept (D-030). PDF passwords may be remembered per bank profile (opt-in via `SecretStore`, never backed up or logged, with a "forget" button, D-029).
- **Staging & two gates (D-035):** drafts are staged in the database (never in the ledger until commit); empty statements are allowed and out-of-order dates warn rather than fail. Every commit must pass internal reconciliation and the **ledger tie-out gate** (opening continuity + projected closing balance, plus first-import/opening-balance rules).
- **Defaults & pairing (D-035, D-036):** imported rows default to `unclassified` (the rules engine stays in Phase D), and duplicates are preselected as skip. Two statement-imported legs up to **7 days apart** may link (`transfer` or `cardPayment`); derived counter-legs are created only for `manual` accounts (`accounts.tracking`). Card imports also capture due date, total, and minimum due (D-036).
- **Investment pairing:** a bank debit is paired with an SIP's expected entry, becoming an `investment` kind entry plus a holding transaction.
- **Undo & coverage (D-035, D-036):** undo removes only the rows that batch created, never earlier user records, and is refused while a later batch depends on them. A **statement coverage grid** shows imported months per account (D-036).

---

## 7. Phases

Each phase ends with something you can actually use. Detailed items with IDs are in `CHECKLIST.md`. Phase order after F is **H → G** (D-032), and the tablet is the only data-entry device (D-027).

| Phase | Goal | Exit criterion |
|---|---|---|
| **A. Baseline and trim** | Toolchain on this PC, git/GitHub, verify the inherited tests, delete groups/rollover/process tooling, schema rework part 1, FY default | `check.ps1` green on this PC; first commit pushed |
| **B. Devices** | Android tablet build + install; GitHub Actions unsigned `.ipa` build; dev/real app split + release keystore (D-024); release persistence + encrypted-PDF smoke test; pinned SQLite cipher + fixture DB | The app opens on the tablet with the encrypted DB, cipher pinned, and password PDF reading working |
| **C. Import** | Follows `docs/design/phase-C-import.md` (D-035): bank profiles, CSV/XLSX `SheetTable`, saved PDF layouts + manual column assignment, remembered PDF passwords (D-029), Android "Open with / Share" intake (D-033), AI client + key/preview + masking + pointer-only extraction, internal reconcile + ledger tie-out gate, staging, undo, pairing (≤ 7 days), statement coverage grid & card due info (D-036) | One real month's emailed bank PDF + card PDF import, reconcile, tie out, and pair |
| **D. Rules, income, recurring** | **H-02 brought forward** (theme + nav shell; H-01 Figma may start alongside, D-032); rule engine + learning; income sources + salary detection; schedules / expected entries / matching + recurring-payment detector (D-036) | Salary and SIPs fill in automatically in a real month |
| **E. Investments** | `tool/price_probe.dart` (E-00), instruments/holdings/txns/valuations/prices, valuation + XIRR, AMFI NAV (latest + history) + exchange end-of-day bulk prices by ISIN (D-034; stocks as quantity × price), deterministic-first CAS import + AI fallback + unit reconciliation | Portfolio value matches the CAS within ₹1 per holding |
| **F. Budgets, net worth, reports** | Budgets, rebuildable net-worth snapshots, typed report services (D-026) + net-worth change split & savings rate (D-036), dashboards + CSV/XLSX export, monthly close (checklist, "needs attention", backup health, card due dates, deterministic monthly insights — D-036; tax view & notification cut — D-031), migration test harness + Drift schema snapshots + previous-schema backup restore, **data freeze** at phase end (D-025) | One month's dashboards match a hand calculation; schema frozen |
| **H. Final UI and release to the tablet** | Figma screens (H-01/H-03, incl. merchant+note search), biometric lock + privacy mode (`FLAG_SECURE`, auto-lock, D-036), backup/Drive share sheet, phone & tablet widget tests (D-019, for future companion D-027), diagnostics screen (D-036), month-end close + phone calendar reminder (D-031; iPhone sideload moved to Later, D-027) | A full month-end close done on the release build on the tablet |
| **G. AI insights** | After H (D-032): category suggestions (cleaned business-like merchants only), monthly review (phrasing deterministic insights), ask a question from typed reports (generic engine only if still needed, D-026), AI settings + offline/masking/validation tests | Works with AI off and on; masking and malformed-output tests pass |

Rough effort with AI agents: A ≈ 1–2 days · B ≈ 1 day · C ≈ 1.5 weeks · D ≈ 1 week · E ≈ 1.5 weeks · F ≈ 1.5 weeks · G ≈ 1 week · H depends on design.
These estimates assume parallel Builders; review and real-statement iteration are the bottlenecks (Phase B review P-7).

### Later (not v1)

Visual report builder / generic report engine (D-026) · iPhone sideload (B-05) and read-only iPhone companion (D-027) · Apps Script statement collector (D-033) · split one transaction across categories (D-036) · EMI interest/principal helper (D-036) · tax view 80C/80D (D-031) · shared expenses (`entry_splits`) · family profiles · capital-gains tax report · broker trade-file import · OCR receipts · home-screen widgets · Drive API auto-backup · sync between devices.

---

## 8. Risks and how they're handled

| Risk | Handling |
|---|---|
| The inherited Phase 2 engines may be broken | A-03 verifies them first; rewrite rather than patch blindly |
| Bank formats vary | Mapping/layout profiles + manual PDF column assignment + AI pointer fallback + reconciliation & tie-out gates (D-035) |
| AI extraction errors | Validation (pointers only, reconciliation, tie-out, CAS unit totals) + review screen; nothing is saved unchecked (D-035) |
| Dev commands wiping tablet data before freeze | Dev/real app split (`.dev` suffix + release keystore, D-024); data is disposable until the end-of-Phase-F freeze, with schema snapshots + previous-schema backup restore built before freezing (D-025) |
| iOS-only surprises | Unsigned iOS build in CI at the end of every phase (B-04) checks compilation; on-device iPhone sideload and read-only companion are Later (D-027) |
| Backup size grows | Raise the caps; exclude re-downloadable prices; test with 5 years of synthetic data (D-020) |
| Scope creep | DECISIONS + the Lead enforces; new ideas go to `CHECKLIST.md` → "Later" |
