# Tech stack (pinned)

`pubspec.lock` (committed) is the real pin; this file is the human-readable record. Version changes need a decision entry (`AGENTS.md` §3, §6).

## Toolchain (this PC, Windows)

| Tool | Version | Notes |
|---|---|---|
| Flutter | **3.47.5** (stable) | `<sdk-root>\flutter`. Pinned; don't upgrade without a decision |
| Dart | **3.13.4** | `environment.sdk: ^3.13.4` |
| Git | 2.56.0 (PortableGit) | `<sdk-root>\git` |
| Android SDK | 36.0.0 (platforms 34 + 36, build-tools 34 + 36) | `<sdk-root>\android-sdk`; `flutter doctor` → ✓ Android toolchain |
| JDK | Eclipse Temurin 17.0.21 | `<sdk-root>\jdk-17` (`JAVA_HOME`, `flutter config --jdk-dir`) |
| Android app config | `minSdk = 26`, id `com.sahdev.pfm` (iOS bundle id the same) | Set in B-01 (D-018, D-022); target device Galaxy Tab S8+, Android 12+ |
| iOS | Unsigned build in GitHub Actions on macOS (B-04); iPhone sideload is **Later** (D-027) | No Mac locally; one unsigned CI build has run green (2026-11-15, B-04); nothing has run on an iPhone |

Visual Studio is not installed and isn't needed (no Windows desktop target).

## Direct dependencies

Status: **used** = imported by app code today · **planned** = kept for a checklist item.

| Package | Constraint | Purpose | Status |
|---|---|---|---|
| flutter_riverpod | ^3.4.3 | State / DI, **no codegen** (D-004) | used |
| drift | ^2.35.0 | SQLite ORM / query layer | used |
| sqlite3 | ^3.7.0 | Native SQLite3MultipleCiphers build hook (encryption) | used |
| flutter_secure_storage | ^11.2.0 | Keystore/Keychain-backed keys (`KeyStore`) | used |
| cryptography | ^2.9.0 | AES-256-GCM, PBKDF2 (backup, file store); no custom crypto | used |
| crypto | ^3.0.7 | SHA-256 hashing | used |
| path, path_provider | ^1.9.1, ^2.1.6 | App directories / paths | used |
| uuid | ^4.6.0 | Entity IDs (`IdGenerator`) | used |
| file_picker | ^13.1.0 | Pick statements, receipts, backup files | used |
| image_picker | ^1.2.3 | Camera/gallery receipts | used |
| pdfrx, pdfrx_engine | ^2.6.5, ^0.6.1 | PDF text + geometry extraction (PDFium) | used |
| csv | ^8.0.0 | CSV statement parsing | used |
| archive | ^4.3.0 | ZIP container reading for XLSX import (D-038) | used |
| xml | ^7.0.1 | XML parsing for XLSX import (D-038) | used |
| http | ^1.6.0 | Gemini REST API calls (D-045) | used |
| share_plus | ^13.3.0 | Share sheet for backups/exports (D-014, H-04/F-06) | planned |

Dev: `drift_dev ^2.35.0`, `build_runner ^2.16.1`, `pdf ^3.13.1` (writes synthetic test PDFs), `flutter_lints ^6.0.0`, `integration_test` (Flutter SDK, D-023).

### Planned additions (each needs a decision entry when added; must support Android and iOS)

`fl_chart` (D-015, F-08) · `local_auth` (H-04) · `flutter_local_notifications` (F-07). Check pub.dev for current versions when adding.

## Price sources (E-00 probe, D-057)

End-of-day bulk files only (D-034), fetched with the existing `http` package; zips read with `archive`. Details and raw probe output: `docs/design/phase-E-price-probe.md`.

| Source | URL pattern | Format |
|---|---|---|
| AMFI latest | `https://portal.amfiindia.com/spages/NAVAll.txt` | `;`, 8 columns, UTF-8, ~14.5k rows |
| AMFI history (range) | `https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx?frmdt=DD-Mon-YYYY&todt=DD-Mon-YYYY` | `;`, 8 columns (other order), ~4.9 MB per 7 days |
| NSE (primary for stocks/ETFs) | `https://nsearchives.nseindia.com/content/cm/BhavCopy_NSE_CM_0_0_0_YYYYMMDD_F_0000.csv.zip` | UDiFF CSV in a zip; 404 on holidays |
| BSE (fallback) | `https://www.bseindia.com/download/BhavCopy/Equity/BhavCopy_BSE_CM_0_0_0_YYYYMMDD_F_0000.CSV` | UDiFF CSV; HTML soft-404 on holidays |

## Encryption setup

SQLite3MultipleCiphers is enabled through `sqlite3` build hooks (`hooks.user_defines.sqlite3.source: sqlite3mc` in `pubspec.yaml`), per Drift's encryption guide, not the old `sqlcipher_flutter_libs` path. Key handling: `docs/DATABASE.md` → Ownership and opening.
