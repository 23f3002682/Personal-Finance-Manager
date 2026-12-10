# AGENTS.md — Engineering Rules for AI Agents

Every AI agent working on **Personal Finance Manager (PFM)** reads this file before making changes.

---

## 1. What This Project Is

**Personal Finance Manager** is a private, local-first personal finance and net-worth app built in Flutter for Android tablets and phones (shared iOS codebase). It covers monthly income, expenses, credit cards, loans, investments, budgets, net worth, financial statements, encrypted backups, and optional privacy-masked AI assistance.

---

## 2. Lead / Builder Workflow (Claude Code)

Work is split into two strict roles so implementation stays clean, scoped, and auditable:

- **Lead (Claude Opus):** Owns architecture, schema design, task cards, code review, sabotage checks, and merges. Makes every design decision before handing a card over.
- **Builder (Claude Sonnet / Opus subagent):** Implements one scoped task card at a time inside an isolated `git worktree`, writing domain/repository/widget tests first. Never makes unapproved changes to schema, money rules, privacy rules, or dependencies.

---

## 3. Verification Commands

```powershell
flutter pub get
dart run build_runner build --delete-conflicting-outputs
dart format lib test tool
flutter analyze            # must report: No issues found
flutter test               # must be all green (4,900+ tests)
.\tools\check.ps1          # runs all of the above (macOS/Linux: tools/check.sh)
```

- `*.g.dart` files are generated—never edit them by hand.
- Run `.\tools\supply_chain_check.ps1` before any dependency change.

---

## 4. Non-Negotiable Finance Rules

1. **Money is integer paise** (`lib/core/money/`). Never use `double` for currency, rates times amounts, or totals. Rounding is explicit and tested.
2. **Financial dates are `LocalDate`** (`YYYY-MM-DD`, no timezone). Audit timestamps are UTC `DateTime`.
3. **Ledger amounts are always positive**, paired with an explicit `direction` (`debit` / `credit`).
4. **Totals are calculated from records, never stored and hand-updated.** Snapshots can always be rebuilt.
5. **Multi-row writes execute atomically** in one database transaction.
6. **Imported data is immutable evidence** kept separately from user edits and categorisation.
7. **No import commits unless it reconciles** (`opening + credits − debits = closing`), or the user explicitly accepts it as incomplete.
8. **Duplicate and transfer-match logic only suggests**—never auto-deletes or auto-merges user records.
9. **Own-account transfers, card bill payments, and investment purchases are never double-counted as spending.**
10. **Financial year defaults to India (`April–March`)**; calendar year is always available.

---

## 5. Privacy and Security Rules

1. Financial data, statement text, passwords, API keys, and account numbers **never appear in logs, crash reports, test snapshots, or commits**.
2. **Real statements never go into the repo.** Only synthetic fixtures live in `test/fixtures/synthetic/`.
3. User-supplied API keys and remembered PDF passwords are stored only through OS secure storage (`SecretStore`), never hard-coded or committed.
4. **Anything sent to optional AI passes through `MaskingService` first** (stripping account/card numbers, UPI IDs, phone numbers, emails, and names) with an on-screen preview before sending.
5. The app works **100% offline with AI switched off**.
6. Never silently regenerate an encryption key for existing data.

---

## 6. Architecture & Testing Rules

```
UI (lib/app) → Riverpod providers → services → repositories → Drift (encrypted SQLite)
                                      └→ adapters (PDF, CSV/XLSX, prices, secure storage, optional AI)
```

- `domain/` folders are **plain Dart**: zero Flutter, Drift, or HTTP imports.
- Widgets contain no business logic or financial calculations.
- Every domain function and repository method has unit tests including edge cases (zero, leap years, FY boundaries, rounding, duplicates).
- Never delete, skip, or weaken tests to make the suite pass.
