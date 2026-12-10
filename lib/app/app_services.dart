import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/common/clock.dart';
import '../core/common/id_generator.dart';
import '../core/database/app_database.dart';
import '../core/database/database_opener.dart';
import '../core/files/encrypted_file_store.dart';
import '../core/security/key_store.dart';
import '../core/security/secret_store.dart';
import '../features/backup/backup_service.dart';
import '../features/imports/data/import_repository.dart';
import '../features/imports/data/import_suggestions.dart';
import '../features/imports/domain/bank_profile.dart';
import '../features/imports/domain/import_gate.dart';
import '../features/imports/services/coverage.dart';
import '../features/imports/services/import_service.dart';
import '../features/investments/data/default_instrument_categories.dart';
import '../features/personal/data/category_repository.dart';
import '../features/personal/data/personal_repository.dart';
import '../features/personal/domain/models.dart';
import '../features/personal/services/attachment_service.dart';
import '../features/settings/data/settings_repository.dart';
import 'device_files.dart';
import 'incoming_files.dart';

export 'import_actions.dart';

final class AppServices {
  AppServices({
    required this.database,
    required this.encryptedFiles,
    required this.personal,
    required this.categories,
    required this.attachments,
    required this.settings,
    required this.backups,
    required this.clock,
    required this.platformFiles,
    required this.secrets,
    ImportService? imports,
  }) : imports =
           imports ??
           ImportService(
             database,
             clock: clock,
             ids: const UuidGenerator(),
             secrets: secrets,
           );

  final AppDatabase database;
  final EncryptedFileStore encryptedFiles;
  final PersonalRepository personal;
  final CategoryRepository categories;
  final AttachmentService attachments;
  final SettingsRepository settings;
  final BackupService backups;
  final Clock clock;
  final AppFiles platformFiles;
  final SecretStore secrets;
  final ImportService imports;

  static Future<AppServices> open() async {
    await pdfrxFlutterInitialize();
    final directory = await getApplicationSupportDirectory();
    final keys = SecureKeyStore();
    final secrets = SecureSecretStore();
    final database = await AppDatabaseOpener.open(
      file: File(p.join(directory.path, 'ledger.db')),
      keyStore: keys,
    );
    try {
      const clock = SystemClock();
      const ids = UuidGenerator();
      final encrypted = EncryptedFileStore(
        directory: Directory(p.join(directory.path, 'receipts')),
        keyStore: keys,
      );
      await encrypted.initialize();
      final personal = PersonalRepository(
        database: database,
        clock: clock,
        ids: ids,
      );
      final categories = CategoryRepository(
        database: database,
        clock: clock,
        ids: ids,
      );
      await categories.seedCategories();
      await seedInstrumentCategories(database);
      return AppServices(
        database: database,
        encryptedFiles: encrypted,
        personal: personal,
        categories: categories,
        clock: clock,
        attachments: AttachmentService(
          database: database,
          files: encrypted,
          clock: clock,
          ids: ids,
        ),
        settings: SettingsRepository(database),
        backups: BackupService(database: database, files: encrypted),
        platformFiles: AppFiles(),
        secrets: secrets,
        imports: ImportService(
          database,
          clock: clock,
          ids: ids,
          secrets: secrets,
        ),
      );
    } catch (_) {
      await database.close();
      rethrow;
    }
  }
}

final servicesProvider = FutureProvider<AppServices>((ref) async {
  final services = await AppServices.open();
  if (!ref.mounted) {
    await services.database.close();
    throw StateError('Application closed during startup.');
  }
  ref.onDispose(() => unawaited(services.database.close()));
  return services;
});

final snapshotProvider = FutureProvider<OverviewSnapshot>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  return services.database.transaction(() async {
    final accounts = await services.personal.accounts();
    final categories = await services.categories.categories();
    final entries = <LedgerTransaction>[];
    for (var offset = 0; ; offset += 500) {
      final page = await services.personal.transactions(
        limit: 500,
        offset: offset,
      );
      entries.addAll(page);
      if (page.length < 500) break;
    }
    return OverviewSnapshot(accounts, categories, entries);
  });
});

final class OverviewSnapshot {
  OverviewSnapshot(this.accounts, this.categories, this.entries);
  final List<Account> accounts;
  final List<Category> categories;
  final List<LedgerTransaction> entries;
  String accountName(String id) => accounts.firstWhere((a) => a.id == id).name;
  String categoryName(String? id) => id == null
      ? 'Uncategorized'
      : categories.firstWhere((c) => c.id == id).name;
}

typedef GateEvaluationArgs = ({
  String batchId,
  bool setOpeningFromStatement,
  bool acceptIncomplete,
});

final importServiceProvider = FutureProvider<ImportService>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  return services.imports;
});

final importBatchesProvider =
    FutureProvider.family<List<ImportBatchSummary>, String>((
      ref,
      accountId,
    ) async {
      final imports = await ref.watch(importServiceProvider.future);
      return imports.batches(accountId);
    });

final importDraftProvider = FutureProvider.family<StagedDraft, String>((
  ref,
  batchId,
) async {
  final imports = await ref.watch(importServiceProvider.future);
  return imports.draft(batchId);
});

final importSuggestionsProvider =
    FutureProvider.family<ImportSuggestions, String>((ref, batchId) async {
      final imports = await ref.watch(importServiceProvider.future);
      return imports.suggestions(batchId);
    });

final importEvaluationProvider =
    FutureProvider.family<GateOutcome, GateEvaluationArgs>((ref, args) async {
      final imports = await ref.watch(importServiceProvider.future);
      return imports.evaluate(
        args.batchId,
        setOpeningFromStatement: args.setOpeningFromStatement,
        acceptIncomplete: args.acceptIncomplete,
      );
    });

final importCoverageProvider = FutureProvider<CoverageGrid>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  final imports = await ref.watch(importServiceProvider.future);
  return imports.coverageGrid(today: services.clock.today());
});

final bankProfilesProvider = FutureProvider<List<BankProfile>>((ref) async {
  final imports = await ref.watch(importServiceProvider.future);
  return imports.activeProfiles();
});

final rememberedPasswordProvider = FutureProvider.family<bool, String>((
  ref,
  profileId,
) async {
  final imports = await ref.watch(importServiceProvider.future);
  return imports.hasRememberedPassword(profileId);
});

/// Files opened in or shared to the app; only Android has the native channel.
final incomingFilesProvider = Provider<IncomingFiles>(
  (ref) => !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? ChannelIncomingFiles()
      : const NoIncomingFiles(),
);

/// Holds the received file until the user continues with it or dismisses it.
/// `base`, not `final`, so tests can preset it with a subclass.
base class ReceivedFileNotifier extends Notifier<IncomingFile?> {
  @override
  IncomingFile? build() => null;

  /// Replaces the waiting file; null drops it.
  void set(IncomingFile? file) => state = file;
}

final receivedFileProvider =
    NotifierProvider<ReceivedFileNotifier, IncomingFile?>(
      ReceivedFileNotifier.new,
    );
