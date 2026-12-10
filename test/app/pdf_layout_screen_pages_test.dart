// TASK-061: page switcher on PdfLayoutScreen. Statement text is invented.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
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
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_ai_client.dart';

ExtractedLine _line(List<(String, double, double)> words, double top) =>
    ExtractedLine([
      for (final (text, left, right) in words)
        ExtractedWord(
          text: text,
          left: left,
          top: top,
          right: right,
          bottom: top + 10,
        ),
    ]);

ExtractedLine _text(String text, double top) =>
    _line([(text, 40, 40 + text.length * 5.0)], top);

ExtractedLine _header(double top) => _line([
  ('Date', 40, 80),
  ('Description', 160, 230),
  ('Ref', 250, 280),
  ('Debit', 300, 340),
  ('Credit', 360, 400),
  ('Balance', 420, 470),
], top);

ExtractedLine _row(String desc, String debit, double top) => _line([
  ('05/04/2026', 40, 85),
  (desc, 160, 240),
  ('REF1', 250, 285),
  (debit, 300, 340),
  ('900.00', 420, 470),
], top);

ExtractedPage _page(int n, List<ExtractedLine> lines) =>
    ExtractedPage(pageNumber: n, width: 595, height: 842, lines: lines);

/// Cover (page 1), disclaimers (page 2), table with heading on line 2 of
/// page 3. [emptyMiddle] swaps the disclaimers for an empty page.
ExtractedDocument _threePageDoc({bool emptyMiddle = false}) =>
    ExtractedDocument(
      sourceName: 'three.pdf',
      pages: [
        _page(1, [
          _text('COVER_PAGE_BANK_NAME', 20),
          _text('Account Summary', 40),
        ]),
        _page(2, [
          if (!emptyMiddle) ...[
            _text('DISCLAIMER_PAGE_NOTE', 20),
            _text('Never share your PIN or OTP', 40),
          ],
        ]),
        _page(3, [
          _text('TABLE_PAGE_TITLE', 20),
          _header(40),
          _row('MERCHANT_ROW_ONE', '100.00', 60),
          _row('MERCHANT_ROW_TWO', '200.00', 80),
        ]),
      ],
    );

Map<String, Object?> _answer(String headerLineId) => {
  'statementType': 'bank',
  'headerLineId': headerLineId,
  'columns': [
    {'field': 'date', 'left': 35, 'right': 88},
    {'field': 'narration', 'left': 155, 'right': 245},
    {'field': 'reference', 'left': 246, 'right': 290},
    {'field': 'debit', 'left': 295, 'right': 345},
    {'field': 'credit', 'left': 350, 'right': 410},
    {'field': 'balance', 'left': 415, 'right': 475},
  ],
  'dateHasTime': false,
  'twoDigitYear': false,
  'newestFirst': false,
  'unsignedAmountMeans': 'none',
  'summaryLabels': <Object?>[],
};

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late Account bank;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late ExtractedDocument doc;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expense-pdf-pages-ui-');
    database = AppDatabase(NativeDatabase.memory());
    clock = FixedClock(DateTime.utc(2026, 4, 30));
    ids = SequentialIdGenerator(prefix: 'pp');
    doc = _threePageDoc();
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
      openingBalance: const Money(100000),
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

  Future<IntakeNeedsLayout> startIntake() async {
    final res = await services.imports.intake(
      accountId: bank.id,
      bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nsynth')),
      sourceName: 'synth.pdf',
    );
    return res as IntakeNeedsLayout;
  }

  Future<void> pump(
    WidgetTester tester,
    Size size,
    IntakeNeedsLayout needs, {
    BankProfile? startFrom,
    AiClient? client,
    ValueChanged<String?>? onPopped,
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
                      builder: (_) => PdfLayoutScreen(
                        accountId: bank.id,
                        result: needs,
                        startFrom: startFrom,
                      ),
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

  bool enabled(WidgetTester tester, String key) =>
      tester.widget<IconButton>(find.byKey(Key(key))).onPressed != null;

  Future<BankProfile> saveProfile(String signature) =>
      BankProfileRepository(database, clock: clock, ids: ids).create(
        name: 'Saved Layout',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        signature: signature,
        pdfLayout: PdfLayout(
          statementType: StatementType.bank,
          columns: [
            LayoutColumn(field: LayoutField.date, left: 35, right: 88),
            LayoutColumn(field: LayoutField.narration, left: 155, right: 245),
            LayoutColumn(field: LayoutField.debit, left: 295, right: 345),
            LayoutColumn(field: LayoutField.balance, left: 415, right: 475),
          ],
        ),
      );

  const sizes = {
    'phone 390x844': Size(390, 844),
    'tablet 1280x800': Size(1280, 800),
  };
  const signature = 'date|description|ref|debit|credit|balance';

  for (final MapEntry(key: label, value: size) in sizes.entries) {
    group(label, () {
      testWidgets('opens on the table page; prev/next walk the pages', (
        tester,
      ) async {
        await pump(tester, size, await startIntake());
        expect(find.text('Page 3 of 3'), findsOneWidget);
        expect(find.textContaining('TABLE_PAGE_TITLE'), findsOneWidget);
        expect(find.textContaining('COVER_PAGE_BANK_NAME'), findsNothing);
        expect(enabled(tester, 'pdfLayoutNextPage'), isFalse);

        await tap(tester, find.byKey(const Key('pdfLayoutPrevPage')));
        expect(find.text('Page 2 of 3'), findsOneWidget);
        expect(find.textContaining('DISCLAIMER_PAGE_NOTE'), findsOneWidget);
        expect(find.textContaining('TABLE_PAGE_TITLE'), findsNothing);

        await tap(tester, find.byKey(const Key('pdfLayoutPrevPage')));
        expect(find.text('Page 1 of 3'), findsOneWidget);
        expect(find.textContaining('COVER_PAGE_BANK_NAME'), findsOneWidget);
        expect(enabled(tester, 'pdfLayoutPrevPage'), isFalse);
        expect(enabled(tester, 'pdfLayoutNextPage'), isTrue);
        expect(tester.takeException(), isNull);
      });

      testWidgets('switching page clears header and preview, keeps the '
          'profile name', (tester) async {
        await pump(tester, size, await startIntake());
        await tap(tester, find.textContaining('Description'));
        expect(find.text('Continue'), findsOneWidget);
        expect(find.text('MERCHANT_ROW_ONE'), findsWidgets);
        await tester.enterText(
          find.widgetWithText(TextField, 'Save as bank profile'),
          'My Bank',
        );

        await tap(tester, find.byKey(const Key('pdfLayoutPrevPage')));
        expect(find.text('Continue'), findsNothing);
        expect(find.text('MERCHANT_ROW_ONE'), findsNothing);

        await tap(tester, find.textContaining('DISCLAIMER_PAGE_NOTE'));
        expect(find.text('Continue'), findsOneWidget);
        final name = tester.widget<TextField>(
          find.widgetWithText(TextField, 'Save as bank profile'),
        );
        expect(name.controller!.text, 'My Bank');
        expect(tester.takeException(), isNull);
      });

      testWidgets('header tap on page 3 proposes, previews and saves a '
          'page-3 profile', (tester) async {
        String? popped;
        await pump(
          tester,
          size,
          await startIntake(),
          onPopped: (id) => popped = id,
        );
        await tap(tester, find.textContaining('Description'));
        expect(find.byTooltip('Remove column'), findsNWidgets(6));
        expect(find.text('MERCHANT_ROW_ONE'), findsWidgets);
        await tester.enterText(
          find.widgetWithText(TextField, 'Save as bank profile'),
          'Synthetic Bank',
        );
        await tap(tester, find.text('Continue'));

        expect(popped, isNotNull);
        final draft = await services.imports.draft(popped!);
        expect(draft.rows, hasLength(2));
        expect(draft.rows.every((r) => r.sourcePage == 3), isTrue);
        final saved = await BankProfileRepository(
          database,
          clock: clock,
          ids: ids,
        ).listActive();
        expect(saved.single.signature, signature);
      });
    });
  }

  testWidgets('single-page result: no picker', (tester) async {
    doc = ExtractedDocument(
      sourceName: 'one.pdf',
      pages: [
        _page(1, [_text('ONLY_PAGE_TITLE', 20), _header(40)]),
      ],
    );
    await pump(tester, const Size(390, 844), await startIntake());
    expect(find.byKey(const Key('pdfLayoutPageLabel')), findsNothing);
    expect(find.byKey(const Key('pdfLayoutPrevPage')), findsNothing);
    expect(find.textContaining('ONLY_PAGE_TITLE'), findsOneWidget);
  });

  testWidgets('empty page in the middle says it has no text', (tester) async {
    doc = _threePageDoc(emptyMiddle: true);
    await pump(tester, const Size(390, 844), await startIntake());
    await tap(tester, find.byKey(const Key('pdfLayoutPrevPage')));
    expect(find.text('Page 2 of 3'), findsOneWidget);
    expect(find.text('This page has no text.'), findsOneWidget);
  });

  group('startFrom', () {
    for (final initial in [1, 3]) {
      testWidgets('signature on page 3 wins over initial page $initial', (
        tester,
      ) async {
        final base = await startIntake();
        final profile = await saveProfile(signature);
        final needs = IntakeNeedsLayout(
          pages: base.pages,
          initialPageNumber: initial,
          candidates: [profile],
        );
        await pump(tester, const Size(1280, 800), needs, startFrom: profile);
        expect(find.text('Page 3 of 3'), findsOneWidget);
        expect(find.text('Continue'), findsOneWidget);
        expect(find.text('MERCHANT_ROW_ONE'), findsWidgets);
      });
    }

    testWidgets('signature absent: initial page, line 0 selected', (
      tester,
    ) async {
      final profile = await saveProfile('txn|particulars|withdrawal');
      final base = await startIntake();
      final needs = IntakeNeedsLayout(
        pages: base.pages,
        initialPageNumber: 2,
        candidates: [profile],
      );
      await pump(tester, const Size(1280, 800), needs, startFrom: profile);
      expect(find.text('Page 2 of 3'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);
    });
  });

  group('Ask Gemini on the visible page', () {
    const ask = 'Ask Gemini for the layout';

    testWidgets('page 3: payload has only p3l ids; accepted fills the editor', (
      tester,
    ) async {
      await services.settings.setAiModel('gemini-test');
      final client = FakeAiClient(jsonResults: [_answer('p3l2')]);
      await pump(
        tester,
        const Size(1280, 800),
        await startIntake(),
        client: client,
      );
      await tap(tester, find.text(ask));
      await tap(tester, find.text('Send'));
      final body = client.calls.single.body;
      expect(body, contains('p3l'));
      expect(body, isNot(contains('p1l')));
      expect(body, isNot(contains('p2l')));
      expect(find.text('Page 3 of 3'), findsOneWidget);
      expect(find.byTooltip('Remove column'), findsNWidgets(6));
      expect(find.text('Continue'), findsOneWidget);
    });

    testWidgets('on page 2 (suggested page is 3): only p2l ids are sent', (
      tester,
    ) async {
      await services.settings.setAiModel('gemini-test');
      final client = FakeAiClient(jsonResults: [_answer('p2l1')]);
      await pump(
        tester,
        const Size(1280, 800),
        await startIntake(),
        client: client,
      );
      await tap(tester, find.byKey(const Key('pdfLayoutPrevPage')));
      await tap(tester, find.text(ask));
      await tap(tester, find.text('Send'));
      final body = client.calls.single.body;
      expect(body, contains('p2l'));
      expect(body, isNot(contains('p3l')));
      expect(body, isNot(contains('p1l')));
    });
  });
}
