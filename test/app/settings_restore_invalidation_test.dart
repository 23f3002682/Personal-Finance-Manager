import 'dart:typed_data';

import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/app_invalidation.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/investments/investments_providers.dart';
import 'package:expense_manager/app/reports/monthly_review_providers.dart';
import 'package:expense_manager/app/settings_screen.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/data/ai_insight_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments/investments_harness.dart';

const _passphrase = 'a unique test passphrase';

/// Hands the restore flow a prepared backup instead of opening a file picker.
class _PickFiles extends AppFiles {
  _PickFiles(this.bytes);
  final Uint8List bytes;

  @override
  Future<PickedDocument?> pickBackup() async => PickedDocument(
    name: 'test.embk',
    bytes: bytes,
    mediaType: 'application/octet-stream',
  );
}

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() => h.dispose());

  testWidgets('restoring a backup refreshes already-loaded user-data '
      'providers (SHL-1)', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 16), '120');
    final backup = (await tester.runAsync(
      () => h.services.backups.export(passphrase: _passphrase),
    ))!;
    // Data that exists only after the backup was taken.
    final second = await h.fund(name: 'Second fund', isin: isinFund2);
    await h.holdTenUnits(second);

    final base = h.services;
    final services = AppServices(
      database: base.database,
      encryptedFiles: base.encryptedFiles,
      personal: base.personal,
      categories: base.categories,
      attachments: base.attachments,
      settings: base.settings,
      backups: base.backups,
      clock: base.clock,
      platformFiles: _PickFiles(backup),
      secrets: base.secrets,
    );
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          servicesProvider.overrideWith((ref) async => services),
          investmentIdsProvider.overrideWithValue(
            SequentialIdGenerator(prefix: 'ui'),
          ),
          investmentPriceFeedsProvider.overrideWithValue(
            (clock) => [h.amfiFeed, h.exchangeFeed],
          ),
        ],
        child: MaterialApp(home: SettingsScreen(services: services)),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsScreen)),
    );

    // Populate the long-lived providers before the restore.
    final lookupsBefore = (await tester.runAsync(
      () => container.read(investmentLookupsProvider.future),
    ))!;
    final portfolioBefore = (await tester.runAsync(
      () => container.read(investmentPortfolioProvider.future),
    ))!;
    final coverageBefore = (await tester.runAsync(
      () => container.read(importCoverageProvider.future),
    ))!;
    expect(lookupsBefore.instruments, hasLength(2));

    Future<void> realTap(String label) async {
      final finder = find.text(label);
      await tester.ensureVisible(finder);
      await tester.runAsync(() => tester.tap(finder));
      await tester.pumpAndSettle();
    }

    await realTap('Restore encrypted backup');
    await realTap('Confirm');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Passphrase'),
      _passphrase,
    );
    await tester.runAsync(() => tester.tap(find.text('Continue')));
    for (var i = 0; i < 100; i++) {
      if (find.text('Backup restored successfully.').evaluate().isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Backup restored successfully.'), findsOneWidget);

    final lookupsAfter = (await tester.runAsync(
      () => container.read(investmentLookupsProvider.future),
    ))!;
    final portfolioAfter = (await tester.runAsync(
      () => container.read(investmentPortfolioProvider.future),
    ))!;
    final coverageAfter = (await tester.runAsync(
      () => container.read(importCoverageProvider.future),
    ))!;
    expect(lookupsAfter.instruments, hasLength(1));
    expect(identical(portfolioAfter, portfolioBefore), isFalse);
    expect(identical(coverageAfter, coverageBefore), isFalse);
  });

  /// A container over the harness services, like the running app's.
  ProviderContainer containerOf() {
    final container = ProviderContainer(
      overrides: (h.app(const SizedBox()) as ProviderScope).overrides,
    );
    addTearDown(container.dispose);
    return container;
  }

  testWidgets('restore reloads the AI client when the AI switch differs in '
      'the backup (INV-1)', (tester) async {
    await tester.runAsync(() async {
      await h.services.secrets.write(SecretNames.geminiApiKey, 'synthetic-key');
      await h.services.settings.setAiEnabled(false);
      final backup = await h.services.backups.export(passphrase: _passphrase);
      await h.services.settings.setAiEnabled(true);

      final container = containerOf();
      final sub = container.listen(aiClientProvider, (_, _) {});
      addTearDown(sub.close);
      expect(await container.read(aiClientProvider.future), isNotNull);

      await h.services.backups.restore(bytes: backup, passphrase: _passphrase);
      invalidateAllUserData(container);

      expect(await container.read(aiClientProvider.future), isNull);
    });
  });

  testWidgets('restore reloads a stored AI review that the restore cleared '
      '(F17-1)', (tester) async {
    await tester.runAsync(() async {
      final backup = await h.services.backups.export(passphrase: _passphrase);
      final month = YearMonth(2026, 10);
      await AiInsightRepository(
        h.services.database,
        clock: h.services.clock,
        ids: SequentialIdGenerator(prefix: 'ai'),
      ).replace(
        kind: AiInsightKind.monthlyReview,
        month: month,
        inputHash: 'a' * 64,
        promptVersion: 'v1',
        model: 'gemini-test',
        textOrJson: '{"v":1,"summary":"s","lines":[]}',
      );

      final container = containerOf();
      final sub = container.listen(
        storedMonthlyReviewProvider(month),
        (_, _) {},
      );
      addTearDown(sub.close);
      expect(
        await container.read(storedMonthlyReviewProvider(month).future),
        isNotNull,
      );

      await h.services.backups.restore(bytes: backup, passphrase: _passphrase);
      invalidateAllUserData(container);

      expect(
        await container.read(storedMonthlyReviewProvider(month).future),
        isNull,
      );
    });
  });
}
