# Personal Finance Manager (PFM)

A **private, offline-first personal finance and net-worth app** built in **Flutter** for Android tablets and phones (with shared iOS codebase support). Track monthly income, expenses, credit cards, loans, investments, budgets, and net worth in an **encrypted local SQLite database**—with zero servers, zero bank-credential scraping, and exact **integer-paise accounting**.

Built by **Sahdev** with **Claude Code**.

> **Engine-First Roadmap:** We intentionally prioritized accounting accuracy, privacy, strict statement reconciliation, and **4,929+ automated tests** first on top of a clean Material 3 interface. A dedicated custom Figma UI overhaul (**Phase H**) is planned next.

---

## Try the 5-Year Demo in 2 Minutes

No personal financial data required! Install the Demo APK and load the included **5-year synthetic Demo Kit** (68 months of invented history from `2021-04` to `2026-11`, realistic net worth ₹43.28 L, savings rate 43.66%, 17k+ transactions, rules, budgets, and mutual-fund/FD/stock/PPF holdings):

1. Install **`PersonalFinanceManager-Demo-v1.0.0.apk`** on an Android tablet or phone (Android 8+, minSdk 26).
2. Copy **`demo_5yr_portfolio.embk`**, **`sample_bank_statement_2026-12.csv`**, and **`sample_bank_statement_2026-12.pdf`** to your device's `Downloads` folder.
3. Open **Personal Finance Manager** → **Settings (⚙)** → **Restore backup** → pick `demo_5yr_portfolio.embk` → enter passphrase:
   ```
   demo-pfm-2026!
   ```
4. Explore:
   - **Overview:** Hero net worth card, responsive monthly KPI grid (Income, Expenditure, Saved, Savings Rate), account balances, and top spending categories.
   - **Import:** Pick `sample_bank_statement_2026-12.csv` for **Primary Savings (Demo)** → watch it reconcile to the paisa (`₹0.00` difference), auto-classify matching rows via rules, and commit. Then try importing `sample_bank_statement_2026-12.pdf` for the same period to see duplicate detection block double-imports automatically.
   - **Investments:** Portfolio valuation across Equity Mutual Funds, Stocks, Fixed Deposits, PPF, and Loans Given, with exact **XIRR** and gross-vs-net return transparency.
   - **Reports (5 Tabs):** Statements (Income & Expenditure, Balance Sheet, Cash Flow), Spending (like-for-like period comparison, donut chart with "Others" slice, 12-month trend), Portfolio & Net-Worth Timeline, Budgets (actual vs. planned), Review insights, and **CSV/XLSX export**.
   - **Encrypted Backups:** Export a passphrase-encrypted `.embk` backup (AES-256-GCM + PBKDF2) and verify round-trip restore parity.

---

## Key Features

- **Exact Integer-Paise Accounting:** Zero `double` arithmetic for currency or totals (`Money` in integer paise; units and NAVs in integer micro-units `×10⁶` with `BigInt` rounding).
- **Encrypted Local-First Storage:** Single SQLite database encrypted via **SQLite3MultipleCiphers** (keys stored in Android Keystore / iOS Keychain; OS cloud auto-backup disabled).
- **Multi-Format Statement Import Pipeline:**
  - Supports **CSV, XLSX, and password-protected PDFs** (via file picker or Android *"Open with / Share"*).
  - Two mandatory safety gates before committing: **internal statement reconciliation** (`opening + credits − debits = closing`) and **ledger tie-out continuity**.
  - Duplicate detection & cross-account transfer/card-payment pairing (never auto-deletes or auto-merges without user review), plus safe atomic commit & undo.
- **Rules Engine & Recurring Schedules:** Priority-ordered manual, learned, and built-in rules for auto-categorisation, merchant cleanup, income detection, and recurring SIP/Salary/EMI/Subscription matching.
- **Investments & Valuation:** Supports mutual funds, stocks/ETFs, FDs (cumulative & payout), PPF, manual valuations, and private loans given. End-of-day bulk price feeds (**AMFI NAV** + **NSE/BSE UDiFF bhavcopy**) that never disclose individual holdings, CAMS/KFintech CAS parser, and a pure-Dart Newton-Raphson + bisection **XIRR** solver.
- **Financial Statements & Exports:** Income & Expenditure, Balance Sheet, Cash Flow, Net-Worth Change split (`Saved + Market + Other`), Spending Analysis (with like-for-like partial-period comparisons), Budgets, and formula-safe **CSV/XLSX** report exports.
- **Optional Privacy-Masked AI:** Works 100% offline with AI switched off. When opted in (user-supplied API key in secure storage), every payload passes through a tested PII **MaskingService** (stripping account/card numbers, UPI IDs, phone numbers, emails, and names) with an explicit *"what gets sent"* preview dialog before any network call. AI only returns layout pointers, category suggestions, or narrative phrasing—**every financial number is computed locally in Dart**.

---

## Architecture

```mermaid
flowchart TD
    UI["UI (lib/app — Material 3; Phase H Figma UI next)"] --> P["Riverpod Providers (no codegen)"]
    P --> S["Domain & Application Services"]
    S --> R["Repositories"] --> DB[("Encrypted SQLite via Drift + SQLite3MultipleCiphers")]
    S --> AD["Adapters: PDF (PDFium), CSV/XLSX, Secure KeyStore, AMFI/NSE Prices, Optional Masked AI"]
```

- `lib/core/` — `Money`, `Units`/`UnitPrice`, `LocalDate` & Indian Financial Year (`Apr–Mar`) helpers, encrypted `AppDatabase` (30 tables), `KeyStore`/`SecretStore`, AES-256-GCM encrypted file store.
- `lib/features/` — Clean vertical slices (`personal`, `imports`, `rules`, `recurring`, `investments`, `budgets`, `networth`, `reports`, `ai`, `backup`, `settings`) with **94 pure-Dart domain files** (zero Flutter/Drift/HTTP imports).
- `lib/app/` — Responsive Material 3 tablet + phone UI (`NavigationRail` on wide screens, `NavigationBar` on phones, `fl_chart` charts).
- `tool/` — Deterministic 5-year synthetic Demo Kit generator (`tool/generate_demo_bundle.dart`).

---

## How We Built It with Claude Code

This project was architected and engineered using **Claude Code** with a structured **Lead / Builder workflow** defined in [`AGENTS.md`](AGENTS.md):

1. **Specification-Driven Task Cards:** Claude Opus acted as Lead to design database schemas, enforce strict finance/privacy invariants, write concrete task cards, and perform fresh-session code reviews with sabotage checks.
2. **Isolated Git Worktrees & Subagents:** Builder subagents implemented one scoped task card at a time inside isolated `git worktree` checkouts, running full formatting, static analysis, and unit/widget test verification before review.
3. **Unattended Verification & Tablet QA:** A custom headless CLI loop (`claude -p --output-format stream-json --resume`) carried multi-card sprints across session windows, and Claude Code drove live end-to-end verification on an Android tablet over `adb`.

---

## Building & Testing Locally

Requires **Flutter 3.47.5 / Dart 3.13.4** and **JDK 17** (see [`docs/TECH_STACK.md`](docs/TECH_STACK.md)).

```powershell
flutter pub get
dart run build_runner build --delete-conflicting-outputs
dart format lib test tool
flutter analyze
flutter test
# Or run all checks together:
powershell -ExecutionPolicy Bypass -File .\tools\check.ps1
```

To generate a fresh 5-year synthetic Demo Kit locally:
```powershell
flutter test tool/generate_demo_bundle.dart --dart-define=DEMO_OUT=..\pfm-demo-kit
```

To build a release APK, copy `android/key.properties.example` to `android/key.properties` pointing to your keystore (never commit `key.properties` or keystores) and run:
```powershell
flutter build apk --release
```

---

## Documentation

| Document | Purpose |
|---|---|
| [`AGENTS.md`](AGENTS.md) | Finance, privacy, architecture & Claude Code Lead/Builder engineering rules |
| [`docs/PLAN.md`](docs/PLAN.md) | Product architecture, domain model, import pipeline, and roadmap |
| [`docs/DATABASE.md`](docs/DATABASE.md) | 30-table encrypted SQLite schema and invariants |
| [`docs/DEMO_KIT.md`](docs/DEMO_KIT.md) | 5-year synthetic Demo Kit generation and walkthrough guide |
| [`docs/BACKUP_FORMAT.md`](docs/BACKUP_FORMAT.md) | AES-256-GCM `.embk` encrypted backup specification |
| [`docs/TECH_STACK.md`](docs/TECH_STACK.md) | Pinned dependencies, encryption hook, and EOD price feeds |
| [`docs/PLATFORM_NOTES.md`](docs/PLATFORM_NOTES.md) | Android & iOS platform integration details |
