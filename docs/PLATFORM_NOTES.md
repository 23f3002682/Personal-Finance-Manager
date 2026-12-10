# Platform notes

## Android (primary target)

- Target device: **Samsung Galaxy Tab S8+** (Android 12+). Every screen must also work at
  phone size (D-019). Application ID `com.sahdev.pfm`, label
  "Personal Finance Manager", minSdk 26 (B-01, D-018/D-022).
- Shared Flutter UI/domain/persistence code; no server or Android-only business logic.
- DB/receipt keys use `flutter_secure_storage`; app startup opens exactly one encrypted
  database and file store in the app support directory. Nothing falls back to plaintext.
- OS auto-backup is disabled. Legacy backup rules and Android 12+ cloud/device-transfer
  rules exclude app-private data because keys are device-bound. Users move data with
  their passphrase-encrypted `.embk` backups instead.
- Receipt files use the system file picker; camera uses `image_picker`. No broad storage,
  SMS, notification-reading or bank-login permissions were added.
- The main manifest declares `android.permission.INTERNET`, used only for the Gemini host (`generativelanguage.googleapis.com`, D-045).
- Debug/profile builds install as `com.sahdev.pfm.dev` ("PFM (dev)" / "PFM (profile)");
  release builds install as `com.sahdev.pfm` ("Personal Finance Manager") and require
  `android/key.properties` (D-024). The real app is updated only via
  `flutter build apk --release` + `adb install -r` after a fresh `.embk` export;
  `run-as` inspection only works on the debug (`.dev`) build.
- Debug APK built and verified on the Tab S8+ (Android 16) on 2026-11-15; the
  on-device smoke test is `integration_test/device_smoke_test.dart` (run with
  `flutter test integration_test/device_smoke_test.dart -d <device-serial> --no-uninstall`).
- File-picker v13 uses `FilePicker.pickFile()` / `saveFile()` (static API) and streamed,
  size-bounded file reads. Widget tests inject the small `AppFiles` adapter; native dialogs,
  cancellation, URI access and camera permission UX still need a real Android test.

### "Open with" / "Share" intake (TASK-036, D-033, D-046)

- `MainActivity` has two extra intent filters: `VIEW` (scheme `content` only) and `SEND`, both
  `DEFAULT` category, for `application/pdf`, `text/csv`, `text/comma-separated-values`,
  `application/vnd.openxmlformats-officedocument.spreadsheetml.sheet` and
  `application/vnd.ms-excel`. No `BROWSABLE`, no `file` scheme, no `SEND_MULTIPLE`, no wildcard.
- Channel `pfm/incoming_file` (a `MethodChannel`, no plugin). Native keeps one pending
  `content://` Uri (a newer one replaces it; other schemes are ignored) and replaces the
  consumed intent, so re-creation does not deliver the file twice. Native → Dart `incoming`
  (no arguments) when a file arrives while running. Dart → native `takePending`: `null` when
  nothing is pending, else `{bytes: Uint8List, name: String, mime: String?}` read once on a
  background thread (name cut to 255 characters), or error code `too_large` (over 30 MiB) /
  `unreadable`. Nothing is written to storage, no persistable Uri permission, nothing logged.
- Dart side: `lib/app/incoming_files.dart` (`ChannelIncomingFiles` on Android, `NoIncomingFiles`
  elsewhere). The shell takes the file once services are ready and opens the Import tab; the
  file type is decided by `sniffSource` on the bytes, never by the MIME type or the name.
- iOS later: a document-types / "Open in" declaration (`CFBundleDocumentTypes`,
  `LSSupportsOpeningDocumentsInPlace` off) or a share extension, plus the same channel
  contract from `AppDelegate`/`SceneDelegate` (`application(_:open:options:)`). Until then
  iOS uses `NoIncomingFiles`.

## iOS (shared-code target, Later — D-027)

- Built on GitHub Actions (macOS) as an unsigned `.ipa` by `.github/workflows/ios-unsigned.yml`,
  triggered from the GitHub **Actions** tab (**Run workflow**) or by pushing a `phase-*` tag
  (artifact kept 14 days). Sideloading (B-05) and the read-only iPhone companion are **Later**
  (D-027); no App Store release is planned.
- One unsigned iOS CI build has run green (2026-11-15, B-04); nothing has run on an iPhone
  or simulator yet.
- Camera purpose string is present. Keychain uses `first_unlock_this_device`.
- Native file picker, camera, PDFium, SQLite3MultipleCiphers and Keychain behavior still need
  device checks when iPhone support is picked up (Later, D-027).
- **Before relying on an iPhone build, exclude sensitive Application Support files from
  iCloud/device backup using the native backup-exclusion resource flag and test it.
  Current iOS configuration is not privacy-approved.**
- Bundle id `com.sahdev.pfm`, `CFBundleName` `PFM`, display name "Personal Finance Manager"
  (B-01, B-09). Sideloadly may re-sign it under a different id; that is fine.

## Current debug-UI limits (the final UI comes in Phase H)

- Three destinations: Overview, Transactions, Import. Import explains that its workflow is
  not implemented yet (Phase C). The debug UI has no merchant/note fields, no category
  type picker, and no investment screens yet.
- Transaction lists display 50 at a time, with search/account/category/type/date filters.
  The initial simple overview loads one logical ledger snapshot (repository paging in
  500-row chunks). Optimize this with SQL aggregates only if profiling warrants it (the report
  engine, F-03, is the natural place).
- Receipt preview supports images and PDFs. OCR and automatic receipt extraction are out
  of scope. Files are capped at 10 MiB and not written as plaintext for previews.
- Backup/restore is exclusive while its screen is busy; no concurrent UI ledger editing
  or file cleanup is permitted. Restores replace the entire dataset, never merge it.
  Format/size limits are in `BACKUP_FORMAT.md` and displayed in Settings.
- A failed database unlock never resets keys or deletes data. Restore to a fresh working
  install is supported; recovering inaccessible device keys is not.
