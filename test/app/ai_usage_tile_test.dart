import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_category_suggestions_screen.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/ai_usage_tile.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/data/counting_ai_client.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _testKey = 'test-key-not-real';

void main() {
  late Directory directory;
  late AppDatabase database;
  late InMemorySecretStore secrets;
  late AppServices services;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ai-usage-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(
      DateTime.utc(2026, 11, 24, 9),
      today: LocalDate(2026, 11, 24),
    );
    final ids = SequentialIdGenerator();
    final encrypted = EncryptedFileStore(
      directory: Directory('${directory.path}/receipts'),
      keyStore: InMemoryKeyStore(),
    );
    await encrypted.initialize();
    secrets = InMemorySecretStore();
    services = AppServices(
      database: database,
      encryptedFiles: encrypted,
      personal: PersonalRepository(database: database, clock: clock, ids: ids),
      categories: CategoryRepository(
        database: database,
        clock: clock,
        ids: ids,
      ),
      clock: clock,
      platformFiles: AppFiles(),
      secrets: secrets,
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

  test('aiClientProvider wraps the client in CountingAiClient', () async {
    final container = ProviderContainer(
      overrides: [servicesProvider.overrideWith((ref) async => services)],
    );
    addTearDown(container.dispose);
    await secrets.write(SecretNames.geminiApiKey, _testKey);
    await services.settings.setAiEnabled(true);

    expect(
      await container.read(aiClientProvider.future),
      isA<CountingAiClient>(),
    );
  });

  test('aiCallsThisMonthProvider reads the counter for today', () async {
    final container = ProviderContainer(
      overrides: [servicesProvider.overrideWith((ref) async => services)],
    );
    addTearDown(container.dispose);
    await services.settings.recordAiCall(LocalDate(2026, 11, 2));
    await services.settings.recordAiCall(LocalDate(2026, 10, 31));
    await services.settings.recordAiCall(LocalDate(2026, 11, 3));

    // October's call reset the counter; November restarted at 1.
    expect(await container.read(aiCallsThisMonthProvider.future), 1);
  });

  Future<void> pumpTile(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          servicesProvider.overrideWith((ref) async => services),
          aiClientProvider.overrideWith((ref) async => null),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Padding(padding: EdgeInsets.all(20), child: AiUsageTile()),
          ),
        ),
      ),
    );
  }

  for (final (name, size) in [
    ('tablet', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    testWidgets('$name: shows the count and opens the debug screen', (
      tester,
    ) async {
      await tester.runAsync(
        () => services.settings.recordAiCall(LocalDate(2026, 11, 1)),
      );
      await pumpTile(tester, size);
      expect(find.text('AI calls this month: …'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('AI calls this month: 1'), findsOneWidget);

      await tester.tap(find.text('Category suggestions'));
      await tester.pumpAndSettle();

      expect(find.byType(AiCategorySuggestionsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a broken counter row shows unavailable', (tester) async {
    await tester.runAsync(() => services.settings.write('aiCallCount', []));
    await pumpTile(tester, const Size(390, 844));
    await tester.pumpAndSettle();
    expect(find.text('AI calls this month: unavailable'), findsOneWidget);
  });
}
