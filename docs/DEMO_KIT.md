# Demo Kit (D-063 a)

An offline generator that writes a **synthetic** encrypted backup plus a matching sample bank statement, for the Dec 10 MVP demo. No seed or demo code lives in `lib/`.

## Generate

```powershell
flutter test tool/generate_demo_bundle.dart --dart-define=DEMO_OUT=C:\Users\<you>\Desktop\pfm-demo-kit
```

- It is a `flutter_test` entry (the backup service needs Flutter plugins, so `dart run` cannot load it). It is **not** under `test/`, so `check.ps1` never runs it.
- **Output folder rule:** `DEMO_OUT` must be missing or empty, and **outside the repo**. The generator refuses anything else and never overwrites or deletes a file.
- **Never commit the output.**
- Code: `tool/demo_bundle/demo_bundle.dart`; tests: `test/tool/demo_bundle_test.dart`.

## What you get

| File | Content |
|---|---|
| `demo_5yr_portfolio.embk` | Encrypted backup of 68 months of invented history (2021-04 … 2026-11): ledger, imports, rules, recurring, tags, budgets, investments. The app's restore picker accepts only `.embk`. |
| `sample_bank_statement_2026-12.csv` / `.pdf` | Six invented rows, 2026-12-01 … 2026-12-05, for the account **Primary Savings (Demo)**. |
| `DEMO_README.txt` | The same facts as below, in plain words. |

## Facts

- Everything is invented, synthetic data: no real person, account, card, ISIN or statement.
- Passphrase: `demo-pfm-2026!` (demo only; never reuse it for real backups).
- **Restore replaces all data.** Restore it only into the **PFM (dev)** app (`com.sahdev.pfm.dev`) or a fresh demo install, **never** into the real app with real data (D-024).
- Steps: copy the `.embk` to the device → Settings → Restore backup → enter the passphrase → Overview/Reports show 2021-04 … 2026-11.
- The sample statement continues exactly from the backup's bank balance, so importing it reconciles. Import **either** the CSV **or** the PDF (importing both shows the duplicate checks). The PDF needs the PDF layout step for its columns, plus the summary labels `Opening Balance`, `Closing Balance`, `Period From` (period start) and `Period To` (period end), so it reconciles.
- Prices are not in backups: holdings are valued from transaction prices and manual valuations; "Refresh prices" will not find these invented codes.
