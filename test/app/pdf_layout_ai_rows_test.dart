import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/ai_settings_section.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/pdf_layout_ai_section.dart';
import 'package:expense_manager/app/pdf_layout_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/domain/ai_row_tagging.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/imports/services/statement_ai_extractor.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_ai_client.dart';
import '../helpers/synthetic_row_tagging.dart';

// TASK-078 widget flow. Invented statement text and fake AI client only.

const _askRows = 'Ask Gemini to read the rows';
const _askLayout = 'Ask Gemini for the layout';

/// Holds the answer until [release] completes.
final class _GatedAiClient implements AiClient {
  _GatedAiClient(this.answer);
  final Map<String, Object?> answer;
  final release = Completer<void>();
  var calls = 0;

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    calls++;
    await release.future;
    return answer;
  }

  @override
  Future<List<String>> listModels() async => const [];
}

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late Account bank;
  late RowTaggingFixture fixture;
  late ExtractedDocument doc;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expense-ai-rows-ui-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 4, 30));
    final ids = SequentialIdGenerator(prefix: 'ar');
    fixture = bankFixture();
    doc = fixture.doc;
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
      name: 'Main Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 4, 1),
      openingBalance: const Money(2500000),
    );
    final secrets = InMemorySecretStore();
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
        pdfExtract: (
          bytes, {
          required sourceName,
          passwordPrompt,
          required maxPasswordAttempts,
        }) async => doc,
      ),
    );
    await services.settings.setAiModel('gemini-test');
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

  Future<IntakeNeedsLayout> startPdfIntake() async {
    final res = await services.imports.intake(
      accountId: bank.id,
      bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nsynth')),
      sourceName: 'synth.pdf',
    );
    return res as IntakeNeedsLayout;
  }

  /// Pumps a host page that pushes the layout screen and keeps what it pops.
  Future<void> pumpScreen(
    WidgetTester tester,
    Size size,
    IntakeNeedsLayout needs,
    AiClient? client, {
    void Function(String? batchId)? onPopped,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          servicesProvider.overrideWith((ref) async => services),
          aiClientProvider.overrideWith((ref) async => client),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  final id = await Navigator.push<String>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          PdfLayoutScreen(accountId: bank.id, result: needs),
                    ),
                  );
                  onPopped?.call(id);
                },
                child: const Text('Open layout'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('Open layout'));
  }

  List<String?> shownTexts(WidgetTester tester) => [
    for (final w in tester.widgetList<SelectableText>(
      find.byType(SelectableText),
    ))
      w.data,
  ];

  Future<int> batchCount() async =>
      (await database.select(database.importBatches).get()).length;

  for (final (label, size) in [
    ('phone', const Size(390, 844)),
    ('tablet', const Size(1280, 1000)),
  ]) {
    group('Ask Gemini to read the rows ($label)', () {
      testWidgets('AI off: no rows button', (tester) async {
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, null);
        expect(find.text(_askRows), findsNothing);
        expect(find.text(_askLayout), findsNothing);
      });

      testWidgets('AI on: both buttons', (tester) async {
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, FakeAiClient());
        expect(find.text(_askRows), findsOneWidget);
        expect(find.text(_askLayout), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('preview shows the notice, instruction and exact payload; '
          'cancel sends nothing', (tester) async {
        final client = FakeAiClient(jsonResults: [fixture.correctAnswer()]);
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, client);

        await tap(tester, find.text(_askRows));
        expect(find.text('This will be sent to Gemini'), findsOneWidget);
        expect(
          find.text(
            aiRowsPreviewNotice(StatementType.bank, DateOrder.dayFirst),
          ),
          findsOneWidget,
        );
        final request = rowsRequestFor(doc)!;
        expect(shownTexts(tester), [
          request.prompt.systemInstruction,
          request.payload.body,
        ]);

        await tap(tester, find.text('Cancel'));
        expect(client.calls, isEmpty);
        expect(await batchCount(), 0);
        expect(find.text('Set up PDF layout'), findsOneWidget);
      });

      testWidgets('the notice follows the editor date order', (tester) async {
        final client = FakeAiClient(jsonResults: [fixture.correctAnswer()]);
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, client);

        // Switching date order after choosing a heading line updates the notice.
        await tap(tester, find.textContaining('Withdrawal'));
        await tap(
          tester,
          find.byKey(const ValueKey('pdf-date-order-DateOrder.dayFirst')),
        );
        await tap(tester, find.text('Month first').last);
        await tap(tester, find.text(_askRows));
        expect(
          find.text(
            aiRowsPreviewNotice(StatementType.bank, DateOrder.monthFirst),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('dates month first;'), findsOneWidget);
        await tap(tester, find.text('Cancel'));
        expect(client.calls, isEmpty);
      });

      testWidgets(
        'CDA-2: date order options are visible before selecting a heading line '
        'and pass month-first to tier-2 row tagging',
        (tester) async {
          doc = textDocument([
            ['04/28/2026 GROCERY MART 500.00 Dr'],
          ]);
          final answer = <String, Object?>{
            'rows': [
              {
                'lines': ['p1l1'],
                'date': {'line': 'p1l1', 'word': 0, 'count': 1},
                'amount': {'line': 'p1l1', 'word': 3, 'count': 2},
              },
            ],
            'otherLines': <Object?>[],
          };
          final client = FakeAiClient(jsonResults: [answer]);
          final needs = await startPdfIntake();
          String? popped;
          await pumpScreen(
            tester,
            size,
            needs,
            client,
            onPopped: (id) => popped = id,
          );

          expect(find.text('Continue'), findsNothing);
          expect(
            find.byKey(const ValueKey('pdf-stmt-type-StatementType.bank')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('pdf-date-order-DateOrder.dayFirst')),
            findsOneWidget,
          );

          await tap(
            tester,
            find.byKey(const ValueKey('pdf-date-order-DateOrder.dayFirst')),
          );
          await tap(tester, find.text('Month first').last);
          await tap(tester, find.text(_askRows));
          expect(
            find.text(
              aiRowsPreviewNotice(StatementType.bank, DateOrder.monthFirst),
            ),
            findsOneWidget,
          );
          await tap(tester, find.text('Send'));

          expect(popped, isNotNull);
          final draft = await services.imports.draft(popped!);
          expect(draft.rows, hasLength(1));
          expect(draft.rows.single.date, LocalDate(2026, 4, 28));
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets('send with an accepted answer pops with the batch id', (
        tester,
      ) async {
        final client = FakeAiClient(jsonResults: [fixture.correctAnswer()]);
        final needs = await startPdfIntake();
        String? popped;
        var didPop = false;
        await pumpScreen(
          tester,
          size,
          needs,
          client,
          onPopped: (id) {
            popped = id;
            didPop = true;
          },
        );

        await tap(tester, find.text(_askRows));
        await tap(tester, find.text('Send'));

        expect(didPop, isTrue);
        final batches = await database.select(database.importBatches).get();
        expect(batches, hasLength(1));
        expect(popped, batches.single.id);
        expect(batches.single.parserId, aiRowsParserId);
        expect(client.calls.single.body, rowsRequestFor(doc)!.payload.body);
      });

      testWidgets('rejected answer: fixed message, screen stays', (
        tester,
      ) async {
        final client = FakeAiClient(jsonResults: [<String, Object?>{}]);
        final needs = await startPdfIntake();
        var didPop = false;
        await pumpScreen(
          tester,
          size,
          needs,
          client,
          onPopped: (_) => didPop = true,
        );

        await tap(tester, find.text(_askRows));
        await tap(tester, find.text('Send'));

        expect(
          find.text(aiRowsRejectedMessage(RowsRejection.schema)),
          findsOneWidget,
        );
        expect(didPop, isFalse);
        expect(await batchCount(), 0);
      });

      testWidgets('AiException(quota): fixed message, nothing staged', (
        tester,
      ) async {
        final client = FakeAiClient(
          jsonResults: [const AiException(AiErrorCode.quota)],
        );
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, client);

        await tap(tester, find.text(_askRows));
        await tap(tester, find.text('Send'));

        expect(find.text(aiErrorMessage(AiErrorCode.quota)), findsOneWidget);
        expect(await batchCount(), 0);
      });

      testWidgets('too large: message, no preview, no call', (tester) async {
        doc = textDocument([
          for (var p = 0; p < 41; p++) ['02/04/2026 SHOP 100.00'],
        ]);
        final client = FakeAiClient();
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, client);

        await tap(tester, find.text(_askRows));

        expect(find.text(aiRowsTooLargeMessage), findsOneWidget);
        expect(find.text('This will be sent to Gemini'), findsNothing);
        expect(client.calls, isEmpty);
        expect(await batchCount(), 0);
      });

      testWidgets('both buttons are disabled while busy', (tester) async {
        final client = _GatedAiClient(fixture.correctAnswer());
        final needs = await startPdfIntake();
        await pumpScreen(tester, size, needs, client);

        await tap(tester, find.text(_askRows));
        await tester.tap(find.text('Send'));
        await tester.pump();
        await tester.pump();
        expect(client.calls, 1);

        OutlinedButton button(String text) => tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text(text),
            matching: find.byWidgetPredicate((w) => w is OutlinedButton),
          ),
        );
        expect(button(_askRows).onPressed, isNull);
        expect(button(_askLayout).onPressed, isNull);

        client.release.complete();
        await tester.pumpAndSettle();
        expect(await batchCount(), 1);
      });
    });
  }
}
