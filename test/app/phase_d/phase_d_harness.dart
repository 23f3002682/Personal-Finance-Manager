import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/phase_d/phase_d_providers.dart';
import 'package:expense_manager/app/phase_d/phase_d_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/income/data/income_source_repository.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Today in every Phase D widget test.
final phaseDToday = LocalDate(2026, 11, 17);

/// In-memory app with the real services and a fixed clock.
final class PhaseDHarness {
  PhaseDHarness._(this.directory, this.db, this.clock, this.ids, this.services)
    : personal = services.personal,
      rules = RuleRepository(db, clock: clock, ids: ids),
      sources = IncomeSourceRepository(db, ids: ids),
      schedules = RecurringRepository(db, clock: clock, ids: ids),
      writer = ImportedLedgerWriter(db, clock: clock, ids: ids);

  final Directory directory;
  final AppDatabase db;
  final FixedClock clock;
  final IdGenerator ids;
  final AppServices services;
  final PersonalRepository personal;
  final RuleRepository rules;
  final IncomeSourceRepository sources;
  final RecurringRepository schedules;
  final ImportedLedgerWriter writer;
  late Account bank;

  /// Builds the app on a temp folder; call from `setUp`.
  static Future<PhaseDHarness> create() async {
    final directory = await Directory.systemTemp.createTemp('phase-d-ui-');
    final db = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 11, 17, 9), today: phaseDToday);
    final ids = SequentialIdGenerator(prefix: 'seed');
    final files = EncryptedFileStore(
      directory: Directory('${directory.path}/receipts'),
      keyStore: InMemoryKeyStore(),
    );
    await files.initialize();
    final personal = PersonalRepository(database: db, clock: clock, ids: ids);
    final categories = CategoryRepository(database: db, clock: clock, ids: ids);
    await categories.seedCategories();
    final services = AppServices(
      database: db,
      encryptedFiles: files,
      personal: personal,
      categories: categories,
      attachments: AttachmentService(
        database: db,
        files: files,
        clock: clock,
        ids: ids,
      ),
      settings: SettingsRepository(db),
      backups: BackupService(database: db, files: files),
      clock: clock,
      platformFiles: AppFiles(),
      secrets: InMemorySecretStore(),
    );
    final harness = PhaseDHarness._(directory, db, clock, ids, services);
    harness.bank = await personal.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 1, 1),
    );
    return harness;
  }

  Future<void> dispose() async {
    await db.close();
    await directory.delete(recursive: true);
  }

  /// Imports [rows] (date, amount, direction, narration) into the bank as one
  /// committed batch; returns the entry ids.
  Future<List<String>> importRows(
    List<(LocalDate, Money, EntryDirection, String)> rows,
  ) async {
    await (db.update(db.accounts)..where((t) => t.id.equals(bank.id))).write(
      const AccountsCompanion(tracking: Value('statement')),
    );
    final batchId = ids.newId();
    await db
        .into(db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: batchId,
            accountId: bank.id,
            fileHash: 'hash-$batchId',
            createdAt: clock.nowUtc().toIso8601String(),
          ),
        );
    final entryIds = [
      for (final (date, amount, direction, narration) in rows)
        (await writer.insertImported(
          batchId: batchId,
          accountId: bank.id,
          date: date,
          amount: amount,
          direction: direction,
          narration: narration,
        )).id,
    ];
    await (db.update(
      db.importBatches,
    )..where((t) => t.id.equals(batchId))).write(
      ImportBatchesCompanion(
        status: const Value('committed'),
        reconcileStatus: const Value('reconciled'),
        committedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
    return entryIds;
  }

  /// The app wrapped in a scope with the real services and test ids.
  Widget app(Widget home) => ProviderScope(
    overrides: [
      servicesProvider.overrideWith((ref) async => services),
      phaseDIdsProvider.overrideWithValue(SequentialIdGenerator(prefix: 'ui')),
    ],
    child: MaterialApp(home: home),
  );

  /// Shows [PhaseDScreen] at [size] and opens [tab] when given.
  Future<void> pumpScreen(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    String? tab,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(const PhaseDScreen()));
    await tester.pumpAndSettle();
    if (tab != null) await openTab(tester, tab);
  }
}

/// Taps the tab labelled [label] (scrolling the tab bar when needed).
Future<void> openTab(WidgetTester tester, String label) =>
    tapIt(tester, find.widgetWithText(Tab, label));

/// Taps [finder] (scrolling it into view only when it is not on screen, so a
/// tab's page is not shifted sideways) and settles.
Future<void> tapIt(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Opens the dropdown of [T] labelled [label] and picks [option].
Future<void> pick<T>(WidgetTester tester, String label, String option) async {
  await tapIt(tester, find.widgetWithText(DropdownButtonFormField<T>, label));
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}
