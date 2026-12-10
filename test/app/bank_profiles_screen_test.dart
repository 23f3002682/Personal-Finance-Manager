import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/bank_profiles_screen.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late InMemorySecretStore secrets;
  late BankProfileRepository profiles;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expense-profiles-ui-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 4, 30));
    final ids = SequentialIdGenerator(prefix: 'bp');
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
    secrets = InMemorySecretStore();
    profiles = BankProfileRepository(database, clock: clock, ids: ids);
    services = AppServices(
      database: database,
      encryptedFiles: encrypted,
      personal: personal,
      categories: categories,
      attachments: AttachmentService(
        database: database,
        files: encrypted,
        clock: clock,
        ids: ids,
      ),
      settings: SettingsRepository(database),
      backups: BackupService(database: database, files: encrypted),
      clock: clock,
      platformFiles: AppFiles(),
      secrets: secrets,
      imports: ImportService(
        database,
        clock: clock,
        ids: ids,
        secrets: secrets,
      ),
    );
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'lists active profiles, forgets password and archives with confirmation at phone size',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final pdfLayout = PdfLayout(
        statementType: StatementType.creditCard,
        columns: [
          LayoutColumn(field: LayoutField.date, left: 40, right: 90),
          LayoutColumn(field: LayoutField.narration, left: 100, right: 250),
          LayoutColumn(field: LayoutField.amount, left: 260, right: 320),
        ],
      );
      final cardProf = await profiles.create(
        name: 'My Card PDF',
        statementType: StatementType.creditCard,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: pdfLayout,
      );
      await secrets.write(SecretNames.pdfPassword(cardProf.id), 'secret');

      await profiles.create(
        name: 'Bank CSV',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
        ),
      );
      final archived = await profiles.create(
        name: 'Old Archived',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: PdfLayout(
          statementType: StatementType.bank,
          columns: pdfLayout.columns,
        ),
      );
      await profiles.archive(archived.id);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: const MaterialApp(home: BankProfilesScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('My Card PDF'), findsOneWidget);
      expect(find.text('PDF · Credit card'), findsOneWidget);
      expect(find.text('Bank CSV'), findsOneWidget);
      expect(find.text('CSV · Bank'), findsOneWidget);
      expect(find.text('Old Archived'), findsNothing);

      // Forget password only appears on the profile that has one.
      expect(find.text('Forget password'), findsOneWidget);
      await tap(tester, find.text('Forget password'));
      expect(find.text('Please confirm'), findsOneWidget);
      await tap(tester, find.text('Confirm'));

      expect(find.text('Forget password'), findsNothing);
      expect(
        await services.imports.hasRememberedPassword(cardProf.id),
        isFalse,
      );

      // Archive My Card PDF -> disappears from active list.
      await tap(tester, find.text('Archive').last);
      expect(find.text('Please confirm'), findsOneWidget);
      await tap(tester, find.text('Confirm'));

      expect(find.text('My Card PDF'), findsNothing);
      expect((await profiles.byId(cardProf.id))!.archived, isTrue);
    },
  );
}
