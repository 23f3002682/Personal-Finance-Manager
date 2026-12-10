import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/ai_row_tagging.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/services/import_service.dart'
    show AiRowsOutcome;
import 'package:expense_manager/features/imports/services/statement_ai_extractor.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../helpers/fake_ai_client.dart';
import '../helpers/synthetic_pdf.dart';

// Synthetic statement and fake AI client only; nothing leaves the test.

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late FakeAiClient fake;
  late String accountId;
  var aiCallReads = 0;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  setUp(() async {
    aiCallReads = 0;
    directory = await Directory.systemTemp.createTemp('ai-layout-count-');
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
    await services.settings.setAiModel('gemini-test-model');
    accountId = (await services.personal.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 4, 1),
    )).id;
    fake = FakeAiClient();
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  /// Runs [body] with `ImportActions` over a container that counts how often
  /// the AI-call counter is (re)read; it starts at one read.
  Future<void> withActions({
    bool aiOn = true,
    required Future<void> Function(ImportActions actions) body,
  }) async {
    final container = ProviderContainer(
      overrides: [
        servicesProvider.overrideWith((ref) async => services),
        aiClientProvider.overrideWith((ref) async => aiOn ? fake : null),
        aiCallsThisMonthProvider.overrideWith((ref) async {
          aiCallReads++;
          return 0;
        }),
      ],
    );
    addTearDown(container.dispose);
    final keepAlive = container.listen(aiCallsThisMonthProvider, (_, _) {});
    addTearDown(keepAlive.close);
    await container.read(aiCallsThisMonthProvider.future);
    expect(aiCallReads, 1);
    await body(container.read(importActionsProvider));
  }

  Future<LayoutRequest> intakeRequest() async {
    final pdf = await buildSyntheticBankStatement(const [
      SyntheticRow(
        '05/04/2026',
        'GROCERY MART',
        reference: 'REF001',
        debit: '200.00',
        balance: '800.00',
      ),
    ]);
    await services.imports.intake(
      accountId: accountId,
      bytes: pdf,
      sourceName: 'count.pdf',
    );
    return services.imports.buildAiLayoutRequest(accountId: accountId);
  }

  // An answer that fails the schema is rejected without throwing.
  const unusable = {'unexpected': true};

  test('a call that returns refreshes the AI call count', () async {
    final request = await intakeRequest();
    fake.enqueueJson(unusable);
    await withActions(
      body: (actions) async {
        final proposal = await actions.inferAiLayout(accountId, request);
        expect(proposal, isA<LayoutRejected>());
        expect(fake.calls, hasLength(1));
        await Future<void>.delayed(Duration.zero);
        expect(aiCallReads, 2);
      },
    );
  });

  test('a call whose client throws still refreshes the count', () async {
    final request = await intakeRequest();
    fake.enqueueJsonError(const AiException(AiErrorCode.quota));
    await withActions(
      body: (actions) async {
        await expectLater(
          actions.inferAiLayout(accountId, request),
          throwsA(isA<AiException>()),
        );
        await Future<void>.delayed(Duration.zero);
        expect(aiCallReads, 2);
      },
    );
  });

  test('AI off: no call and no refresh', () async {
    final request = await intakeRequest();
    await withActions(
      aiOn: false,
      body: (actions) async {
        await expectLater(
          actions.inferAiLayout(accountId, request),
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', 'AI is off.'),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(aiCallReads, 1);
        expect(fake.calls, isEmpty);
      },
    );
  });

  group('stageWithAiRows (tier 2)', () {
    // Opening balance, one withdrawal and its running balance: the correct
    // pointer answer is built from the text layer the app itself extracts.
    Future<(RowsRequest, Map<String, Object?>)> intakeRowsRequest() async {
      final pdf = await buildSyntheticPdf([
        [
          const PdfText('SAMPLE BANK LIMITED', 40, 20),
          const PdfText('Opening Balance: 1,000.00', 40, 40),
          const PdfText('05/04/2026', 40, 70),
          const PdfText('GROCERY MART', 110, 70),
          const PdfText('200.00', 385, 70),
          const PdfText('800.00', 505, 70),
        ],
      ]);
      await services.imports.intake(
        accountId: accountId,
        bytes: pdf,
        sourceName: 'rows.pdf',
      );
      final doc = await const PdfTextExtractor().extract(
        pdf,
        sourceName: 'rows.pdf',
      );
      final lines = doc.pages.single.lines;
      Map<String, Object?> pointer(int line, String word) => {
        'line': 'p1l${line + 1}',
        'word': lines[line].words.indexWhere((w) => w.text == word),
        'count': 1,
      };
      final row = lines.indexWhere((l) => l.words.first.text == '05/04/2026');
      final opening = lines.indexWhere((l) => l.words.first.text == 'Opening');
      final answer = <String, Object?>{
        'rows': [
          {
            'lines': ['p1l${row + 1}'],
            'date': pointer(row, '05/04/2026'),
            'amount': pointer(row, '200.00'),
            'balance': pointer(row, '800.00'),
          },
        ],
        'otherLines': [
          for (var i = 0; i < lines.length; i++)
            if (i != row && i != opening) 'p1l${i + 1}',
        ],
        'openingBalance': pointer(opening, '1,000.00'),
      };
      final request = services.imports.buildAiRowsRequest(accountId: accountId);
      return (request!, answer);
    }

    Future<AiRowsOutcome> run(ImportActions actions, RowsRequest request) =>
        actions.stageWithAiRows(
          accountId,
          request,
          statementType: StatementType.bank,
          dateOrder: DateOrder.dayFirst,
        );

    test('a staged answer refreshes the AI call count', () async {
      final (request, answer) = await intakeRowsRequest();
      fake.enqueueJson(answer);
      await withActions(
        body: (actions) async {
          final outcome = await run(actions, request);
          expect(outcome.rejection, isNull);
          expect(outcome.batchId, isNotNull);
          await Future<void>.delayed(Duration.zero);
          expect(aiCallReads, 2);
        },
      );
    });

    test('a rejected answer refreshes the AI call count', () async {
      final (request, _) = await intakeRowsRequest();
      fake.enqueueJson(unusable);
      await withActions(
        body: (actions) async {
          final outcome = await run(actions, request);
          expect(outcome.batchId, isNull);
          expect(outcome.rejection, RowsRejection.schema);
          await Future<void>.delayed(Duration.zero);
          expect(aiCallReads, 2);
        },
      );
    });

    test('a call whose client throws still refreshes the count', () async {
      final (request, _) = await intakeRowsRequest();
      fake.enqueueJsonError(const AiException(AiErrorCode.quota));
      await withActions(
        body: (actions) async {
          await expectLater(run(actions, request), throwsA(isA<AiException>()));
          await Future<void>.delayed(Duration.zero);
          expect(aiCallReads, 2);
        },
      );
    });

    test('AI off: no call and no refresh', () async {
      final (request, _) = await intakeRowsRequest();
      await withActions(
        aiOn: false,
        body: (actions) async {
          await expectLater(
            run(actions, request),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                'AI is off.',
              ),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          expect(aiCallReads, 1);
          expect(fake.calls, isEmpty);
        },
      );
    });

    test('no model chosen: no call and no refresh', () async {
      final (request, _) = await intakeRowsRequest();
      await services.settings.setAiModel('');
      await withActions(
        body: (actions) async {
          await expectLater(
            run(actions, request),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                'Choose a Gemini model in Settings.',
              ),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          expect(aiCallReads, 1);
          expect(fake.calls, isEmpty);
        },
      );
    });
  });
}
