import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/bank_profiles_screen.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/import_review_screen.dart';
import 'package:expense_manager/app/import_screen.dart';
import 'package:expense_manager/app/incoming_files.dart';
import 'package:expense_manager/app/pdf_layout_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../helpers/synthetic_pdf.dart';

final class _Preset extends ReceivedFileNotifier {
  _Preset(this.file);
  final IncomingFile file;
  @override
  IncomingFile? build() => file;
}

class _FakeAppFiles extends AppFiles {
  PickedDocument? statement;

  @override
  Future<PickedDocument?> pickStatement() async => statement;
}

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late _FakeAppFiles files;
  late Account bank;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late InMemorySecretStore secrets;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expense-import-ui-');
    database = AppDatabase(NativeDatabase.memory());
    clock = FixedClock(DateTime.utc(2026, 4, 30));
    ids = SequentialIdGenerator(prefix: 'ui');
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
      name: 'HDFC Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 4, 1),
      openingBalance: const Money(100000),
    );
    await (database.update(database.accounts)
          ..where((t) => t.id.equals(bank.id)))
        .write(const AccountsCompanion(tracking: Value('statement')));

    files = _FakeAppFiles();
    secrets = InMemorySecretStore();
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
      platformFiles: files,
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

  Future<void> pumpWidget(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [servicesProvider.overrideWith((ref) async => services)],
        child: MaterialApp(home: Scaffold(body: home)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> drainIo(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  testWidgets(
    'tablet flow: pick CSV, map, review gate, classify, commit, coverage, undo with confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const csvText =
          'Statement Period,01/04/2026 to 30/04/2026\n'
          'Opening Balance,1000.00\n'
          'Closing Balance,800.00\n'
          'Date,Narration,Debit,Credit,Balance\n'
          '10/04/2026,SUPERMARKET,200.00,,800.00\n';
      files.statement = PickedDocument(
        name: 'april-2026.csv',
        bytes: Uint8List.fromList(utf8.encode(csvText)),
        mediaType: 'text/csv',
      );

      await pumpWidget(tester, const ImportScreen());
      expect(find.text('HDFC Bank'), findsWidgets);

      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      expect(find.text('Map statement columns'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Save as bank profile'),
        'HDFC CSV',
      );
      await tap(tester, find.text('Stage import'));

      // Review screen is open and reconciled.
      expect(find.byType(ImportReviewScreen), findsOneWidget);
      expect(find.text('Gate: reconciled · reconciled'), findsOneWidget);
      expect(find.text('SUPERMARKET'), findsOneWidget);

      // Update period to full month (2026-04-01..2026-04-30) via restageWithMetadata.
      await tap(tester, find.text('april-2026.csv'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Period start (YYYY-MM-DD)'),
        '2026-04-01',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Period end (YYYY-MM-DD)'),
        '2026-04-30',
      );
      await tap(tester, find.text('Apply details'));

      // Classify the row as Expense so undo will require confirmation.
      await tap(
        tester,
        find.widgetWithText(DropdownButtonFormField<TransactionKind>, 'Kind'),
      );
      await tap(tester, find.text('Expense').last);

      await tap(tester, find.text('Commit'));

      // Back on ImportScreen: committed batch appears and coverage shows ✓.
      expect(find.byType(ImportScreen), findsOneWidget);
      expect(find.text('april-2026.csv'), findsOneWidget);
      expect(find.textContaining('committed · reconciled'), findsOneWidget);
      await tester.ensureVisible(
        find.text('Statement coverage (last 12 months)'),
      );
      expect(find.text('✓', skipOffstage: false), findsOneWidget);

      // Undo triggers confirmation because the entry was classified.
      await tap(tester, find.text('Undo'));
      expect(
        find.textContaining('classified/reviewed entries'),
        findsOneWidget,
      );
      await tap(tester, find.text('Confirm'));

      expect(find.textContaining('undone · reconciled'), findsOneWidget);
    },
  );

  testWidgets(
    'phone-size review screen renders badges, duplicates, and pair suggestions without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final card = await services.personal.createAccount(
        name: 'Rewards Card',
        type: AccountType.creditCard,
        openingDate: LocalDate(2026, 4, 1),
        openingBalance: const Money(-20000),
      );
      final repo = ImportRepository(database, clock: clock, ids: ids);

      // Existing committed batch on bank with one row matching row 0 (duplicate).
      final priorBankBatch = await repo.stage(
        accountId: bank.id,
        fileHash: 'hash-prior-bank',
        sourceName: 'prior.csv',
        statementType: StatementType.bank,
        statement: ParsedStatement(
          parserId: 'csv-mapped/v1',
          metadata: StatementMetadata(
            periodStart: LocalDate(2026, 4, 1),
            periodEnd: LocalDate(2026, 4, 10),
            openingBalance: const Money(100000),
            closingBalance: const Money(95000),
          ),
          rows: [
            ParsedRow(
              ordinal: 0,
              date: LocalDate(2026, 4, 5),
              narration: 'COFFEE SHOP',
              amount: const Money(5000),
              direction: EntryDirection.debit,
              reference: 'REF-DUP',
            ),
          ],
        ),
      );
      await repo.commit(priorBankBatch);

      // Committed batch on card with an unclassified credit matching row 1 (pair).
      final cardBatch = await repo.stage(
        accountId: card.id,
        fileHash: 'hash-card',
        sourceName: 'card.csv',
        statementType: StatementType.creditCard,
        statement: ParsedStatement(
          parserId: 'csv-mapped/v1',
          metadata: StatementMetadata(
            type: StatementType.creditCard,
            periodStart: LocalDate(2026, 4, 1),
            periodEnd: LocalDate(2026, 4, 30),
            openingBalance: const Money(20000),
            closingBalance: Money.zero,
          ),
          rows: [
            ParsedRow(
              ordinal: 0,
              date: LocalDate(2026, 4, 15),
              narration: 'BBPS PAYMENT RECEIVED',
              amount: const Money(20000),
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      await repo.commit(cardBatch);

      // New staged bank batch with duplicate, pair candidate, and extra_cells issue.
      const bankCsv =
          'Statement Period,05/04/2026 to 30/04/2026\n'
          'Opening Balance,950.00\n'
          'Closing Balance,750.00\n'
          'Date,Narration,Debit,Credit,Reference\n'
          '05/04/2026,COFFEE SHOP,50.00,,REF-DUP\n'
          '14/04/2026,CC PAYMENT BILLDESK,200.00,,REF-PAY,EXTRA\n';
      final intakeRes = await services.imports.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode(bankCsv)),
        sourceName: 'late-april.csv',
      );
      expect(intakeRes, isA<IntakeNeedsMapping>());
      final batchId = await services.imports.stageWithMapping(
        accountId: bank.id,
        mapping: (intakeRes as IntakeNeedsMapping).suggested!,
        statementType: StatementType.bank,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('Duplicate'), 150);
      expect(find.text('Duplicate'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('extra_cells'), 150);
      expect(find.text('extra_cells'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Link to Rewards Card'), 150);
      expect(find.text('Link to Rewards Card'), findsOneWidget);

      await tap(tester, find.text('Link to Rewards Card'));
      await tester.scrollUntilVisible(
        find.textContaining('Linked to Rewards Card'),
        -150,
      );
      expect(find.textContaining('Linked to Rewards Card'), findsOneWidget);
    },
  );

  Future<Uint8List> buildSynthBankPdf({
    String from = '01/04/2026',
    String to = '30/04/2026',
    required String opening,
    required String closing,
    required String date,
    required String desc,
    required String debit,
    required String bal,
  }) => buildSyntheticPdf([
    [
      const PdfText('SAMPLE BANK LIMITED', 40, 20, size: 12),
      PdfText('Statement From: $from', 40, 36),
      PdfText('Statement To: $to', 240, 36),
      PdfText('Opening Balance: $opening', 40, 50),
      const PdfText('Date', SyntheticColumns.date, 70),
      const PdfText('Description', SyntheticColumns.description, 70),
      const PdfText('Ref No', SyntheticColumns.reference, 70),
      const PdfText('Debit', SyntheticColumns.debit, 70),
      const PdfText('Credit', SyntheticColumns.credit, 70),
      const PdfText('Balance', SyntheticColumns.balance, 70),
      PdfText(date, SyntheticColumns.date, 88),
      PdfText(desc, SyntheticColumns.description, 88),
      const PdfText('REF001', SyntheticColumns.reference, 88),
      PdfText(debit, SyntheticColumns.debit, 88),
      PdfText(bal, SyntheticColumns.balance, 88),
      PdfText('Closing Balance: $closing', 40, 110),
    ],
  ]);

  testWidgets(
    'tablet PDF flow: pick synthetic PDF, assign layout, auto-match next, and archive profile',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      files.statement = PickedDocument(
        name: 'april.pdf',
        bytes: await buildSynthBankPdf(
          opening: '1,000.00',
          closing: '800.00',
          date: '05/04/2026',
          desc: 'GROCERY MART',
          debit: '200.00',
          bal: '800.00',
        ),
        mediaType: 'application/pdf',
      );

      await pumpWidget(tester, const ImportScreen());
      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      await drainIo(tester);
      expect(find.byType(PdfLayoutScreen), findsOneWidget);

      await tap(tester, find.textContaining('Description'));
      expect(find.text('GROCERY'), findsOneWidget);

      for (final (label, target) in const [
        ('Statement From', 'Period start'),
        ('Statement To', 'Period end'),
        ('Opening Balance', 'Opening balance'),
        ('Closing Balance', 'Closing balance'),
      ]) {
        await tap(tester, find.text('Add label'));
        await tester.enterText(
          find.widgetWithText(TextField, 'Label text').last,
          label,
        );
        if (target != 'Opening balance') {
          await tap(
            tester,
            find.widgetWithText(DropdownButtonFormField<String>, 'Field').last,
          );
          await tap(tester, find.text(target).last);
        }
      }

      await tester.enterText(
        find.widgetWithText(TextField, 'Save as bank profile'),
        'Synth Bank PDF',
      );
      await tap(tester, find.text('Continue'));

      expect(find.byType(ImportReviewScreen), findsOneWidget);
      expect(find.text('Gate: reconciled · reconciled'), findsOneWidget);
      expect(find.text('Total due'), findsNothing);

      await tap(tester, find.text('Commit'));
      expect(find.byType(ImportScreen), findsOneWidget);

      // Next month with new bytes auto-matches straight to review.
      files.statement = PickedDocument(
        name: 'may.pdf',
        bytes: await buildSynthBankPdf(
          from: '01/05/2026',
          to: '31/05/2026',
          opening: '800.00',
          closing: '700.00',
          date: '10/05/2026',
          desc: 'METRO PASS',
          debit: '100.00',
          bal: '700.00',
        ),
        mediaType: 'application/pdf',
      );
      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      await drainIo(tester);
      expect(find.byType(PdfLayoutScreen), findsNothing);
      expect(find.byType(ImportReviewScreen), findsOneWidget);
      expect(find.text('Gate: reconciled · reconciled'), findsOneWidget);

      await tap(tester, find.text('Discard'));
      await tap(tester, find.text('Confirm'));
      expect(find.byType(ImportScreen), findsOneWidget);

      // Archive the profile -> same PDF now asks for a layout again.
      await tap(tester, find.text('Bank profiles'));
      expect(find.byType(BankProfilesScreen), findsOneWidget);
      await tap(tester, find.text('Archive'));
      await tap(tester, find.text('Confirm'));
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      await drainIo(tester);
      expect(find.byType(PdfLayoutScreen), findsOneWidget);

      // Backing out clears intake.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(() => services.imports.proposeColumnsFor(0), throwsStateError);
    },
  );

  testWidgets(
    'encrypted PDF password dialog: wrong then right, remember, auto-unlock, review update, and forget',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var acceptedPw = 'right-pw';
      var docCounter = 0;
      final pwServices = AppServices(
        database: database,
        encryptedFiles: services.encryptedFiles,
        personal: services.personal,
        categories: services.categories,
        attachments: services.attachments,
        settings: services.settings,
        backups: services.backups,
        clock: clock,
        platformFiles: files,
        secrets: secrets,
        imports: ImportService(
          database,
          clock: clock,
          ids: ids,
          secrets: secrets,
          pdfExtract:
              (
                bytes, {
                required sourceName,
                passwordPrompt,
                required maxPasswordAttempts,
              }) async {
                var attempts = 0;
                while (attempts < maxPasswordAttempts) {
                  final pw = await passwordPrompt!(
                    previousAttemptFailed: attempts > 0,
                  );
                  if (pw == null) break;
                  attempts++;
                  if (pw == acceptedPw) {
                    docCounter++;
                    return ExtractedDocument(
                      sourceName: sourceName,
                      pages: [
                        ExtractedPage(
                          pageNumber: 1,
                          width: 595,
                          height: 842,
                          lines: [
                            ExtractedLine([
                              const ExtractedWord(
                                text: 'Date',
                                left: 40,
                                top: 40,
                                right: 80,
                                bottom: 50,
                              ),
                              const ExtractedWord(
                                text: 'Description',
                                left: 110,
                                top: 40,
                                right: 180,
                                bottom: 50,
                              ),
                              const ExtractedWord(
                                text: 'Debit',
                                left: 220,
                                top: 40,
                                right: 260,
                                bottom: 50,
                              ),
                            ]),
                            ExtractedLine([
                              const ExtractedWord(
                                text: '05/04/2026',
                                left: 40,
                                top: 60,
                                right: 95,
                                bottom: 70,
                              ),
                              ExtractedWord(
                                text: 'ITEM_$docCounter',
                                left: 110,
                                top: 60,
                                right: 165,
                                bottom: 70,
                              ),
                              const ExtractedWord(
                                text: '100.00',
                                left: 220,
                                top: 60,
                                right: 260,
                                bottom: 70,
                              ),
                            ]),
                          ],
                        ),
                      ],
                    );
                  }
                }
                throw attempts > 0
                    ? const PdfWrongPasswordException()
                    : const PdfPasswordRequiredException();
              },
        ),
      );

      files.statement = PickedDocument(
        name: 'enc1.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nenc1')),
        mediaType: 'application/pdf',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => pwServices)],
          child: const MaterialApp(home: Scaffold(body: ImportScreen())),
        ),
      );
      await tester.pumpAndSettle();

      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      expect(
        find.text('This statement is password protected.'),
        findsOneWidget,
      );
      expect(find.text('That password did not open the file.'), findsNothing);

      await tap(tester, find.byTooltip('Show password'));
      expect(find.byTooltip('Hide password'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'wrong-pw',
      );
      await tap(tester, find.text('Open'));

      expect(find.text('That password did not open the file.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'right-pw',
      );
      await tap(tester, find.text('Open'));

      expect(find.byType(PdfLayoutScreen), findsOneWidget);
      await tap(tester, find.textContaining('Description'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Save as bank profile'),
        'Enc Bank',
      );
      await tester.pump();
      await tap(
        tester,
        find.text("Remember this statement's password on this device"),
      );
      await tap(tester, find.text('Continue'));

      expect(find.byType(ImportReviewScreen), findsOneWidget);
      await tap(tester, find.text('Accept as incomplete'));
      await tap(tester, find.text('Commit'));

      // Next import uses remembered password without showing the dialog.
      files.statement = PickedDocument(
        name: 'enc2.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nenc2')),
        mediaType: 'application/pdf',
      );
      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      expect(find.text('This statement is password protected.'), findsNothing);
      expect(find.byType(ImportReviewScreen), findsOneWidget);
      expect(find.text('Update the remembered password'), findsNothing);
      await tap(tester, find.text('Discard'));
      await tap(tester, find.text('Confirm'));

      // Password changes on bank side -> prompt appears, then review offers update.
      acceptedPw = 'new-pw';
      files.statement = PickedDocument(
        name: 'enc3.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nenc3')),
        mediaType: 'application/pdf',
      );
      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      expect(find.text('That password did not open the file.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'new-pw',
      );
      await tap(tester, find.text('Open'));

      expect(find.byType(ImportReviewScreen), findsOneWidget);
      expect(find.text('Update the remembered password'), findsOneWidget);
      await tap(tester, find.text('Update the remembered password'));
      expect(find.text('Password saved.'), findsOneWidget);
      expect(find.text('Update the remembered password'), findsNothing);
      await tap(tester, find.text('Discard'));
      await tap(tester, find.text('Confirm'));

      // Forget password on BankProfilesScreen -> next import prompts again.
      await tap(tester, find.text('Bank profiles'));
      await tap(tester, find.text('Forget password'));
      await tap(tester, find.text('Confirm'));
      await tester.pageBack();
      await tester.pumpAndSettle();

      files.statement = PickedDocument(
        name: 'enc4.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nenc4')),
        mediaType: 'application/pdf',
      );
      await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
      expect(
        find.text('This statement is password protected.'),
        findsOneWidget,
      );
      await tap(tester, find.text('Cancel'));
    },
  );

  testWidgets(
    'credit card PDF review shows Total due, Minimum due, and Payment due date',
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
      final repo = ImportRepository(database, clock: clock, ids: ids);
      final batchId = await repo.stage(
        accountId: card.id,
        fileHash: 'card-due-hash',
        sourceName: 'card.pdf',
        statementType: StatementType.creditCard,
        statement: ParsedStatement(
          parserId: 'pdf-layout/v1',
          metadata: StatementMetadata(
            type: StatementType.creditCard,
            periodStart: LocalDate(2026, 4, 1),
            periodEnd: LocalDate(2026, 4, 30),
            openingBalance: Money.zero,
            closingBalance: const Money(125000),
          ),
          cardDue: CardDueInfo(
            totalDue: const Money(125000),
            minimumDue: null,
            dueDate: LocalDate(2026, 5, 18),
          ),
          rows: [
            ParsedRow(
              ordinal: 0,
              date: LocalDate(2026, 4, 5),
              narration: 'DINER SPOT',
              amount: const Money(125000),
              direction: EntryDirection.debit,
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Total due'), findsOneWidget);
      expect(find.text('₹1,250.00'), findsOneWidget);
      expect(find.text('Minimum due'), findsOneWidget);
      expect(find.text('not printed'), findsOneWidget);
      expect(find.text('Payment due date'), findsOneWidget);
      expect(find.text('2026-05-18'), findsOneWidget);
    },
  );

  testWidgets('undo confirmation counts schedule matches (TASK-052)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = ImportRepository(database, clock: clock, ids: ids);
    final batchId = await repo.stage(
      accountId: bank.id,
      fileHash: 'matched-hash',
      sourceName: 'matched.csv',
      statementType: StatementType.bank,
      statement: ParsedStatement(
        parserId: 'csv/v1',
        metadata: StatementMetadata(
          type: StatementType.bank,
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(80000),
        ),
        rows: [
          ParsedRow(
            ordinal: 0,
            date: LocalDate(2026, 4, 10),
            narration: 'LANDLORD',
            amount: const Money(20000),
            direction: EntryDirection.debit,
          ),
        ],
      ),
    );
    await repo.commit(batchId);
    final entry = (await services.personal.transactions(accountId: bank.id))
        .single;
    final recurring = RecurringRepository(database, clock: clock, ids: ids);
    final rent = await recurring.create(
      name: 'Rent',
      type: ScheduleType.rent,
      dayOfMonth: 10,
      accountId: bank.id,
      startMonth: YearMonth(2026, 4),
      amount: const Money(20000),
    );
    await recurring.recordMatch(rent.id, YearMonth(2026, 4), entry.id);

    await pumpWidget(tester, const ImportScreen());
    await tap(tester, find.text('Undo'));
    expect(
      find.text(
        'Undoing removes 0 classified/reviewed entries and 0 receipt links '
        'and 1 schedule matches. Continue?',
      ),
      findsOneWidget,
    );
    await tap(tester, find.text('Confirm'));
    expect(find.textContaining('undone · reconciled'), findsOneWidget);
    expect(await database.select(database.expectedEntries).get(), isEmpty);
  });

  testWidgets('undo confirmation counts tagged entries (TASK-062)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = ImportRepository(database, clock: clock, ids: ids);
    final batchId = await repo.stage(
      accountId: bank.id,
      fileHash: 'labels-hash',
      sourceName: 'labels.csv',
      statementType: StatementType.bank,
      statement: ParsedStatement(
        parserId: 'csv/v1',
        metadata: StatementMetadata(
          type: StatementType.bank,
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(70000),
        ),
        rows: [
          ParsedRow(
            ordinal: 0,
            date: LocalDate(2026, 4, 10),
            narration: 'LANDLORD',
            amount: const Money(20000),
            direction: EntryDirection.debit,
          ),
          ParsedRow(
            ordinal: 1,
            date: LocalDate(2026, 4, 12),
            narration: 'GROCER',
            amount: const Money(10000),
            direction: EntryDirection.debit,
          ),
        ],
      ),
    );
    await repo.commit(batchId);
    final entries = await services.personal.transactions(accountId: bank.id);
    expect(entries, hasLength(2));
    final rentEntry = entries.firstWhere((e) => e.amount == const Money(20000));
    final recurring = RecurringRepository(database, clock: clock, ids: ids);
    final rent = await recurring.create(
      name: 'Rent',
      type: ScheduleType.rent,
      dayOfMonth: 10,
      accountId: bank.id,
      startMonth: YearMonth(2026, 4),
      amount: const Money(20000),
    );
    await recurring.recordMatch(rent.id, YearMonth(2026, 4), rentEntry.id);
    await database.customStatement(
      "INSERT INTO tags (id, name) VALUES ('tag-trip', 'Goa trip')",
    );
    for (final entry in entries) {
      await database.customStatement(
        'INSERT INTO entry_tags (entry_id, tag_id) VALUES (?, ?)',
        [entry.id, 'tag-trip'],
      );
    }

    await pumpWidget(tester, const ImportScreen());
    await tap(tester, find.text('Undo'));
    expect(
      find.text(
        'Undoing removes 0 classified/reviewed entries and 0 receipt links '
        'and 1 schedule matches and 2 tagged entries. Continue?',
      ),
      findsOneWidget,
    );
    await tap(tester, find.text('Cancel'));
    expect(await database.select(database.entryTags).get(), hasLength(2));

    // Without tags the sentence has no tagged part.
    await database.customStatement('DELETE FROM entry_tags');
    await tap(tester, find.text('Undo'));
    expect(
      find.text(
        'Undoing removes 0 classified/reviewed entries and 0 receipt links '
        'and 1 schedule matches. Continue?',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('tagged'), findsNothing);
    await tap(tester, find.text('Confirm'));
    expect(find.textContaining('undone · reconciled'), findsOneWidget);
  });

  group('received file', () {
    const receivedCsv =
        'Statement Period,01/04/2026 to 30/04/2026\n'
        'Opening Balance,1000.00\n'
        'Closing Balance,800.00\n'
        'Date,Narration,Debit,Credit,Balance\n'
        '10/04/2026,SUPERMARKET,200.00,,800.00\n';

    IncomingFile csvFile([String name = 'shared-april.csv']) => IncomingFile(
      bytes: Uint8List.fromList(utf8.encode(receivedCsv)),
      name: name,
      mimeType: 'text/csv',
    );

    Future<ProviderContainer> pumpReceived(
      WidgetTester tester,
      IncomingFile file,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            servicesProvider.overrideWith((ref) async => services),
            receivedFileProvider.overrideWith(() => _Preset(file)),
          ],
          child: const MaterialApp(home: Scaffold(body: ImportScreen())),
        ),
      );
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(
        tester.element(find.byType(ImportScreen)),
      );
    }

    testWidgets('Continue runs the same intake as a picked file', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = await pumpReceived(tester, csvFile());
      expect(find.text('Received: shared-april.csv'), findsOneWidget);
      expect(
        find.text('Choose the account for this statement'),
        findsOneWidget,
      );

      await tap(tester, find.text('Continue'));
      expect(find.text('Map statement columns'), findsOneWidget);
      expect(container.read(receivedFileProvider), isNull);

      await tap(tester, find.text('Stage import'));
      expect(find.byType(ImportReviewScreen), findsOneWidget);
      expect(find.text('Gate: reconciled · reconciled'), findsOneWidget);
      expect(find.text('shared-april.csv'), findsOneWidget);
    });

    testWidgets('Dismiss drops the file and its name from the screen', (
      tester,
    ) async {
      final container = await pumpReceived(tester, csvFile('secret-x.csv'));
      expect(find.textContaining('secret-x.csv'), findsOneWidget);

      await tap(tester, find.text('Dismiss'));
      expect(container.read(receivedFileProvider), isNull);
      expect(find.text('Choose the account for this statement'), findsNothing);
      expect(
        find.textContaining('secret-x.csv', skipOffstage: false),
        findsNothing,
      );
      expect(await services.imports.batches(bank.id), isEmpty);
    });

    testWidgets('a PNG named .csv with MIME text/csv is decided by its bytes', (
      tester,
    ) async {
      final png = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR chunk
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
      ]);
      // The received file gets exactly what intake gives these bytes.
      // sniffSource recognises the PNG signature, so intake refuses the file
      // as unsupported (TASK-045); nothing is staged and no mapping is asked.
      final expected = await services.imports.intake(
        accountId: bank.id,
        bytes: png,
        sourceName: 'image.csv',
      );
      services.imports.cancelIntake();
      expect(expected, isA<IntakeUnsupported>());

      final container = await pumpReceived(
        tester,
        IncomingFile(bytes: png, name: 'image.csv', mimeType: 'text/csv'),
      );
      await tap(tester, find.text('Continue'));
      expect(find.text('Map statement columns'), findsNothing);
      expect(
        find.text(
          'This file is not a statement. Choose a PDF, XLSX or CSV file.',
        ),
        findsOneWidget,
      );
      // The intake returned, so the card is gone.
      expect(container.read(receivedFileProvider), isNull);
      expect(find.text('Choose the account for this statement'), findsNothing);
      expect(await services.imports.batches(bank.id), isEmpty);
    });

    group('while the intake runs', () {
      IncomingFile pdfFile(String name) => IncomingFile(
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\n$name')),
        name: name,
        mimeType: 'application/pdf',
      );

      Future<ProviderContainer> pumpWithExtract(
        WidgetTester tester,
        IncomingFile file,
        PdfExtract extract,
      ) async {
        final custom = AppServices(
          database: database,
          encryptedFiles: services.encryptedFiles,
          personal: services.personal,
          categories: services.categories,
          attachments: services.attachments,
          settings: services.settings,
          backups: services.backups,
          clock: clock,
          platformFiles: files,
          secrets: secrets,
          imports: ImportService(
            database,
            clock: clock,
            ids: ids,
            secrets: secrets,
            pdfExtract: extract,
          ),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              servicesProvider.overrideWith((ref) async => custom),
              receivedFileProvider.overrideWith(() => _Preset(file)),
            ],
            child: const MaterialApp(home: Scaffold(body: ImportScreen())),
          ),
        );
        await tester.pumpAndSettle();
        return ProviderScope.containerOf(
          tester.element(find.byType(ImportScreen)),
        );
      }

      testWidgets('the card stays when the intake throws', (tester) async {
        final container = await pumpWithExtract(tester, pdfFile('x.pdf'), (
          bytes, {
          required sourceName,
          passwordPrompt,
          required maxPasswordAttempts,
        }) async {
          throw Exception('boom');
        });

        await tap(tester, find.text('Continue'));

        expect(find.text('Operation failed.'), findsOneWidget);
        expect(container.read(receivedFileProvider), isNotNull);
        expect(find.text('Received: x.pdf'), findsOneWidget);
      });

      testWidgets('a file that arrives meanwhile is not dropped', (
        tester,
      ) async {
        final pending = Completer<ExtractedDocument>();
        final first = pdfFile('first.pdf');
        final second = pdfFile('second.pdf');
        final container = await pumpWithExtract(
          tester,
          first,
          (
            bytes, {
            required sourceName,
            passwordPrompt,
            required maxPasswordAttempts,
          }) => pending.future,
        );

        await tap(tester, find.text('Continue'));
        expect(
          container.read(receivedFileProvider),
          same(first),
          reason: 'the file is kept until its intake has returned',
        );

        container.read(receivedFileProvider.notifier).set(second);
        await tester.pump();
        pending.completeError(
          const StatementExtractionException('Could not read it.'),
        );
        await tester.pumpAndSettle();

        expect(find.text('Could not read it.'), findsOneWidget);
        expect(container.read(receivedFileProvider), same(second));
        expect(find.text('Received: second.pdf'), findsOneWidget);
      });
    });

    for (final name in ['', '  ']) {
      testWidgets('the name "$name" is shown as Received file', (tester) async {
        await pumpReceived(tester, csvFile(name));

        expect(find.text('Received file'), findsOneWidget);
        expect(find.textContaining('Received:'), findsNothing);
      });
    }
    testWidgets('phone-size Received card renders without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await pumpReceived(
        tester,
        csvFile('a-very-long-statement-name-from-the-bank-2026-04.csv'),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Continue'), findsOneWidget);
      expect(find.text('Dismiss'), findsOneWidget);
    });
  });

  testWidgets(
    'phone-size review screen names the rule behind a default, a deleted '
    'rule and a rule hint without overflow (TASK-049)',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final cash = await services.personal.createAccount(
        name: 'Pocket Cash',
        type: AccountType.cash,
        openingDate: LocalDate(2026, 4, 1),
      );
      final rules = RuleRepository(database, clock: clock, ids: ids);
      await rules.create(
        name: 'Cafe rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('cafe')],
        actions: RuleActions(kind: TransactionKind.expense, categoryId: 'food'),
      );
      final bookRule = await rules.create(
        name: 'Book rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('book store')],
        actions: RuleActions(
          kind: TransactionKind.expense,
          categoryId: 'shopping',
        ),
      );
      await rules.create(
        name: 'ATM rule',
        source: RuleSource.manual,
        conditions: [NarrationContains('atm wdl')],
        actions: RuleActions(
          movementHint: MovementHint(
            kind: TransactionKind.transfer,
            counterAccountId: cash.id,
          ),
        ),
      );

      const csv =
          'Statement Period,01/04/2026 to 30/04/2026\n'
          'Opening Balance,1000.00\n'
          'Closing Balance,971.00\n'
          'Date,Narration,Debit,Credit,Balance\n'
          '02/04/2026,CAFE MOCHA,5.00,,995.00\n'
          '03/04/2026,BOOK STORE,4.00,,991.00\n'
          '04/04/2026,ATM WDL MG ROAD,20.00,,971.00\n';
      final intakeRes = await services.imports.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode(csv)),
        sourceName: 'rules-april.csv',
      );
      final batchId = await services.imports.stageWithMapping(
        accountId: bank.id,
        mapping: (intakeRes as IntakeNeedsMapping).suggested!,
        statementType: StatementType.bank,
      );
      // Staging gave the book row its rule default; the rule is gone now.
      await rules.delete(bookRule.id);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(find.text('Rule: Cafe rule'), 150);
      expect(find.text('Rule: Cafe rule'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Rule: (deleted)'), 150);
      expect(find.text('Rule: (deleted)'), findsOneWidget);
      const hint = 'Rule ATM rule suggests a transfer to Pocket Cash';
      await tester.scrollUntilVisible(find.text(hint), 150);
      expect(find.text(hint), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'review screen names the schedule of a default; "Not this schedule" '
    'keeps the category; "Match to" classifies an unclassified row '
    '(TASK-053)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final april = YearMonth(2026, 4);
      final recurring = RecurringRepository(database, clock: clock, ids: ids);
      final rent = await recurring.create(
        name: 'Flat rent',
        type: ScheduleType.rent,
        dayOfMonth: 3,
        accountId: bank.id,
        categoryId: 'rent',
        startMonth: april,
        amount: const Money(25000),
      );
      final netflix = await recurring.create(
        name: 'Netflix',
        type: ScheduleType.subscription,
        dayOfMonth: 8,
        accountId: bank.id,
        categoryId: 'subscriptions',
        startMonth: april,
        amount: const Money(649),
      );

      // Two rows fit Netflix, so neither is preselected.
      const csv =
          'Statement Period,01/04/2026 to 30/04/2026\n'
          'Opening Balance,1000.00\n'
          'Closing Balance,737.02\n'
          'Date,Narration,Debit,Credit,Balance\n'
          '03/04/2026,RENT TO LANDLORD,250.00,,750.00\n'
          '08/04/2026,NETFLIX ONE,6.49,,743.51\n'
          '09/04/2026,NETFLIX TWO,6.49,,737.02\n';
      final intakeRes = await services.imports.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode(csv)),
        sourceName: 'schedules-april.csv',
      );
      final batchId = await services.imports.stageWithMapping(
        accountId: bank.id,
        mapping: (intakeRes as IntakeNeedsMapping).suggested!,
        statementType: StatementType.bank,
      );
      Future<Map<int, RowDecision>> decisions() async =>
          (await services.imports.draft(batchId)).decisions;
      expect((await decisions())[0]!.scheduleId, rent.id);
      expect((await decisions())[1]!.scheduleId, isNull);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Schedule: Flat rent, Apr 2026'),
        150,
      );
      expect(find.text('Schedule: Flat rent, Apr 2026'), findsOneWidget);

      await tap(tester, find.byTooltip('Row action').first);
      expect(find.text('Match to Flat rent, Apr 2026'), findsNothing);
      await tap(tester, find.text('Not this schedule'));
      final unmatched = (await decisions())[0]!;
      expect(unmatched.scheduleId, isNull);
      expect(unmatched.scheduleMonth, isNull);
      expect(unmatched.kind, TransactionKind.expense);
      expect(unmatched.categoryId, 'rent');
      expect(find.text('Schedule: Flat rent, Apr 2026'), findsNothing);

      await tester.scrollUntilVisible(find.text('NETFLIX ONE'), 150);
      await tap(tester, find.byTooltip('Row action').at(1));
      expect(find.text('Not this schedule'), findsNothing);
      await tap(tester, find.text('Match to Netflix, Apr 2026'));
      expect(
        (await decisions())[1],
        RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          categoryId: 'subscriptions',
          scheduleId: netflix.id,
          scheduleMonth: april,
        ),
      );
      await tester.scrollUntilVisible(
        find.text('Schedule: Netflix, Apr 2026'),
        150,
      );
      expect(find.text('Schedule: Netflix, Apr 2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'changing the category or kind of a schedule-matched row keeps the '
    'match (TASK-053)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final april = YearMonth(2026, 4);
      final rent = await RecurringRepository(database, clock: clock, ids: ids)
          .create(
            name: 'Flat rent',
            type: ScheduleType.rent,
            dayOfMonth: 3,
            accountId: bank.id,
            categoryId: 'rent',
            startMonth: april,
            amount: const Money(25000),
          );
      const csv =
          'Statement Period,01/04/2026 to 30/04/2026\n'
          'Opening Balance,1000.00\n'
          'Closing Balance,750.00\n'
          'Date,Narration,Debit,Credit,Balance\n'
          '03/04/2026,RENT TO LANDLORD,250.00,,750.00\n';
      final intakeRes = await services.imports.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode(csv)),
        sourceName: 'rent-april.csv',
      );
      final batchId = await services.imports.stageWithMapping(
        accountId: bank.id,
        mapping: (intakeRes as IntakeNeedsMapping).suggested!,
        statementType: StatementType.bank,
      );
      Future<RowDecision> decision() async =>
          (await services.imports.draft(batchId)).decisions[0]!;
      expect((await decision()).scheduleId, rent.id);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [servicesProvider.overrideWith((ref) async => services)],
          child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
        ),
      );
      await tester.pumpAndSettle();
      const caption = 'Schedule: Flat rent, Apr 2026';
      await tester.scrollUntilVisible(find.text(caption), 150);

      await tap(
        tester,
        find.widgetWithText(DropdownButtonFormField<String>, 'Category'),
      );
      // The menu opens on the selected "Housing › Rent"; its parent is next.
      await tap(tester, find.text('Housing').last);
      final recategorised = await decision();
      expect(recategorised.kind, TransactionKind.expense);
      expect(recategorised.categoryId, 'housing');
      expect(recategorised.scheduleId, rent.id);
      expect(recategorised.scheduleMonth, april);
      expect(find.text(caption), findsOneWidget);

      await tap(
        tester,
        find.widgetWithText(DropdownButtonFormField<TransactionKind>, 'Kind'),
      );
      await tap(tester, find.text('Adjustment').last);
      final rekinded = await decision();
      expect(rekinded.kind, TransactionKind.adjustment);
      expect(rekinded.scheduleId, rent.id);
      expect(rekinded.scheduleMonth, april);
      expect(find.text(caption), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  group('TASK-059 review UI fixes (A-5, B-2)', () {
    testWidgets(
      'A-5: multiple manual-match candidates show one Adopt existing item per candidate and store the chosen id; single candidate keeps one item',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final m1 = await services.personal.addManual(
          accountId: bank.id,
          date: LocalDate(2026, 4, 10),
          amount: const Money(5000),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          narration: 'Manual first',
        );
        final m2 = await services.personal.addManual(
          accountId: bank.id,
          date: LocalDate(2026, 4, 11),
          amount: const Money(5000),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          narration: 'Manual second',
        );
        final m3 = await services.personal.addManual(
          accountId: bank.id,
          date: LocalDate(2026, 4, 20),
          amount: const Money(7500),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          narration: 'Single manual',
        );

        const csv =
            'Statement Period,01/04/2026 to 30/04/2026\n'
            'Opening Balance,1000.00\n'
            'Closing Balance,875.00\n'
            'Date,Narration,Debit,Credit,Balance\n'
            '10/04/2026,CARD SWIPE ONE,50.00,,950.00\n'
            '20/04/2026,CARD SWIPE TWO,75.00,,875.00\n';
        final intakeRes = await services.imports.intake(
          accountId: bank.id,
          bytes: Uint8List.fromList(utf8.encode(csv)),
          sourceName: 'adopt-choice.csv',
        );
        final batchId = await services.imports.stageWithMapping(
          accountId: bank.id,
          mapping: (intakeRes as IntakeNeedsMapping).suggested!,
          statementType: StatementType.bank,
        );

        final sug = await services.imports.suggestions(batchId);
        expect(sug.manualMatches[0], [m1.id, m2.id]);
        expect(sug.manualMatches[1], [m3.id]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [servicesProvider.overrideWith((ref) async => services)],
            child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
          ),
        );
        await tester.pumpAndSettle();

        // Row 0 has two manual matches -> labelled items in candidate order.
        await tester.scrollUntilVisible(find.text('CARD SWIPE TWO'), 150);
        await tap(tester, find.byTooltip('Row action').first);
        expect(
          find.text('Adopt existing: 2026-04-10 · ₹50.00'),
          findsOneWidget,
        );
        expect(
          find.text('Adopt existing: 2026-04-11 · ₹50.00'),
          findsOneWidget,
        );
        await tap(tester, find.text('Adopt existing: 2026-04-11 · ₹50.00'));

        final dec0 = (await services.imports.draft(batchId)).decisions[0]!;
        expect(dec0.action, RowAction.adoptExisting);
        expect(dec0.matchedEntryId, m2.id);

        final menuButton = tester
            .widgetList<
              PopupMenuButton<({RowAction action, String? matchedEntryId})>
            >(
              find.byType(
                PopupMenuButton<({RowAction action, String? matchedEntryId})>,
              ),
            )
            .first;
        expect(menuButton.initialValue, (
          action: RowAction.adoptExisting,
          matchedEntryId: m2.id,
        ));

        // Row 1 has one manual match -> plain "Adopt existing" item.
        await tap(tester, find.byTooltip('Row action').at(1));
        expect(find.text('Adopt existing'), findsWidgets);
        await tap(tester, find.text('Adopt existing').last);
        final dec1 = (await services.imports.draft(batchId)).decisions[1]!;
        expect(dec1.action, RowAction.adoptExisting);
        expect(dec1.matchedEntryId, m3.id);
      },
    );

    testWidgets(
      'B-2: Use a different layout appears only for profile-staged PDFs, opens prefilled layout screen, and replaces or cancels',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // 1. Manually laid-out PDF (even when saved as profile) does NOT show the button.
        files.statement = PickedDocument(
          name: 'april.pdf',
          bytes: await buildSynthBankPdf(
            opening: '1,000.00',
            closing: '800.00',
            date: '05/04/2026',
            desc: 'GROCERY MART',
            debit: '200.00',
            bal: '800.00',
          ),
          mediaType: 'application/pdf',
        );
        await pumpWidget(tester, const ImportScreen());
        await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
        await drainIo(tester);
        expect(find.byType(PdfLayoutScreen), findsOneWidget);

        await tap(tester, find.textContaining('Description'));
        await tester.enterText(
          find.widgetWithText(TextField, 'Save as bank profile'),
          'Synth Bank PDF',
        );
        await tap(tester, find.text('Continue'));
        expect(find.byType(ImportReviewScreen), findsOneWidget);
        expect(find.text('Use a different layout'), findsNothing);

        await tap(tester, find.text('Discard'));
        await tap(tester, find.text('Confirm'));
        expect(find.byType(ImportScreen), findsOneWidget);

        // 2. Profile-staged PDF auto-match DOES show "Use a different layout".
        files.statement = PickedDocument(
          name: 'may.pdf',
          bytes: await buildSynthBankPdf(
            from: '01/05/2026',
            to: '31/05/2026',
            opening: '1,000.00',
            closing: '900.00',
            date: '10/05/2026',
            desc: 'METRO PASS',
            debit: '100.00',
            bal: '900.00',
          ),
          mediaType: 'application/pdf',
        );
        await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
        await drainIo(tester);
        expect(find.byType(ImportReviewScreen), findsOneWidget);
        expect(find.text('Use a different layout'), findsOneWidget);

        // Tapping it discards the batch and opens prefilled PdfLayoutScreen.
        await tap(tester, find.text('Use a different layout'));
        await drainIo(tester);
        expect(find.byType(PdfLayoutScreen), findsOneWidget);
        expect(find.text('Continue'), findsOneWidget);
        expect(find.byTooltip('Remove column'), findsWidgets);
        final nameField = tester.widget<TextField>(
          find.widgetWithText(TextField, 'Save as bank profile'),
        );
        expect(nameField.controller!.text, isEmpty);

        // Submitting Continue replaces with a new ImportReviewScreen.
        await tap(tester, find.text('Continue'));
        await drainIo(tester);
        expect(find.byType(ImportReviewScreen), findsOneWidget);
        expect(find.text('Use a different layout'), findsNothing);
        expect(await services.imports.batches(bank.id), hasLength(1));

        await tap(tester, find.text('Discard'));
        await tap(tester, find.text('Confirm'));
        expect(find.byType(ImportScreen), findsOneWidget);

        // 3. Backing out from PdfLayoutScreen cancels intake and returns to ImportScreen.
        files.statement = PickedDocument(
          name: 'june.pdf',
          bytes: await buildSynthBankPdf(
            from: '01/06/2026',
            to: '30/06/2026',
            opening: '1,000.00',
            closing: '950.00',
            date: '12/06/2026',
            desc: 'BOOK SHOP',
            debit: '50.00',
            bal: '950.00',
          ),
          mediaType: 'application/pdf',
        );
        await tap(tester, find.text('Pick statement (PDF, CSV, XLSX)'));
        await drainIo(tester);
        await tap(tester, find.text('Use a different layout'));
        await drainIo(tester);
        expect(find.byType(PdfLayoutScreen), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(ImportScreen), findsOneWidget);
        expect(await services.imports.batches(bank.id), isEmpty);
        expect(() => services.imports.proposeColumnsFor(0), throwsStateError);
      },
    );
  });
}
