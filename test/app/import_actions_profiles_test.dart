import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _csv =
    'Statement Period,01/04/2026 to 30/04/2026\n'
    'Opening Balance,1000.00\n'
    'Closing Balance,850.00\n'
    'Date,Narration,Debit,Credit,Balance\n'
    '05/04/2026,GROCERY MART,200.00,,800.00\n'
    '12/04/2026,REFUND CAFE,,50.00,850.00\n';

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late Account bank;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('actions-profiles-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 10, 30));
    final ids = SequentialIdGenerator();
    final encrypted = EncryptedFileStore(
      directory: Directory('${directory.path}/receipts'),
      keyStore: InMemoryKeyStore(),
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
    bank = await personal.createAccount(
      name: 'My bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 4, 1),
      openingBalance: const Money(100000),
    );
    services = AppServices(
      database: database,
      encryptedFiles: encrypted,
      personal: personal,
      categories: categories,
      clock: clock,
      platformFiles: AppFiles(),
      secrets: InMemorySecretStore(),
      attachments: AttachmentService(
        database: database,
        files: encrypted,
        clock: clock,
        ids: ids,
      ),
      settings: SettingsRepository(database),
      backups: BackupService(database: database, files: encrypted),
    );
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  test(
    'stageWithMapping with a profile name refreshes bankProfilesProvider',
    () async {
      final container = ProviderContainer(
        overrides: [servicesProvider.overrideWith((ref) async => services)],
      );
      addTearDown(container.dispose);
      // Keep the provider alive so a missing invalidation leaves it stale.
      final subscription = container.listen(bankProfilesProvider, (_, _) {});
      addTearDown(subscription.close);
      expect(await container.read(bankProfilesProvider.future), isEmpty);

      final actions = container.read(importActionsProvider);
      final intake = await actions.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode(_csv)),
        sourceName: 'april.csv',
      );
      await actions.stageWithMapping(
        accountId: bank.id,
        mapping: (intake as IntakeNeedsMapping).suggested!,
        statementType: StatementType.bank,
        saveAsProfileName: 'Synth Bank CSV',
      );

      final profiles = await container.read(bankProfilesProvider.future);
      expect([for (final p in profiles) p.name], ['Synth Bank CSV']);
    },
  );
}
