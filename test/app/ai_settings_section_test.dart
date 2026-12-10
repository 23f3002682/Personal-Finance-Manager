import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/ai_settings_section.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/settings_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_ai_client.dart';

const _testKey = 'test-key-not-real';

void main() {
  late Directory directory;
  late AppDatabase database;
  late InMemorySecretStore secrets;
  late AppServices services;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ai-settings-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 10, 30));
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

  void assertKeyNotInWidgetTree(WidgetTester tester, String secret) {
    for (final widget in tester.allWidgets) {
      if (widget is Text) {
        expect(widget.data ?? '', isNot(contains(secret)));
        expect(widget.textSpan?.toPlainText() ?? '', isNot(contains(secret)));
      } else if (widget is RichText) {
        expect(widget.text.toPlainText(), isNot(contains(secret)));
      } else if (widget is EditableText) {
        expect(widget.controller.text, isNot(contains(secret)));
      }
    }
  }

  Future<void> pumpSection(
    WidgetTester tester, {
    required Size size,
    AiClient? fakeClient,
  }) async {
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
          if (fakeClient != null)
            aiClientProvider.overrideWith((ref) async => fakeClient),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: AiSettingsSection(services: services),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('aiClientProvider', () {
    test('returns null when disabled or when key is missing, and non-null when enabled with key', () async {
      final container = ProviderContainer(
        overrides: [servicesProvider.overrideWith((ref) async => services)],
      );
      addTearDown(container.dispose);

      // Disabled and no key -> null
      expect(await container.read(aiClientProvider.future), isNull);

      // Disabled with key -> still null
      await secrets.write(SecretNames.geminiApiKey, _testKey);
      container.invalidate(aiClientProvider);
      expect(await container.read(aiClientProvider.future), isNull);

      // Enabled without key -> null
      await secrets.delete(SecretNames.geminiApiKey);
      await services.settings.setAiEnabled(true);
      container.invalidate(aiClientProvider);
      expect(await container.read(aiClientProvider.future), isNull);

      // Enabled with blank key -> null
      await secrets.write(SecretNames.geminiApiKey, '   ');
      container.invalidate(aiClientProvider);
      expect(await container.read(aiClientProvider.future), isNull);

      // Enabled with valid key -> non-null AiClient
      await secrets.write(SecretNames.geminiApiKey, _testKey);
      container.invalidate(aiClientProvider);
      expect(await container.read(aiClientProvider.future), isA<AiClient>());
    });
  });

  for (final entry in <String, Size>{
    'tablet': const Size(1280, 800),
    'phone': const Size(390, 844),
  }.entries) {
    testWidgets(
      'save, hide key, load models, select model, remove (${entry.key})',
      (tester) async {
        final fake = FakeAiClient(
          modelResults: [
            ['gemini-2.5-flash', 'gemini-2.5-pro'],
          ],
        );
        await pumpSection(tester, size: entry.value, fakeClient: fake);

        expect(find.text('AI (optional)'), findsOneWidget);
        expect(
          find.text(
            'Only masked text is sent, and only when you confirm it. Your key stays on this device.',
          ),
          findsOneWidget,
        );
        expect(find.text('Choose a model'), findsOneWidget);

        // Toggle switch on
        await tester.tap(find.text('Use Gemini to read statement layouts'));
        await tester.pumpAndSettle();
        expect(await services.settings.aiEnabled(), isTrue);

        // Save key -> field cleared, "Key saved", key never in widget tree
        await tester.enterText(find.byType(TextField), _testKey);
        await tester.tap(find.text('Save key'));
        await tester.pumpAndSettle();

        expect(await secrets.read(SecretNames.geminiApiKey), _testKey);
        expect(find.text('Key saved'), findsOneWidget);
        expect(find.text('Replace'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);
        assertKeyNotInWidgetTree(tester, _testKey);

        // Load models and pick one
        await tester.tap(find.text('Check key and load models'));
        await tester.pumpAndSettle();
        expect(fake.listModelsCallCount, 1);

        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('gemini-2.5-flash').last);
        await tester.pumpAndSettle();
        expect(await services.settings.aiModel(), 'gemini-2.5-flash');

        // Remove deletes key and clears model
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(await secrets.read(SecretNames.geminiApiKey), isNull);
        expect(await services.settings.aiModel(), isNull);
        expect(find.text('Key saved'), findsNothing);
        expect(find.text('Choose a model'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'reopening Settings with stored key shows Key saved without key text',
    (tester) async {
      await secrets.write(SecretNames.geminiApiKey, _testKey);
      await services.settings.setAiEnabled(true);
      await services.settings.setAiModel('gemini-2.5-pro');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(home: SettingsScreen(services: services)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('gemini-2.5-pro'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('AI (optional)'), findsOneWidget);
      expect(find.text('Key saved'), findsOneWidget);
      expect(find.text('gemini-2.5-pro'), findsOneWidget);
      assertKeyNotInWidgetTree(tester, _testKey);
    },
  );

  testWidgets('Check key shows exact fixed message for every AiErrorCode', (
    tester,
  ) async {
    final fake = FakeAiClient();
    for (final code in AiErrorCode.values) {
      fake.enqueueModelsError(AiException(code));
    }

    await pumpSection(tester, size: const Size(390, 844), fakeClient: fake);

    for (final code in AiErrorCode.values) {
      await tester.tap(find.text('Check key and load models'));
      await tester.pumpAndSettle();
      expect(find.text(aiErrorMessage(code)), findsOneWidget);
    }
  });
}
