import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/ai_settings_section.dart';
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
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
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

ExtractedWord _w(String text, double left, double right, double top) =>
    ExtractedWord(
      text: text,
      left: left,
      top: top,
      right: right,
      bottom: top + 10,
    );

ExtractedDocument _sevenColDoc() => ExtractedDocument(
  sourceName: 'seven.pdf',
  pages: [
    ExtractedPage(
      pageNumber: 1,
      width: 595,
      height: 842,
      lines: [
        ExtractedLine([_w('UNIQUE_STATEMENT_HEADER_LINE', 40, 200, 20)]),
        ExtractedLine([
          _w('Date', 40, 80, 40),
          _w('Value', 90, 120, 40),
          _w('Date', 121, 150, 40),
          _w('Description', 160, 230, 40),
          _w('Ref', 250, 280, 40),
          _w('Debit', 300, 340, 40),
          _w('Credit', 360, 400, 40),
          _w('Balance', 420, 470, 40),
        ]),
        ExtractedLine([
          _w('05/04/2026', 40, 85, 60),
          _w('05/04/2026', 90, 145, 60),
          _w('UNIQUE_MERCHANT_ROW_TEXT', 160, 240, 60),
          _w('REF1', 250, 285, 60),
          _w('100.00', 300, 340, 60),
          _w('900.00', 420, 470, 60),
        ]),
      ],
    ),
  ],
);

/// A correct layout answer for [_sevenColDoc] (header on line 2).
Map<String, Object?> _sevenColAnswer({String headerLineId = 'p1l2'}) => {
  'statementType': 'bank',
  'headerLineId': headerLineId,
  'columns': [
    {'field': 'date', 'left': 35, 'right': 88},
    {'field': 'valueDate', 'left': 88, 'right': 150},
    {'field': 'narration', 'left': 155, 'right': 245},
    {'field': 'reference', 'left': 246, 'right': 290},
    {'field': 'debit', 'left': 295, 'right': 345},
    {'field': 'credit', 'left': 350, 'right': 410},
    {'field': 'balance', 'left': 415, 'right': 475},
  ],
  'dateHasTime': false,
  'twoDigitYear': true,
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
    directory = await Directory.systemTemp.createTemp('expense-pdf-layout-ui-');
    database = AppDatabase(NativeDatabase.memory());
    clock = FixedClock(DateTime.utc(2026, 4, 30));
    ids = SequentialIdGenerator(prefix: 'pl');
    doc = _sevenColDoc();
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

  Future<IntakeNeedsLayout> startPdfIntake() async {
    final res = await services.imports.intake(
      accountId: bank.id,
      bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nsynth')),
      sourceName: 'synth.pdf',
    );
    return res as IntakeNeedsLayout;
  }

  testWidgets(
    'validation messages for overlapping ranges, missing Date, missing Description, and no amount columns',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final needs = await startPdfIntake();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(
            home: PdfLayoutScreen(accountId: bank.id, result: needs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tap(tester, find.textContaining('Description'));
      expect(find.text('UNIQUE_MERCHANT_ROW_TEXT'), findsWidgets);

      // 1. Overlapping ranges: set second column's `from` to 50.0 (< first's ~86.0).
      final fromFields = find.widgetWithText(TextField, 'from');
      await tester.enterText(fromFields.at(1), '50.0');
      await tester.pumpAndSettle();
      expect(find.text('Fix the columns to see the preview.'), findsOneWidget);
      await tap(tester, find.text('Continue'));
      expect(
        find.text('The columns are not valid: Columns must not overlap.'),
        findsOneWidget,
      );

      // Restore valid non-overlapping `from` (90.0).
      await tester.enterText(fromFields.at(1), '89.0');
      await tester.pumpAndSettle();
      expect(find.text('Fix the columns to see the preview.'), findsNothing);

      // 2. No Date column: switch column 0 from Date to Ignore.
      await tap(tester, find.text('Date').first);
      await tap(tester, find.text('Ignore').last);
      await tap(tester, find.text('Continue'));
      expect(
        find.text('The columns are not valid: Select a Date column.'),
        findsOneWidget,
      );

      // Restore Date on column 0.
      await tap(tester, find.text('Ignore').first);
      await tap(tester, find.text('Date').last);

      // 3. No Description column: switch Description dropdown to Ignore.
      await tap(
        tester,
        find.byKey(const ValueKey('pdf-col-field-2-narration')),
      );
      await tap(tester, find.text('Ignore').last);
      await tap(tester, find.text('Continue'));
      expect(
        find.text('The columns are not valid: Select a Description column.'),
        findsOneWidget,
      );

      // Restore Description.
      await tap(tester, find.byKey(const ValueKey('pdf-col-field-2-ignore')));
      await tap(tester, find.text('Description').last);

      // 4. Remove Debit and Credit -> neither Amount nor Debit/Credit.
      await tap(tester, find.byKey(const ValueKey('pdf-col-field-4-debit')));
      await tap(tester, find.text('Ignore').last);
      await tap(tester, find.byKey(const ValueKey('pdf-col-field-5-credit')));
      await tap(tester, find.text('Ignore').last);
      await tap(tester, find.text('Continue'));
      expect(
        find.text('The columns are not valid: Select Amount or Debit/Credit.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'two candidate profiles show Use a saved profile list and stage on tap',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repo = BankProfileRepository(database, clock: clock, ids: ids);
      final layout = PdfLayout(
        statementType: StatementType.bank,
        columns: [
          LayoutColumn(field: LayoutField.date, left: 35, right: 88),
          LayoutColumn(field: LayoutField.narration, left: 155, right: 245),
          LayoutColumn(field: LayoutField.debit, left: 295, right: 345),
          LayoutColumn(field: LayoutField.balance, left: 415, right: 475),
        ],
      );
      const sig = 'date|value|date|description|ref|debit|credit|balance';
      final p1 = await repo.create(
        name: 'Candidate One',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
        signature: sig,
      );
      await repo.create(
        name: 'Candidate Two',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
        signature: sig,
      );

      final needs = await startPdfIntake();
      expect(needs.candidates, hasLength(2));

      String? poppedBatchId;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    poppedBatchId = await Navigator.push<String>(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            PdfLayoutScreen(accountId: bank.id, result: needs),
                      ),
                    );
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

      expect(find.text('Use a saved profile'), findsOneWidget);
      expect(find.text('Candidate One'), findsOneWidget);
      expect(find.text('Candidate Two'), findsOneWidget);

      await tap(tester, find.text('Candidate One'));
      expect(poppedBatchId, isNotNull);
      expect((await services.imports.draft(poppedBatchId!)).profileId, p1.id);

      // After leaving PdfLayoutScreen, no statement line text remains in the tree.
      expect(find.textContaining('UNIQUE_STATEMENT_HEADER_LINE'), findsNothing);
      expect(find.textContaining('UNIQUE_MERCHANT_ROW_TEXT'), findsNothing);
    },
  );

  testWidgets(
    'phone size (390x844) renders 7 columns and summary labels without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final needs = await startPdfIntake();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(
            home: PdfLayoutScreen(accountId: bank.id, result: needs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tap(tester, find.textContaining('Description'));
      await tap(tester, find.text('Add label'));
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Remove column'), findsNWidgets(7));
      expect(find.widgetWithText(TextField, 'Label text'), findsOneWidget);
    },
  );

  group('Ask Gemini for the layout (TASK-035)', () {
    const askLabel = 'Ask Gemini for the layout';

    Future<void> pumpScreen(
      WidgetTester tester,
      IntakeNeedsLayout needs,
      AiClient? client,
    ) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            servicesProvider.overrideWith((ref) async => services),
            aiClientProvider.overrideWith((ref) async => client),
          ],
          child: MaterialApp(
            home: PdfLayoutScreen(accountId: bank.id, result: needs),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('AI off: no button and the manual route still works', (
      tester,
    ) async {
      final needs = await startPdfIntake();
      await pumpScreen(tester, needs, null);
      expect(find.text(askLabel), findsNothing);
      await tap(tester, find.textContaining('Description'));
      expect(find.byTooltip('Remove column'), findsNWidgets(7));
      expect(find.text('Continue'), findsOneWidget);
    });

    testWidgets(
      'accepted: preview shows exactly what the client receives, then the '
      'editor is filled',
      (tester) async {
        await services.settings.setAiModel('gemini-test');
        final client = FakeAiClient(jsonResults: [_sevenColAnswer()]);
        final needs = await startPdfIntake();
        await pumpScreen(tester, needs, client);

        await tap(tester, find.text(askLabel));
        expect(find.text('This will be sent to Gemini'), findsOneWidget);
        expect(
          find.textContaining('Letters are replaced by x and digits by 9.'),
          findsOneWidget,
        );
        final shown = [
          for (final w in tester.widgetList<SelectableText>(
            find.byType(SelectableText),
          ))
            w.data,
        ];
        expect(client.calls, isEmpty);
        expect(shown.join('\n'), isNot(contains('UNIQUE_MERCHANT_ROW_TEXT')));

        await tap(tester, find.text('Send'));
        final call = client.calls.single;
        expect(shown, [call.systemInstruction, call.body]);
        expect(
          find.text('Proposed by Gemini. Check the columns, then continue.'),
          findsOneWidget,
        );
        expect(find.byTooltip('Remove column'), findsNWidgets(7));
        expect(
          find.byKey(const ValueKey('pdf-col-field-1-valueDate')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<CheckboxListTile>(
                find.widgetWithText(
                  CheckboxListTile,
                  'Two-digit years are 20xx',
                ),
              )
              .value,
          isTrue,
        );
        expect(find.text('Continue'), findsOneWidget);
      },
    );

    testWidgets('rejected: reason shown and the editor stays as it was', (
      tester,
    ) async {
      await services.settings.setAiModel('gemini-test');
      final client = FakeAiClient(
        jsonResults: [_sevenColAnswer(headerLineId: 'p1l99')],
      );
      final needs = await startPdfIntake();
      await pumpScreen(tester, needs, client);

      await tap(tester, find.text(askLabel));
      await tap(tester, find.text('Send'));
      expect(
        find.text(
          "Gemini's layout did not pass the checks (headerLine). "
          'Assign the columns by hand.',
        ),
        findsOneWidget,
      );
      expect(find.text('Continue'), findsNothing);
      expect(find.byTooltip('Remove column'), findsNothing);
    });

    testWidgets('AiException: fixed message', (tester) async {
      await services.settings.setAiModel('gemini-test');
      final client = FakeAiClient(
        jsonResults: [const AiException(AiErrorCode.quota)],
      );
      final needs = await startPdfIntake();
      await pumpScreen(tester, needs, client);

      await tap(tester, find.text(askLabel));
      await tap(tester, find.text('Send'));
      expect(find.text(aiErrorMessage(AiErrorCode.quota)), findsOneWidget);
      expect(find.text('Continue'), findsNothing);
    });

    testWidgets('cancel sends nothing; no model chosen is reported', (
      tester,
    ) async {
      final client = FakeAiClient(jsonResults: [_sevenColAnswer()]);
      final needs = await startPdfIntake();
      await pumpScreen(tester, needs, client);

      await tap(tester, find.text(askLabel));
      await tap(tester, find.text('Cancel'));
      expect(client.calls, isEmpty);

      await tap(tester, find.text(askLabel));
      await tap(tester, find.text('Send'));
      expect(client.calls, isEmpty);
      expect(find.text('Choose a Gemini model in Settings.'), findsOneWidget);
    });
  });

  group('TASK-059 layout screen fixes (B-5, B-6, startFrom)', () {
    testWidgets(
      'B-5: defaults Statement type to Credit card for card accounts and Bank for bank accounts',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final card = await services.personal.createAccount(
          name: 'Travel Card',
          type: AccountType.creditCard,
          openingDate: LocalDate(2026, 4, 1),
          openingBalance: Money.zero,
        );

        final cardNeeds = await services.imports.intake(
          accountId: card.id,
          bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\ncard')),
          sourceName: 'card.pdf',
        ) as IntakeNeedsLayout;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [servicesProvider.overrideWith((ref) async => services)],
            child: MaterialApp(
              home: PdfLayoutScreen(accountId: card.id, result: cardNeeds),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tap(tester, find.textContaining('Description'));
        expect(
          find.byKey(const ValueKey('pdf-stmt-type-StatementType.creditCard')),
          findsOneWidget,
        );

        services.imports.cancelIntake();

        final bankNeeds = await startPdfIntake();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [servicesProvider.overrideWith((ref) async => services)],
            child: MaterialApp(
              home: PdfLayoutScreen(
                key: ValueKey(bank.id),
                accountId: bank.id,
                result: bankNeeds,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tap(tester, find.textContaining('Description'));
        expect(
          find.byKey(const ValueKey('pdf-stmt-type-StatementType.bank')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'B-6: Remember password checkbox is hidden when no profile name or candidate exists, and appears when a name is typed',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final base = await startPdfIntake();
        final needs = IntakeNeedsLayout(
          pages: [IntakePdfPage(pageNumber: 1, lines: base.pages.first.lines)],
          initialPageNumber: 1,
          candidates: const [],
          passwordWasNeeded: true,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [servicesProvider.overrideWith((ref) async => services)],
            child: MaterialApp(
              home: PdfLayoutScreen(accountId: bank.id, result: needs),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tap(tester, find.textContaining('Description'));

        const rememberText =
            "Remember this statement's password on this device";
        expect(find.text(rememberText), findsNothing);

        await tester.enterText(
          find.widgetWithText(TextField, 'Save as bank profile'),
          'New Profile',
        );
        await tester.pumpAndSettle();
        expect(find.text(rememberText), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextField, 'Save as bank profile'),
          '   ',
        );
        await tester.pumpAndSettle();
        expect(find.text(rememberText), findsNothing);
      },
    );

    testWidgets(
      'B-6: validation messages for blank summary label, duplicate summary label, Amount+Debit/Credit mix, and unsignedAmountMeans without single Amount',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final needs = await startPdfIntake();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [servicesProvider.overrideWith((ref) async => services)],
            child: MaterialApp(
              home: PdfLayoutScreen(accountId: bank.id, result: needs),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tap(tester, find.textContaining('Description'));

        // 1. Blank summary label.
        await tap(tester, find.text('Add label'));
        await tap(tester, find.text('Continue'));
        expect(find.text('A summary label is empty.'), findsOneWidget);

        // 2. Duplicate summary label (after trimming, ignoring case).
        await tester.enterText(
          find.widgetWithText(TextField, 'Label text').first,
          ' Opening Balance ',
        );
        await tap(tester, find.text('Add label'));
        await tester.enterText(
          find.widgetWithText(TextField, 'Label text').last,
          'opening balance',
        );
        await tap(tester, find.text('Continue'));
        expect(
          find.text('Each summary label can be used once.'),
          findsOneWidget,
        );

        // Remove summary rows.
        await tap(tester, find.byTooltip('Remove summary label').last);
        await tap(tester, find.byTooltip('Remove summary label').last);

        // 3. Amount column together with Debit/Credit columns.
        await tap(
          tester,
          find.byType(DropdownButtonFormField<LayoutField>).at(1),
        );
        await tap(tester, find.text('Amount').last);
        await tap(tester, find.text('Continue'));
        expect(
          find.text('Use either an Amount column or Debit and Credit columns.'),
          findsOneWidget,
        );

        // 4. "Unsigned amount means" set while there is no single Amount column (0 Amount cols).
        await tap(
          tester,
          find.byType(DropdownButtonFormField<LayoutField>).at(1),
        );
        await tap(tester, find.text('Ignore').last);
        await tap(tester, find.byKey(const ValueKey('pdf-unsigned-null')));
        await tap(tester, find.text('Debit').last);
        await tap(tester, find.text('Continue'));
        expect(
          find.text('"Unsigned amount means" needs a single Amount column.'),
          findsOneWidget,
        );

        // Also with 2 Amount columns (remove Debit/Credit, set two cols to Amount).
        await tap(tester, find.byKey(const ValueKey('pdf-col-field-4-debit')));
        await tap(tester, find.text('Amount').last);
        await tap(tester, find.byKey(const ValueKey('pdf-col-field-5-credit')));
        await tap(tester, find.text('Amount').last);
        await tap(tester, find.text('Continue'));
        expect(
          find.text('"Unsigned amount means" needs a single Amount column.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'B-2: startFrom prefills columns, options, summary labels, matched header, and empty profile name',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final base = await startPdfIntake();
        final repo = BankProfileRepository(database, clock: clock, ids: ids);
        final profile = await repo.create(
          name: 'Saved Layout',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          signature: 'date|value|date|description|ref|debit|credit|balance',
          pdfLayout: PdfLayout(
            statementType: StatementType.bank,
            dateOrder: DateOrder.monthFirst,
            twoDigitYearCentury: 2000,
            dateHasTime: true,
            newestFirst: true,
            columns: [
              LayoutColumn(field: LayoutField.date, left: 35, right: 88),
              LayoutColumn(field: LayoutField.narration, left: 155, right: 245),
              LayoutColumn(field: LayoutField.debit, left: 295, right: 345),
              LayoutColumn(field: LayoutField.credit, left: 350, right: 410),
            ],
            summaryLabels: const {'Opening': 'openingBalance'},
          ),
        );

        final needs = IntakeNeedsLayout(
          pages: [IntakePdfPage(pageNumber: 1, lines: base.pages.first.lines)],
          initialPageNumber: 1,
          candidates: [profile],
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [servicesProvider.overrideWith((ref) async => services)],
            child: MaterialApp(
              home: PdfLayoutScreen(
                accountId: bank.id,
                result: needs,
                startFrom: profile,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Editor, preview, and Continue are immediately visible without tapping a line.
        expect(find.text('Continue'), findsOneWidget);
        expect(find.text('UNIQUE_MERCHANT_ROW_TEXT'), findsWidgets);
        expect(find.byTooltip('Remove column'), findsNWidgets(4));

        // Profile name starts empty.
        final nameField = tester.widget<TextField>(
          find.widgetWithText(TextField, 'Save as bank profile'),
        );
        expect(nameField.controller!.text, isEmpty);

        // Options and summary labels are prefilled.
        expect(
          find.byKey(const ValueKey('pdf-date-order-DateOrder.monthFirst')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<CheckboxListTile>(
                find.widgetWithText(
                  CheckboxListTile,
                  'Two-digit years are 20xx',
                ),
              )
              .value,
          isTrue,
        );
        expect(
          tester
              .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, 'Dates include a time'),
              )
              .value,
          isTrue,
        );
        expect(
          tester
              .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, 'Newest row first'),
              )
              .value,
          isTrue,
        );
        expect(find.widgetWithText(TextField, 'Opening'), findsOneWidget);
      },
    );
  });
}
