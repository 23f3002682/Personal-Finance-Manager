import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_category_suggestions_screen.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/ai_usage_tile.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/phase_d/phase_d_providers.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/data/counting_ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/services/ai_category_suggestion_service.dart';
import 'package:expense_manager/features/rules/services/learning_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_ai_client.dart';

// All names, narrations and amounts below are synthetic.

const _batchLabel = 'Primary Bank · 2025-02-01–2025-02-28';
const _answer = {
  'suggestions': [
    {'merchantId': 'm1', 'categoryId': 'c1'},
    {'merchantId': 'm2', 'categoryId': 'c2'},
  ],
};

void main() {
  late Directory directory;
  late AppDatabase database;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late AppServices services;
  late FakeAiClient fake;
  final reads = <String, int>{};

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ai-suggest-');
    database = AppDatabase(NativeDatabase.memory());
    clock = FixedClock(
      DateTime.utc(2026, 11, 24, 9),
      today: LocalDate(2026, 11, 24),
    );
    ids = SequentialIdGenerator();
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
    fake = FakeAiClient();
    reads.clear();
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  /// Food and Travel categories and one committed bank import with
  /// "alpha stores" (larger total) and "beta mart".
  Future<void> seed({List<(String, int)>? narrations}) async {
    final account = await services.personal.createAccount(
      name: 'Primary Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2025, 1, 1),
    );
    await services.categories.createCategory(
      'Travel',
      type: CategoryType.expense,
    );
    await services.categories.createCategory(
      'Food',
      type: CategoryType.expense,
    );
    final batch = ids.newId();
    await database
        .into(database.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: batch,
            accountId: account.id,
            fileHash: 'hash-$batch',
            createdAt: clock.nowUtc().toIso8601String(),
            periodStart: const Value('2025-02-01'),
            periodEnd: const Value('2025-02-28'),
          ),
        );
    final writer = ImportedLedgerWriter(database, clock: clock, ids: ids);
    final lines =
        narrations ?? const [('ALPHA STORES', 30000), ('BETA MART', 15000)];
    for (final (narration, paise) in lines) {
      await writer.insertImported(
        batchId: batch,
        accountId: account.id,
        date: LocalDate(2025, 2, 10),
        amount: Money(paise),
        direction: EntryDirection.debit,
        narration: narration,
      );
    }
    await (database.update(
      database.importBatches,
    )..where((t) => t.id.equals(batch))).write(
      ImportBatchesCompanion(
        status: const Value('committed'),
        reconcileStatus: const Value('reconciled'),
        committedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
  }

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    bool aiOn = true,
    Widget home = const AiCategorySuggestionsScreen(),
    bool countReads = false,
    AiClient? clientOverride,
    Future<void> Function()? beforeService,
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
          if (countReads) ...[
            snapshotProvider.overrideWith((ref) async {
              reads.update('snapshot', (n) => n + 1, ifAbsent: () => 1);
              return OverviewSnapshot(const [], const [], const []);
            }),
            phaseDRulesProvider.overrideWith((ref) async {
              reads.update('rules', (n) => n + 1, ifAbsent: () => 1);
              return const [];
            }),
            phaseDUnknownPayeesProvider.overrideWith((ref) async {
              reads.update('payees', (n) => n + 1, ifAbsent: () => 1);
              return UnknownPayees(groups: const [], withoutPayee: 0);
            }),
          ],
          aiCategorySuggestionServiceProvider.overrideWith((ref) async {
            if (beforeService != null) await beforeService();
            return AiCategorySuggestionService(
              database,
              clock: clock,
              ids: ids,
            );
          }),
          aiClientProvider.overrideWith(
            (ref) async => aiOn
                ? CountingAiClient(
                    clientOverride ?? fake,
                    onGenerate: () =>
                        services.settings.recordAiCall(clock.today()),
                  )
                : null,
          ),
        ],
        child: MaterialApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> chooseBatchAndSuggest(WidgetTester tester) async {
    await tester.tap(find.text('Choose an import'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_batchLabel).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Suggest categories'));
    await tester.pumpAndSettle();
  }

  Future<void> send(WidgetTester tester) async {
    await chooseBatchAndSuggest(tester);
    expect(find.text('This will be sent to Gemini'), findsOneWidget);
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
  }

  Future<List<Rule>> allRules(WidgetTester tester) async => (await tester
      .runAsync(() => RuleRepository(database, clock: clock, ids: ids).all()))!;

  for (final (name, size) in [
    ('tablet', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    group(name, () {
      testWidgets('AI off: message only and no AI call', (tester) async {
        await tester.runAsync(seed);
        await pump(tester, size, aiOn: false);

        expect(
          find.text('AI is off. Turn it on and add a key in Settings.'),
          findsOneWidget,
        );
        expect(find.byType(DropdownButton<String>), findsNothing);
        expect(find.text('Suggest categories'), findsNothing);
        expect(fake.calls, isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('no committed imports', (tester) async {
        await pump(tester, size);
        expect(find.text('No committed imports.'), findsOneWidget);
        expect(fake.calls, isEmpty);
      });

      testWidgets('preview Cancel sends nothing', (tester) async {
        await tester.runAsync(seed);
        await pump(tester, size);
        await chooseBatchAndSuggest(tester);

        expect(find.textContaining('0 payees are not sent.'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(fake.calls, isEmpty);
        expect(find.text('Accept'), findsNothing);
      });

      testWidgets('Send shows suggestions; Accept saves and applies', (
        tester,
      ) async {
        await tester.runAsync(seed);
        fake.enqueueJson(_answer);
        await pump(tester, size);
        await send(tester);

        expect(fake.calls, hasLength(1));
        expect(find.text('alpha stores'), findsOneWidget);
        expect(find.text('Food'), findsOneWidget);
        expect(find.text('beta mart'), findsOneWidget);
        expect(find.text('Travel'), findsOneWidget);
        expect(find.text('Accept'), findsNWidgets(2));

        await tester.tap(find.text('Accept').first);
        await tester.pumpAndSettle();

        expect(find.text('1 entries changed'), findsOneWidget);
        expect(find.text('alpha stores'), findsNothing);
        expect(find.text('beta mart'), findsOneWidget);
        final rules = await allRules(tester);
        expect(rules, hasLength(1));
        expect(rules.single.source, RuleSource.learned);
        expect(tester.takeException(), isNull);
      });

      testWidgets('Ignore removes the row and saves nothing', (tester) async {
        await tester.runAsync(seed);
        fake.enqueueJson(_answer);
        await pump(tester, size);
        await send(tester);

        await tester.tap(find.text('Ignore').first);
        await tester.pumpAndSettle();

        expect(find.text('alpha stores'), findsNothing);
        expect(find.text('beta mart'), findsOneWidget);
        expect(await allRules(tester), isEmpty);
      });

      testWidgets('a rejected answer shows a message', (tester) async {
        await tester.runAsync(seed);
        fake.enqueueJson({
          'suggestions': [
            {'merchantId': 'm9', 'categoryId': 'c1'},
          ],
        });
        await pump(tester, size);
        await send(tester);

        expect(find.text('The AI answer was not usable.'), findsOneWidget);
        expect(find.text('Accept'), findsNothing);
      });

      testWidgets('an empty answer shows No suggestions.', (tester) async {
        await tester.runAsync(seed);
        fake.enqueueJson({'suggestions': <Object?>[]});
        await pump(tester, size);
        await send(tester);

        expect(find.text('No suggestions.'), findsOneWidget);
      });

      testWidgets('AiException shows its code', (tester) async {
        await tester.runAsync(seed);
        fake.enqueueJsonError(const AiException(AiErrorCode.quota));
        await pump(tester, size);
        await send(tester);

        expect(find.text('AI request failed (quota).'), findsOneWidget);
        expect(fake.calls, hasLength(1));
      });

      testWidgets('only person-to-person payees: nothing to send', (
        tester,
      ) async {
        await tester.runAsync(
          () => seed(
            narrations: const [
              (
                'UPI/DR/412345678901/RAHUL KUMAR/SBIN/rahulk@okaxis/Payment',
                500,
              ),
            ],
          ),
        );
        await pump(tester, size);
        await chooseBatchAndSuggest(tester);

        expect(
          find.text('No business-like unknown payees in this import.'),
          findsOneWidget,
        );
        expect(find.text('This will be sent to Gemini'), findsNothing);
        expect(fake.calls, isEmpty);
      });

      testWidgets('a service StateError shows its message', (tester) async {
        await tester.runAsync(seed);
        await tester.runAsync(() async {
          final food = (await services.categories.categories()).firstWhere(
            (c) => c.name == 'Food',
          );
          await RuleRepository(database, clock: clock, ids: ids).create(
            name: 'Mine',
            source: RuleSource.manual,
            conditions: [
              PayeeEquals('alpha stores'),
              DirectionIs(EntryDirection.debit),
            ],
            actions: RuleActions(
              kind: TransactionKind.expense,
              categoryId: food.id,
            ),
          );
        });
        fake.enqueueJson(_answer);
        await pump(tester, size);
        await send(tester);

        await tester.tap(find.text('Accept').first);
        await tester.pumpAndSettle();

        expect(
          find.text('A rule of your own already covers this payee.'),
          findsOneWidget,
        );
        expect(find.text('alpha stores'), findsOneWidget);
      });

      testWidgets('the usage tile goes from 0 to 1 after one Send', (
        tester,
      ) async {
        await tester.runAsync(seed);
        fake.enqueueJson(_answer);
        await pump(
          tester,
          size,
          home: const Scaffold(
            body: Padding(padding: EdgeInsets.all(20), child: AiUsageTile()),
          ),
        );
        expect(find.text('AI calls this month: 0'), findsOneWidget);

        await tester.tap(find.text('Category suggestions'));
        await tester.pumpAndSettle();
        await send(tester);
        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(find.text('AI calls this month: 1'), findsOneWidget);
        expect(fake.calls, hasLength(1));
      });
    });
  }

  group('refresh after Accept (CD-4)', () {
    // The three screens' data are watched next to the suggestions screen.
    const watchers = _Watchers(child: AiCategorySuggestionsScreen());
    const readsOnStart = {'snapshot': 1, 'rules': 1, 'payees': 1};

    testWidgets('a saved Accept re-reads all three providers', (tester) async {
      await tester.runAsync(seed);
      fake.enqueueJson(_answer);
      await pump(
        tester,
        const Size(1280, 800),
        home: watchers,
        countReads: true,
      );
      await send(tester);
      expect(reads, readsOnStart);

      await tester.tap(find.text('Accept').first);
      await tester.pumpAndSettle();

      expect(find.text('1 entries changed'), findsOneWidget);
      expect(reads, {'snapshot': 2, 'rules': 2, 'payees': 2});
    });

    testWidgets('a refused Accept re-reads nothing', (tester) async {
      await tester.runAsync(seed);
      await tester.runAsync(() async {
        final food = (await services.categories.categories()).firstWhere(
          (c) => c.name == 'Food',
        );
        await RuleRepository(database, clock: clock, ids: ids).create(
          name: 'Mine',
          source: RuleSource.manual,
          conditions: [
            PayeeEquals('alpha stores'),
            DirectionIs(EntryDirection.debit),
          ],
          actions: RuleActions(
            kind: TransactionKind.expense,
            categoryId: food.id,
          ),
        );
      });
      fake.enqueueJson(_answer);
      await pump(
        tester,
        const Size(1280, 800),
        home: watchers,
        countReads: true,
      );
      await send(tester);

      await tester.tap(find.text('Accept').first);
      await tester.pumpAndSettle();

      expect(
        find.text('A rule of your own already covers this payee.'),
        findsOneWidget,
      );
      expect(reads, readsOnStart);
    });

    testWidgets(
      'CDA-3: popping mid-_accept invalidates all three providers without '
      'StateError',
      (tester) async {
        await tester.runAsync(seed);
        fake.enqueueJson(_answer);
        Completer<void>? acceptGate;
        final hostKey = GlobalKey();
        await pump(
          tester,
          const Size(1280, 800),
          countReads: true,
          beforeService: () async {
            if (acceptGate != null) await acceptGate.future;
          },
          home: _Watchers(
            key: hostKey,
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const AiCategorySuggestionsScreen(),
                    ),
                  ),
                  child: const Text('Open suggestions'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open suggestions'));
        await tester.pumpAndSettle();
        await send(tester);
        expect(reads, readsOnStart);

        // Gate the next service lookup so _accept suspends while we pop.
        acceptGate = Completer<void>();
        ProviderScope.containerOf(
          hostKey.currentContext!,
          listen: false,
        ).invalidate(aiCategorySuggestionServiceProvider);

        await tester.tap(find.text('Accept').first);
        await tester.pump();

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(AiCategorySuggestionsScreen), findsNothing);

        acceptGate.complete();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(reads, {'snapshot': 2, 'rules': 2, 'payees': 2});
        expect(await allRules(tester), hasLength(1));
      },
    );

    testWidgets(
      'CDA-3: popping mid-_suggest invalidates aiCallsThisMonthProvider '
      'without StateError',
      (tester) async {
        await tester.runAsync(seed);
        final gated = _GatedAiClient(_answer);
        await pump(
          tester,
          const Size(1280, 800),
          clientOverride: gated,
          home: const Scaffold(
            body: Padding(padding: EdgeInsets.all(20), child: AiUsageTile()),
          ),
        );
        expect(find.text('AI calls this month: 0'), findsOneWidget);

        await tester.tap(find.text('Category suggestions'));
        await tester.pumpAndSettle();
        await chooseBatchAndSuggest(tester);
        await tester.tap(find.text('Send'));
        await tester.pump();
        await tester.pump();
        expect(gated.started.isCompleted, isTrue);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(AiCategorySuggestionsScreen), findsNothing);

        gated.release.complete();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('AI calls this month: 1'), findsOneWidget);
      },
    );
  });
}

/// Holds the AI answer until [release] completes.
final class _GatedAiClient implements AiClient {
  _GatedAiClient(this.answer);

  final Map<String, Object?> answer;
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    started.complete();
    await release.future;
    return answer;
  }

  @override
  Future<List<String>> listModels() async => const [];
}

/// Keeps the three refreshed providers alive so a re-read is observable.
class _Watchers extends ConsumerWidget {
  const _Watchers({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(snapshotProvider);
    ref.watch(phaseDRulesProvider);
    ref.watch(phaseDUnknownPayeesProvider);
    return child;
  }
}
