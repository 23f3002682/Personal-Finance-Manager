import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../helpers/fake_ai_client.dart';
import '../../helpers/synthetic_pdf.dart';
import 'import_repository_test_helpers.dart';

Future<Uint8List> _buildBankPdf({
  String from = '01/04/2026',
  String to = '30/04/2026',
  required String opening,
  required String closing,
  required List<
    (
      String date,
      String desc,
      String ref,
      String debit,
      String credit,
      String bal,
    )
  >
  txns,
  int leadingFillerLines = 0,
}) {
  final items = <PdfText>[
    const PdfText('SAMPLE BANK LIMITED', 40, 20, size: 12),
    PdfText('Statement From: $from', 40, 36),
    PdfText('Statement To: $to', 240, 36),
    PdfText('Opening Balance: $opening', 40, 50),
  ];
  var y = 64.0;
  for (var i = 0; i < leadingFillerLines; i++) {
    items.add(PdfText('NOTICE LINE ${i + 1}', 40, y));
    y += 8.0;
  }
  items.addAll([
    PdfText('Date', SyntheticColumns.date, y),
    PdfText('Description', SyntheticColumns.description, y),
    PdfText('Ref No', SyntheticColumns.reference, y),
    PdfText('Debit', SyntheticColumns.debit, y),
    PdfText('Credit', SyntheticColumns.credit, y),
    PdfText('Balance', SyntheticColumns.balance, y),
  ]);
  y += 18;
  for (final (date, desc, ref, debit, credit, bal) in txns) {
    items.add(PdfText(date, SyntheticColumns.date, y));
    items.add(PdfText(desc, SyntheticColumns.description, y));
    if (ref.isNotEmpty) items.add(PdfText(ref, SyntheticColumns.reference, y));
    if (debit.isNotEmpty) items.add(PdfText(debit, SyntheticColumns.debit, y));
    if (credit.isNotEmpty) {
      items.add(PdfText(credit, SyntheticColumns.credit, y));
    }
    if (bal.isNotEmpty) items.add(PdfText(bal, SyntheticColumns.balance, y));
    y += 14;
  }
  items.add(PdfText('Closing Balance: $closing', 40, y + 10));
  return buildSyntheticPdf([items]);
}

Future<Uint8List> _buildCardPdf() {
  final items = <PdfText>[
    const PdfText('SAMPLE CARD BANK', 40, 24, size: 12),
    const PdfText('Statement From: 01/04/2026', 40, 40),
    const PdfText('Statement To: 30/04/2026', 240, 40),
    const PdfText('Opening Balance: 0.00', 40, 56),
    const PdfText('Closing Balance: 1,250.00', 40, 70),
    const PdfText('Total Amount Due: 1,250.00', 40, 84),
    const PdfText('Minimum Amount Due: 125.00', 40, 98),
    const PdfText('Payment Due Date: 18/05/2026', 40, 112),
    const PdfText('Date', 40, 134),
    const PdfText('Description', 110, 134),
    const PdfText('Amount', 420, 134),
    const PdfText('05/04/2026', 40, 152),
    const PdfText('DINER SPOT', 110, 152),
    const PdfText('1,250.00', 420, 152),
  ];
  return buildSyntheticPdf([items]);
}

PdfLayout _bankLayoutFromColumns(List<LayoutColumn> proposed) => PdfLayout(
  statementType: StatementType.bank,
  columns: proposed,
  summaryLabels: const {
    'Statement From': 'periodStart',
    'Statement To': 'periodEnd',
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
  },
);

ExtractedDocument _simpleExtractedDoc(
  String sourceName, {
  String header = 'Date Description Debit Credit',
}) {
  final words = <ExtractedWord>[];
  var x = 40.0;
  for (final token in header.split(' ')) {
    final w = token.length * 6.0;
    words.add(
      ExtractedWord(text: token, left: x, top: 40, right: x + w, bottom: 50),
    );
    x += w + 20;
  }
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
              text: 'SAMPLE',
              left: 40,
              top: 20,
              right: 80,
              bottom: 30,
            ),
            const ExtractedWord(
              text: 'BANK',
              left: 85,
              top: 20,
              right: 115,
              bottom: 30,
            ),
          ]),
          ExtractedLine(words),
          ExtractedLine([
            const ExtractedWord(
              text: '05/04/2026',
              left: 40,
              top: 60,
              right: 95,
              bottom: 70,
            ),
            const ExtractedWord(
              text: 'COFFEE',
              left: 110,
              top: 60,
              right: 155,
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

PdfLayout _minimalBankLayout() => PdfLayout(
  statementType: StatementType.bank,
  columns: [
    LayoutColumn(field: LayoutField.date, left: 35, right: 100),
    LayoutColumn(field: LayoutField.narration, left: 105, right: 200),
    LayoutColumn(field: LayoutField.debit, left: 205, right: 270),
    LayoutColumn(field: LayoutField.credit, left: 275, right: 340),
  ],
);

PdfExtract _encryptedExtractor({
  required Set<String> acceptedPasswords,
  ExtractedDocument? doc,
  void Function(int maxPasswordAttempts)? onCall,
}) {
  return (
    Uint8List bytes, {
    required String sourceName,
    PdfPasswordPrompt? passwordPrompt,
    required int maxPasswordAttempts,
  }) async {
    onCall?.call(maxPasswordAttempts);
    var attempts = 0;
    while (true) {
      if (passwordPrompt == null || attempts >= maxPasswordAttempts) {
        throw attempts > 0
            ? const PdfWrongPasswordException()
            : const PdfPasswordRequiredException();
      }
      final pw = await passwordPrompt(previousAttemptFailed: attempts > 0);
      if (pw == null) {
        throw attempts > 0
            ? const PdfWrongPasswordException()
            : const PdfPasswordRequiredException();
      }
      attempts++;
      if (acceptedPasswords.contains(pw)) {
        return doc ?? _simpleExtractedDoc(sourceName);
      }
    }
  };
}

/// Records the exact payload instance it receives, then answers [answer].
final class _CapturingAiClient implements AiClient {
  _CapturingAiClient(this.answer);
  final Map<String, Object?> answer;
  final payloads = <AiPayload>[];
  final prompts = <AiPrompt>[];

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    prompts.add(prompt);
    payloads.add(payload);
    return answer;
  }

  @override
  Future<List<String>> listModels() async => const [];
}

/// A layout answer for the synthetic bank PDF built from the local proposal.
Map<String, Object?> _aiAnswer(
  int headerIndex,
  List<LayoutColumn> columns, {
  String? headerLineId,
}) => {
  'statementType': 'bank',
  'headerLineId': headerLineId ?? 'p1l${headerIndex + 1}',
  'columns': [for (final c in columns) c.toJson()],
  'dateHasTime': false,
  'twoDigitYear': false,
  'newestFirst': false,
  'unsignedAmountMeans': 'none',
  'summaryLabels': [
    {'label': 'Statement From', 'field': 'periodStart'},
    {'label': 'Statement To', 'field': 'periodEnd'},
    {'label': 'Opening Balance', 'field': 'openingBalance'},
    {'label': 'Closing Balance', 'field': 'closingBalance'},
  ],
};

class _FailingSecretStore implements SecretStore {
  _FailingSecretStore({
    SecretStore? delegate,
    this.failReads = false,
    this.failWrites = false,
    this.failDeletes = false,
  }) : _delegate = delegate ?? InMemorySecretStore();

  final SecretStore _delegate;
  bool failReads;
  bool failWrites;
  bool failDeletes;

  @override
  Future<String?> read(String name) async {
    if (failReads) throw StateError('simulated secret read error: sensitive');
    return _delegate.read(name);
  }

  @override
  Future<void> write(String name, String value) async {
    if (failWrites) throw StateError('simulated secret write error: $value');
    return _delegate.write(name, value);
  }

  @override
  Future<void> delete(String name) async {
    if (failDeletes) throw StateError('simulated secret delete error');
    return _delegate.delete(name);
  }
}

/// Records the name of every secret written.
final class _RecordingSecretStore extends InMemorySecretStore {
  final writes = <String>[];

  @override
  Future<void> write(String name, String value) {
    writes.add(name);
    return super.write(name, value);
  }
}

void main() {
  late ImportRepoHarness h;
  late InMemorySecretStore secrets;
  late ImportService service;
  late Account bank;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  setUp(() async {
    h = await ImportRepoHarness.create();
    secrets = InMemorySecretStore();
    service = ImportService(h.db, clock: h.clock, ids: h.ids, secrets: secrets);
    bank = await h.createBankAccount(
      name: 'Main Bank',
      openingBalance: const Money(100000),
      openingDate: LocalDate(2026, 4, 1),
    );
  });

  tearDown(() async {
    await h.db.close();
  });

  group('PDF real extraction & staging', () {
    test('needsLayout -> proposeColumnsFor -> stageWithLayout(saveAsProfileName) -> auto-match next PDF -> reconciles', () async {
      final aprilPdf = await _buildBankPdf(
        opening: '1,000.00',
        closing: '850.00',
        txns: const [
          ('05/04/2026', 'GROCERY MART', 'REF001', '200.00', '', '800.00'),
          ('12/04/2026', 'REFUND CAFE', 'REF002', '', '50.00', '850.00'),
        ],
      );

      final intake1 = await service.intake(
        accountId: bank.id,
        bytes: aprilPdf,
        sourceName: 'april.pdf',
      );
      expect(intake1, isA<IntakeNeedsLayout>());
      final needs1 = intake1 as IntakeNeedsLayout;
      expect(needs1.candidates, isEmpty);
      expect(needs1.passwordWasNeeded, isFalse);
      expect(needs1.rememberedPasswordFailed, isFalse);
      final headerIndex = needs1.pages.first.lines.indexWhere(
        (line) => line.contains('Description') && line.contains('Debit'),
      );
      expect(headerIndex, greaterThan(0));

      final proposed = service.proposeColumnsFor(headerIndex);
      expect(
        proposed.map((c) => c.field),
        containsAll([
          LayoutField.date,
          LayoutField.narration,
          LayoutField.debit,
          LayoutField.credit,
          LayoutField.balance,
        ]),
      );

      final layout = _bankLayoutFromColumns(proposed);
      final batch1 = await service.stageWithLayout(
        accountId: bank.id,
        layout: layout,
        headerLineIndex: headerIndex,
        saveAsProfileName: '  Synth Bank PDF  ',
        institution: 'Sample Bank',
        origin: ProfileOrigin.ai,
      );

      final draft1 = await service.draft(batch1);
      expect(draft1.profileId, isNotNull);
      expect(draft1.statementType, StatementType.bank);
      expect(draft1.rows, hasLength(2));

      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final saved = await profiles.byId(draft1.profileId!);
      expect(saved, isNotNull);
      expect(saved!.name, 'Synth Bank PDF');
      expect(saved.institution, 'Sample Bank');
      expect(saved.origin, ProfileOrigin.ai);
      expect(saved.sourceFormat, SourceFormat.pdf);
      expect(saved.signature, 'date|description|ref|no|debit|credit|balance');

      final eval1 = await service.evaluate(batch1);
      expect(eval1.canCommit, isTrue);
      expect(eval1.label, 'reconciled');
      await service.commit(batch1);

      // Different PDF bytes (different hash, same layout/header) auto-matches saved profile.
      final mayPdf = await _buildBankPdf(
        from: '01/05/2026',
        to: '31/05/2026',
        opening: '850.00',
        closing: '750.00',
        txns: const [
          ('10/05/2026', 'METRO PASS', 'REF003', '100.00', '', '750.00'),
        ],
      );
      final intake2 = await service.intake(
        accountId: bank.id,
        bytes: mayPdf,
        sourceName: 'may.pdf',
      );
      expect(intake2, isA<IntakeStaged>());
      final staged2 = intake2 as IntakeStaged;
      expect(staged2.profile?.id, saved.id);
      expect(staged2.passwordWasNeeded, isFalse);
      expect(staged2.rememberedPasswordFailed, isFalse);

      // Auto-matched intake also populates in-memory layout so restageWithMetadata works.
      await service.restageWithMetadata(
        staged2.batchId,
        StatementMetadata(
          type: StatementType.bank,
          periodStart: LocalDate(2026, 5, 1),
          periodEnd: LocalDate(2026, 5, 31),
          openingBalance: const Money(85000),
          closingBalance: const Money(75000),
        ),
      );

      final eval2 = await service.evaluate(staged2.batchId);
      expect(eval2.canCommit, isTrue);
      expect(eval2.label, 'reconciled');
    });

    test('two profiles with same signature -> needsLayout candidates; useProfileId updates only on layout change', () async {
      final pdfBytes = await _buildBankPdf(
        opening: '1,000.00',
        closing: '800.00',
        txns: const [
          ('05/04/2026', 'GROCERY MART', 'REF001', '200.00', '', '800.00'),
        ],
      );
      final intake0 = await service.intake(
        accountId: bank.id,
        bytes: pdfBytes,
        sourceName: 'p.pdf',
      );
      final needs0 = intake0 as IntakeNeedsLayout;
      final headerIndex = needs0.pages.first.lines.indexWhere(
        (l) => l.contains('Description'),
      );
      final layout = _bankLayoutFromColumns(
        service.proposeColumnsFor(headerIndex),
      );

      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      const sig = 'date|description|ref|no|debit|credit|balance';
      final p1 = await profiles.create(
        name: 'PDF A',
        institution: 'Inst A',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
        signature: sig,
      );
      final p2 = await profiles.create(
        name: 'PDF B',
        institution: 'Inst B',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
        signature: sig,
      );
      // Archived PDF and CSV profiles with same signature must be ignored.
      final archivedPdf = await profiles.create(
        name: 'PDF Archived',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
        signature: sig,
      );
      await profiles.archive(archivedPdf.id);
      await profiles.create(
        name: 'CSV Same Sig',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Description',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
        ),
        signature: sig,
      );

      final result = await service.intake(
        accountId: bank.id,
        bytes: pdfBytes,
        sourceName: 'p.pdf',
      );
      expect(result, isA<IntakeNeedsLayout>());
      final needs = result as IntakeNeedsLayout;
      expect(needs.candidates.map((c) => c.name), ['PDF A', 'PDF B']);

      // Staging with identical layout does not rewrite the profile (no change_logs row).
      final batch1 = await service.stageWithLayout(
        accountId: bank.id,
        layout: layout,
        headerLineIndex: headerIndex,
        useProfileId: p1.id,
        saveAsProfileName: '   ', // blank counts as null
        institution: 'Ignored Inst',
        origin: ProfileOrigin.ai,
      );
      final logsBefore = await h.db.select(h.db.changeLogs).get();
      expect(logsBefore, hasLength(1)); // only the archive of archivedPdf above
      await service.discard(batch1);

      // Re-intake and stage with a modified layout -> updates p1's layout, keeps signature/institution/origin.
      await service.intake(
        accountId: bank.id,
        bytes: pdfBytes,
        sourceName: 'p.pdf',
      );
      final modifiedLayout = PdfLayout(
        statementType: StatementType.bank,
        columns: layout.columns,
        dateHasTime: true,
        summaryLabels: layout.summaryLabels,
      );
      await service.stageWithLayout(
        accountId: bank.id,
        layout: modifiedLayout,
        headerLineIndex: headerIndex,
        useProfileId: p1.id,
        institution: 'Should Be Ignored',
        origin: ProfileOrigin.ai,
      );
      final updatedP1 = (await profiles.byId(p1.id))!;
      expect(updatedP1.pdfLayout!.dateHasTime, isTrue);
      expect(updatedP1.signature, sig);
      expect(updatedP1.institution, 'Inst A');
      expect(updatedP1.origin, ProfileOrigin.manual);
      final logsAfter = await h.db.select(h.db.changeLogs).get();
      expect(logsAfter, hasLength(2));
      expect(logsAfter.last.action, 'edit');

      // Cleanup check: p2 remains untouched.
      expect((await profiles.byId(p2.id))!.pdfLayout!.dateHasTime, isFalse);
    });

    test(
      'scans only first 80 lines of page 1 and ignores empty signatures',
      () async {
        final profiles = BankProfileRepository(
          h.db,
          clock: h.clock,
          ids: h.ids,
        );
        final pdfBelow80 = await _buildBankPdf(
          opening: '1,000.00',
          closing: '800.00',
          leadingFillerLines: 80, // puts header at line 84 (> 80)
          txns: const [
            ('05/04/2026', 'GROCERY MART', 'REF001', '200.00', '', '800.00'),
          ],
        );
        await profiles.create(
          name: 'Late Header Profile',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          pdfLayout: _minimalBankLayout(),
          signature: 'date|description|ref no|debit|credit|balance',
        );
        await profiles.create(
          name: 'Empty Sig Profile',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          pdfLayout: _minimalBankLayout(),
          signature: '',
        );

        final result = await service.intake(
          accountId: bank.id,
          bytes: pdfBelow80,
          sourceName: 'late.pdf',
        );
        expect(result, isA<IntakeNeedsLayout>());
        expect((result as IntakeNeedsLayout).candidates, isEmpty);
      },
    );

    test('image-only PDF, empty page 1, and corrupt %PDF bytes return friendly unsupported messages', () async {
      final imageOnly = await buildSyntheticPdf([const []]);
      final resImage = await service.intake(
        accountId: bank.id,
        bytes: imageOnly,
        sourceName: 'scan.pdf',
      );
      expect(resImage, isA<IntakeUnsupported>());
      expect(
        (resImage as IntakeUnsupported).message,
        'This PDF has no text layer. Download a CSV/XLSX or a text PDF from the bank.',
      );

      final emptyPage1 = await buildSyntheticPdf([
        const [],
        const [
          PdfText(
            'Second page text exceeding twenty characters easily',
            40,
            40,
          ),
        ],
      ]);
      final resEmptyPage1 = await service.intake(
        accountId: bank.id,
        bytes: emptyPage1,
        sourceName: 'p1empty.pdf',
      );
      expect(resEmptyPage1, isA<IntakeNeedsLayout>());
      expect((resEmptyPage1 as IntakeNeedsLayout).initialPageNumber, 2);

      final corruptPdf = Uint8List.fromList(utf8.encode('%PDF-1.4\nnot-valid'));
      final resCorrupt = await service.intake(
        accountId: bank.id,
        bytes: corruptPdf,
        sourceName: 'bad.pdf',
      );
      expect(resCorrupt, isA<IntakeUnsupported>());
      expect(
        (resCorrupt as IntakeUnsupported).message,
        'This file could not be opened as a PDF. It may be damaged or unsupported.',
      );
    });

    test('synthetic card PDF preserves cardDue through stage, restageWithMetadata, and commit', () async {
      final card = await h.createCardAccount(name: 'Rewards Card');
      final cardPdf = await _buildCardPdf();

      final intake = await service.intake(
        accountId: card.id,
        bytes: cardPdf,
        sourceName: 'card_apr.pdf',
      );
      expect(intake, isA<IntakeNeedsLayout>());
      final needs = intake as IntakeNeedsLayout;
      final headerIndex = needs.pages.first.lines.indexWhere(
        (l) => l.contains('Description') && l.contains('Amount'),
      );
      final proposed = service.proposeColumnsFor(headerIndex);
      final cardLayout = PdfLayout(
        statementType: StatementType.creditCard,
        columns: proposed,
        unsignedAmountMeans: 'debit',
        summaryLabels: const {
          'Statement From': 'periodStart',
          'Statement To': 'periodEnd',
          'Opening Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
          'Total Amount Due': 'totalDue',
          'Minimum Amount Due': 'minimumDue',
          'Payment Due Date': 'dueDate',
        },
      );

      final batchId = await service.stageWithLayout(
        accountId: card.id,
        layout: cardLayout,
        headerLineIndex: headerIndex,
        saveAsProfileName: 'Rewards Card PDF',
      );

      final stagedDraft = await service.draft(batchId);
      expect(stagedDraft.cardDue?.totalDue, const Money(125000));
      expect(stagedDraft.cardDue?.minimumDue, const Money(12500));
      expect(stagedDraft.cardDue?.dueDate, LocalDate(2026, 5, 18));

      // Restage with explicit metadata keeps cardDue.
      await service.restageWithMetadata(
        batchId,
        StatementMetadata(
          type: StatementType.creditCard,
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: Money.zero,
          closingBalance: const Money(125000),
        ),
      );
      final restagedDraft = await service.draft(batchId);
      expect(restagedDraft.cardDue?.totalDue, const Money(125000));
      expect(restagedDraft.cardDue?.minimumDue, const Money(12500));
      expect(restagedDraft.cardDue?.dueDate, LocalDate(2026, 5, 18));

      final eval = await service.evaluate(batchId);
      expect(eval.canCommit, isTrue);
      await service.commit(batchId);

      final committedDraft = await service.draft(batchId);
      expect(committedDraft.status, 'committed');
      expect(committedDraft.cardDue?.totalDue, const Money(125000));
      expect(committedDraft.cardDue?.minimumDue, const Money(12500));
      expect(committedDraft.cardDue?.dueDate, LocalDate(2026, 5, 18));
    });

    test('PDF profile auto-match filters by target account type and ignores non-fitting profiles', () async {
      final card = await h.createCardAccount(name: 'Platinum Card');
      final cardPdf = await _buildCardPdf();

      // Determine the exact header signature and columns from the synthetic card PDF.
      final probe = await service.intake(
        accountId: card.id,
        bytes: cardPdf,
        sourceName: 'probe.pdf',
      );
      expect(probe, isA<IntakeNeedsLayout>());
      final probeNeeds = probe as IntakeNeedsLayout;
      final headerIndex = probeNeeds.pages.first.lines.indexWhere(
        (l) => l.contains('Description') && l.contains('Amount'),
      );
      final proposed = service.proposeColumnsFor(headerIndex);
      service.cancelIntake();

      final sharedSignature = 'date|description|amount';
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);

      final bankLayout = PdfLayout(
        statementType: StatementType.bank,
        columns: proposed,
        unsignedAmountMeans: 'debit',
        summaryLabels: const {
          'Statement From': 'periodStart',
          'Statement To': 'periodEnd',
          'Opening Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
        },
      );
      final cardLayout = PdfLayout(
        statementType: StatementType.creditCard,
        columns: proposed,
        unsignedAmountMeans: 'debit',
        summaryLabels: const {
          'Statement From': 'periodStart',
          'Statement To': 'periodEnd',
          'Opening Balance': 'openingBalance',
          'Closing Balance': 'closingBalance',
          'Total Amount Due': 'totalDue',
          'Minimum Amount Due': 'minimumDue',
          'Payment Due Date': 'dueDate',
        },
      );

      // 1) Only a bank profile exists for this signature: intake on card account ignores it (not an error).
      final bankProfile = await profiles.create(
        name: 'Shared Header Bank PDF',
        institution: 'Sample Bank',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: bankLayout,
        signature: sharedSignature,
      );
      final cardOnlyBankProfile = await service.intake(
        accountId: card.id,
        bytes: cardPdf,
        sourceName: 'card_no_match.pdf',
      );
      expect(cardOnlyBankProfile, isA<IntakeNeedsLayout>());
      expect((cardOnlyBankProfile as IntakeNeedsLayout).candidates, isEmpty);
      service.cancelIntake();

      // 2) Add a creditCard profile with the exact same signature:
      //    intake on card account auto-stages with the single fitting card profile.
      final cardProfile = await profiles.create(
        name: 'Shared Header Card PDF',
        institution: 'Sample Card Bank',
        statementType: StatementType.creditCard,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: cardLayout,
        signature: sharedSignature,
      );
      final cardMatched = await service.intake(
        accountId: card.id,
        bytes: cardPdf,
        sourceName: 'card_matched.pdf',
      );
      expect(cardMatched, isA<IntakeStaged>());
      final cardStaged = cardMatched as IntakeStaged;
      expect(cardStaged.profile?.id, cardProfile.id);
      expect(
        (await service.draft(cardStaged.batchId)).statementType,
        StatementType.creditCard,
      );

      // 3) Same two profiles, intake on a bank account auto-stages with the bank profile.
      final bankMatched = await service.intake(
        accountId: bank.id,
        bytes: cardPdf,
        sourceName: 'bank_matched.pdf',
      );
      expect(bankMatched, isA<IntakeStaged>());
      final bankStaged = bankMatched as IntakeStaged;
      expect(bankStaged.profile?.id, bankProfile.id);
      expect(
        (await service.draft(bankStaged.batchId)).statementType,
        StatementType.bank,
      );
    });
  });

  group('PDF password flow, SecretStore, leaks, and state lifecycle', () {
    final fakePdfBytes = Uint8List.fromList(utf8.encode('%PDF-1.4\nencrypted'));

    group('a failed stage rolls back the profile', () {
      late _RecordingSecretStore recording;
      late ImportService pwService;
      final openDraft = throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Finish or discard the open draft for this account first.',
        ),
      );

      // Stages one file without a profile, then takes in a second encrypted
      // file: its stage fails on import_one_staged.
      Future<void> occupyStagedSlot() async {
        await pwService.intake(
          accountId: bank.id,
          bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nfirst')),
          sourceName: 'first.pdf',
          passwordPrompt: ({required previousAttemptFailed}) async => 'right',
        );
        await pwService.stageWithLayout(
          accountId: bank.id,
          layout: _minimalBankLayout(),
          headerLineIndex: 1,
        );
        await pwService.intake(
          accountId: bank.id,
          bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nsecond')),
          sourceName: 'second.pdf',
          passwordPrompt: ({required previousAttemptFailed}) async => 'right',
        );
      }

      setUp(() {
        recording = _RecordingSecretStore();
        pwService = ImportService(
          h.db,
          clock: h.clock,
          ids: h.ids,
          secrets: recording,
          pdfExtract: _encryptedExtractor(acceptedPasswords: {'right'}),
        );
      });

      test('saveAsProfileName: no new profile and no password', () async {
        await occupyStagedSlot();
        await expectLater(
          pwService.stageWithLayout(
            accountId: bank.id,
            layout: _minimalBankLayout(),
            headerLineIndex: 1,
            saveAsProfileName: 'Rolled Back',
            rememberPassword: true,
          ),
          openDraft,
        );
        expect(await h.db.select(h.db.bankProfiles).get(), isEmpty);
        expect(recording.writes, isEmpty);
        expect(await pwService.batches(bank.id), hasLength(1));
      });

      test('useProfileId with a changed layout keeps the old layout and '
          'writes no password', () async {
        final profiles = BankProfileRepository(
          h.db,
          clock: h.clock,
          ids: h.ids,
        );
        final saved = await profiles.create(
          name: 'Saved PDF',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          pdfLayout: _minimalBankLayout(),
          signature: 'some other header',
        );
        await occupyStagedSlot();
        final changed = PdfLayout(
          statementType: StatementType.bank,
          columns: _minimalBankLayout().columns,
          dateHasTime: true,
        );
        await expectLater(
          pwService.stageWithLayout(
            accountId: bank.id,
            layout: changed,
            headerLineIndex: 1,
            useProfileId: saved.id,
            rememberPassword: true,
          ),
          openDraft,
        );
        final after = (await profiles.byId(saved.id))!;
        expect(
          jsonEncode(after.pdfLayout!.toJson()),
          jsonEncode(_minimalBankLayout().toJson()),
        );
        expect(after.updatedAt, saved.updatedAt);
        expect(recording.writes, isEmpty);
      });
    });

    test('no prompt -> password required; wrong 3x -> wrong password; right on 2nd try -> succeeds', () async {
      int? lastMaxAttempts;
      final pwService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(
          acceptedPasswords: {'right'},
          onCall: (m) => lastMaxAttempts = m,
        ),
      );

      final noPrompt = await pwService.intake(
        accountId: bank.id,
        bytes: fakePdfBytes,
        sourceName: 'enc1.pdf',
      );
      expect(noPrompt, isA<IntakeUnsupported>());
      expect(
        (noPrompt as IntakeUnsupported).message,
        const PdfPasswordRequiredException().message,
      );
      expect(lastMaxAttempts, 3);

      var wrongCalls = 0;
      final wrongThree = await pwService.intake(
        accountId: bank.id,
        bytes: fakePdfBytes,
        sourceName: 'enc1.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          wrongCalls++;
          return 'wrong-$wrongCalls';
        },
      );
      expect(wrongCalls, 3);
      expect(wrongThree, isA<IntakeUnsupported>());
      expect(
        (wrongThree as IntakeUnsupported).message,
        const PdfWrongPasswordException().message,
      );

      final flags = <bool>[];
      final rightSecond = await pwService.intake(
        accountId: bank.id,
        bytes: fakePdfBytes,
        sourceName: 'enc1.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          flags.add(previousAttemptFailed);
          return flags.length == 1 ? 'wrong' : 'right';
        },
      );
      expect(flags, [false, true]);
      expect(rightSecond, isA<IntakeNeedsLayout>());
      final needs = rightSecond as IntakeNeedsLayout;
      expect(needs.passwordWasNeeded, isTrue);
      expect(needs.rememberedPasswordFailed, isFalse);
    });

    test('rememberPassword rules, auto-try on next file, failed remembered password, forget & hasRememberedPassword', () async {
      final accepted = {'right'};
      var promptCalls = <bool>[];
      final pwService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(
          acceptedPasswords: accepted,
          doc: _simpleExtractedDoc('enc.pdf'),
        ),
      );

      // 1. rememberPassword: true WITHOUT a profile -> nothing stored.
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\n1')),
        sourceName: '1.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'right',
      );
      final noProfBatch = await pwService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        rememberPassword: true,
      );
      await pwService.discard(noProfBatch);

      // 2. rememberPassword: false WITH a profile -> nothing stored.
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\n2')),
        sourceName: '2.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'right',
      );
      final unrememberedBatch = await pwService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        saveAsProfileName: 'Enc Bank',
        rememberPassword: false,
      );
      final profileId = (await pwService.draft(unrememberedBatch)).profileId!;
      expect(await pwService.hasRememberedPassword(profileId), isFalse);
      expect(await secrets.read(SecretNames.pdfPassword(profileId)), isNull);
      await pwService.discard(unrememberedBatch);

      // 3. Unencrypted file with rememberPassword: true -> nothing stored.
      final unencService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: (
          bytes, {
          required sourceName,
          passwordPrompt,
          required maxPasswordAttempts,
        }) async => _simpleExtractedDoc(sourceName, header: 'Date Item Out In'),
      );
      await unencService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nunenc')),
        sourceName: 'unenc.pdf',
      );
      final unencBatch = await unencService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        useProfileId: profileId,
        rememberPassword: true,
      );
      expect(await pwService.hasRememberedPassword(profileId), isFalse);
      await unencService.discard(unencBatch);

      // 4. Encrypted + useProfileId + rememberPassword: true -> stored!
      final pwManualService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(
          acceptedPasswords: accepted,
          doc: _simpleExtractedDoc('3.pdf', header: 'Date Item Out In'),
        ),
      );
      await pwManualService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\n3')),
        sourceName: '3.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'right',
      );
      final rememberedBatch = await pwManualService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        useProfileId: profileId,
        rememberPassword: true,
        explicit: StatementMetadata(
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(90000),
        ),
      );
      expect(await pwService.hasRememberedPassword(profileId), isTrue);
      expect(await secrets.read(SecretNames.pdfPassword(profileId)), 'right');
      await pwManualService.commit(rememberedBatch);

      // Next intake on same account auto-tries remembered password without prompting.
      final nextIntakePrompted = <bool>[];
      final nextRes = await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\n4')),
        sourceName: '4.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          nextIntakePrompted.add(previousAttemptFailed);
          return 'right';
        },
      );
      expect(nextIntakePrompted, isEmpty);
      expect(nextRes, isA<IntakeStaged>());
      final stagedNext = nextRes as IntakeStaged;
      expect(stagedNext.passwordWasNeeded, isTrue);
      expect(stagedNext.rememberedPasswordFailed, isFalse);
      await pwService.discard(stagedNext.batchId);

      // 5. Stored password now wrong -> prompt called with previousAttemptFailed: true,
      //    old password stays in SecretStore until rememberCurrentPassword updates it.
      accepted
        ..clear()
        ..add('new-right');
      promptCalls = [];
      final updatedRes = await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\n5')),
        sourceName: '5.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          promptCalls.add(previousAttemptFailed);
          return 'new-right';
        },
      );
      expect(promptCalls, [true]);
      expect(updatedRes, isA<IntakeStaged>());
      final stagedUpdated = updatedRes as IntakeStaged;
      expect(stagedUpdated.passwordWasNeeded, isTrue);
      expect(stagedUpdated.rememberedPasswordFailed, isTrue);
      expect(await secrets.read(SecretNames.pdfPassword(profileId)), 'right');

      await pwService.rememberCurrentPassword(profileId);
      expect(
        await secrets.read(SecretNames.pdfPassword(profileId)),
        'new-right',
      );
      await pwService.discard(stagedUpdated.batchId);

      // 6. forgetPassword clears it.
      await pwService.forgetPassword(profileId);
      expect(await pwService.hasRememberedPassword(profileId), isFalse);
      expect(await secrets.read(SecretNames.pdfPassword(profileId)), isNull);
    });

    test('candidates are scoped to the target account only', () async {
      final otherBank = await h.createBankAccount(name: 'Other Bank');
      final pwService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(acceptedPasswords: {'other-pw'}),
      );

      await pwService.intake(
        accountId: otherBank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nother')),
        sourceName: 'other.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'other-pw',
      );
      await pwService.stageWithLayout(
        accountId: otherBank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        saveAsProfileName: 'Other PDF Profile',
        rememberPassword: true,
      );

      // Importing for `bank` must NOT try `other-pw`.
      var mainPromptCalled = false;
      final res = await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nmain')),
        sourceName: 'main.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          mainPromptCalled = true;
          return null;
        },
      );
      expect(mainPromptCalled, isTrue);
      expect(res, isA<IntakeUnsupported>());
    });

    test('SecretStore failures never break import; explicit actions throw fixed StateErrors', () async {
      final failing = _FailingSecretStore(
        failReads: true,
        failWrites: true,
        failDeletes: true,
      );
      final failService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: failing,
        pdfExtract: _encryptedExtractor(acceptedPasswords: {'right'}),
      );

      // Seed a recent PDF profile on the account so intake tries to read from SecretStore.
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final prof = await profiles.create(
        name: 'Fail Store PDF',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: _minimalBankLayout(),
        signature: 'date|description|debit|credit',
      );
      await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('seed'),
        sourceName: 'seed.pdf',
        statementType: StatementType.bank,
        profileId: prof.id,
        statement: buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(0),
          closingBalance: m(0),
        ),
      );
      await h.imports.commit(
        (await h.imports.batches(bank.id)).single.id,
        acceptIncomplete: true,
      );

      // Secret read throws -> treated as absent; prompt succeeds.
      final intakeRes = await failService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nfail-read')),
        sourceName: 'f.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'right',
      );
      expect(intakeRes, isA<IntakeStaged>());
      final batchId = (intakeRes as IntakeStaged).batchId;
      await failService.discard(batchId);

      // Secret write throws in stageWithLayout(rememberPassword: true) -> still returns batchId.
      final noMatchService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: failing,
        pdfExtract: _encryptedExtractor(
          acceptedPasswords: {'right'},
          doc: _simpleExtractedDoc('n.pdf', header: 'Date Item Out In'),
        ),
      );
      await noMatchService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nfail-write')),
        sourceName: 'fw.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'right',
      );
      final stagedId = await noMatchService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        useProfileId: prof.id,
        rememberPassword: true,
      );
      expect(stagedId, isNotEmpty);

      // Explicit actions throw fixed-message StateErrors without attaching cause.
      await expectLater(
        noMatchService.rememberCurrentPassword(prof.id),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'The password could not be saved on this device.',
          ),
        ),
      );
      await expectLater(
        noMatchService.forgetPassword(prof.id),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'The password could not be removed.',
          ),
        ),
      );
      expect(await noMatchService.hasRememberedPassword(prof.id), isFalse);
    });

    test('leak check: password never appears in any database column or thrown exception', () async {
      const secretPw = 's3cret-not-real';
      final failing = _FailingSecretStore(failWrites: true);
      final leakService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: failing,
        pdfExtract: _encryptedExtractor(
          acceptedPasswords: {secretPw},
          doc: ExtractedDocument(
            sourceName: 'leak.pdf',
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
                      right: 70,
                      bottom: 50,
                    ),
                    const ExtractedWord(
                      text: 'Description',
                      left: 110,
                      top: 40,
                      right: 170,
                      bottom: 50,
                    ),
                    const ExtractedWord(
                      text: 'Debit',
                      left: 210,
                      top: 40,
                      right: 245,
                      bottom: 50,
                    ),
                    const ExtractedWord(
                      text: 'Credit',
                      left: 280,
                      top: 40,
                      right: 315,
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
                    const ExtractedWord(
                      text: 'GROCERY',
                      left: 110,
                      top: 60,
                      right: 155,
                      bottom: 70,
                    ),
                    const ExtractedWord(
                      text: '100.00',
                      left: 210,
                      top: 60,
                      right: 255,
                      bottom: 70,
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      );

      await leakService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nleak')),
        sourceName: 'leak.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => secretPw,
      );
      final batchId = await leakService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 0,
        saveAsProfileName: 'Leak Check PDF',
        rememberPassword: true,
        explicit: StatementMetadata(
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(90000),
        ),
      );
      final profId = (await leakService.draft(batchId)).profileId!;

      try {
        await leakService.rememberCurrentPassword(profId);
        fail('Expected StateError');
      } on StateError catch (e) {
        expect(e.toString(), isNot(contains(secretPw)));
      }

      await leakService.commit(batchId);
      final allTables = await dumpAllTables(h.db);
      for (final entry in allTables.entries) {
        for (final rowJson in entry.value) {
          expect(
            rowJson,
            isNot(contains(secretPw)),
            reason: 'table ${entry.key}',
          );
        }
      }
    });

    test('discard, commit, and new intake clear in-memory document and working password', () async {
      final pwService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(acceptedPasswords: {'pw1'}),
      );

      // 1. discard clears memory
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nd1')),
        sourceName: 'd1.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'pw1',
      );
      final b1 = await pwService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
      );
      expect(pwService.hasInMemoryBytesFor(b1), isTrue);
      await pwService.discard(b1);
      expect(pwService.hasInMemoryBytesFor(b1), isFalse);
      expect(() => pwService.proposeColumnsFor(1), throwsStateError);
      await expectLater(
        pwService.rememberCurrentPassword('any'),
        throwsStateError,
      );

      // 2. commit clears memory
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nd2')),
        sourceName: 'd2.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'pw1',
      );
      final b2 = await pwService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        explicit: StatementMetadata(
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(90000),
        ),
      );
      await pwService.commit(b2);
      expect(pwService.hasInMemoryBytesFor(b2), isFalse);
      expect(() => pwService.proposeColumnsFor(1), throwsStateError);
      await expectLater(
        pwService.rememberCurrentPassword('any'),
        throwsStateError,
      );
      await expectLater(
        pwService.restageWithMetadata(b2, const StatementMetadata()),
        throwsStateError,
      );

      // 3. new failing intake clears prior in-memory doc & password
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nd3')),
        sourceName: 'd3.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'pw1',
      );
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List(0),
        sourceName: 'empty.pdf',
      );
      expect(() => pwService.proposeColumnsFor(1), throwsStateError);
      await expectLater(
        pwService.rememberCurrentPassword('any'),
        throwsStateError,
      );
    });

    test('cancelIntake clears unstaged PDF intake and is a no-op once staged or empty', () async {
      final pwService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(acceptedPasswords: {'pw1'}),
      );

      // Nothing in memory -> no-op.
      pwService.cancelIntake();

      // After IntakeNeedsLayout, cancelIntake clears doc and password.
      final res = await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nc1')),
        sourceName: 'c1.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'pw1',
      );
      expect(res, isA<IntakeNeedsLayout>());
      expect(pwService.proposeColumnsFor(1), isNotEmpty);

      pwService.cancelIntake();
      expect(() => pwService.proposeColumnsFor(1), throwsStateError);
      await expectLater(
        pwService.rememberCurrentPassword('any'),
        throwsStateError,
      );

      // After stageWithLayout, cancelIntake is a no-op.
      await pwService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nc2')),
        sourceName: 'c2.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'pw1',
      );
      final batchId = await pwService.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
      );
      pwService.cancelIntake();
      expect(pwService.hasInMemoryBytesFor(batchId), isTrue);
    });

    test('stageWithLayout validates arguments and state errors', () async {
      final svc = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(acceptedPasswords: {'pw'}),
      );
      final other = await h.createBankAccount(name: 'Other');
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final cardProfile = await profiles.create(
        name: 'Card Profile',
        statementType: StatementType.creditCard,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: PdfLayout(
          statementType: StatementType.creditCard,
          columns: _minimalBankLayout().columns,
        ),
      );
      final archivedPdf = await profiles.create(
        name: 'Archived PDF',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: _minimalBankLayout(),
      );
      await profiles.archive(archivedPdf.id);
      final csvProf = await profiles.create(
        name: 'CSV Prof',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
        ),
      );

      // No document in memory -> Pick the file again.
      await expectLater(
        svc.stageWithLayout(
          accountId: bank.id,
          layout: _minimalBankLayout(),
          headerLineIndex: 0,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'msg',
            'Pick the file again.',
          ),
        ),
      );

      await svc.intake(
        accountId: bank.id,
        bytes: fakePdfBytes,
        sourceName: 's.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'pw',
      );

      // Wrong accountId -> Pick the file again.
      await expectLater(
        svc.stageWithLayout(
          accountId: other.id,
          layout: _minimalBankLayout(),
          headerLineIndex: 1,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'msg',
            'Pick the file again.',
          ),
        ),
      );

      // Both useProfileId and saveAsProfileName -> ArgumentError.
      await expectLater(
        svc.stageWithLayout(
          accountId: bank.id,
          layout: _minimalBankLayout(),
          headerLineIndex: 1,
          useProfileId: cardProfile.id,
          saveAsProfileName: 'New Name',
        ),
        throwsArgumentError,
      );

      // Out-of-range headerLineIndex -> RangeError.
      await expectLater(
        svc.stageWithLayout(
          accountId: bank.id,
          layout: _minimalBankLayout(),
          headerLineIndex: -1,
        ),
        throwsRangeError,
      );
      await expectLater(
        svc.stageWithLayout(
          accountId: bank.id,
          layout: _minimalBankLayout(),
          headerLineIndex: 99,
        ),
        throwsRangeError,
      );

      // Unknown / archived / non-PDF useProfileId -> ArgumentError('Unknown PDF profile.')
      for (final badId in ['missing-id', archivedPdf.id, csvProf.id]) {
        await expectLater(
          svc.stageWithLayout(
            accountId: bank.id,
            layout: _minimalBankLayout(),
            headerLineIndex: 1,
            useProfileId: badId,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'msg',
              'Unknown PDF profile.',
            ),
          ),
        );
      }

      // StatementType mismatch -> ArgumentError('The layout does not match this profile.')
      await expectLater(
        svc.stageWithLayout(
          accountId: bank.id,
          layout: _minimalBankLayout(),
          headerLineIndex: 1,
          useProfileId: cardProfile.id,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'msg',
            'The layout does not match this profile.',
          ),
        ),
      );
    });

    test('candidate order tries up to 3 distinct passwords newest-first and stageWithLayout overwrites stale password', () async {
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final profs = <BankProfile>[];
      for (var i = 1; i <= 4; i++) {
        profs.add(
          await profiles.create(
            name: 'Multi PW $i',
            statementType: StatementType.bank,
            sourceFormat: SourceFormat.pdf,
            pdfLayout: _minimalBankLayout(),
            signature: 'date|multi|pw|$i',
          ),
        );
      }
      // p1='pw-1', p2='pw-2', p3='pw-2' (dup), p4='pw-4' (most recent).
      await secrets.write(SecretNames.pdfPassword(profs[0].id), 'pw-1');
      await secrets.write(SecretNames.pdfPassword(profs[1].id), 'pw-2');
      await secrets.write(SecretNames.pdfPassword(profs[2].id), 'pw-2');
      await secrets.write(SecretNames.pdfPassword(profs[3].id), 'pw-4');

      Future<void> addBatch(BankProfile prof, String seed, int month) async {
        final start = LocalDate(2026, month, 1);
        final batchId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf(seed),
          sourceName: '$seed.pdf',
          statementType: StatementType.bank,
          profileId: prof.id,
          statement: buildStatement(
            periodStart: start,
            periodEnd: start.yearMonth.lastDay,
            openingBalance: m(0),
            closingBalance: m(0),
          ),
        );
        await h.imports.commit(batchId, acceptIncomplete: true);
        h.clock.advance(const Duration(minutes: 1));
      }

      await addBatch(profs[0], 'm1', 4);
      await addBatch(profs[1], 'm2', 5);
      await addBatch(profs[2], 'm3', 6);
      await addBatch(profs[3], 'm4', 7);

      // Recent distinct 3 profiles: profs[3] ('pw-4'), profs[2] ('pw-2'), profs[1] ('pw-2' deduped)
      // => 2 distinct candidate passwords ('pw-4', 'pw-2'); maxPasswordAttempts = 3 + 2 = 5.
      final triedPasswords = <String>[];
      int? observedMaxAttempts;
      final multiSvc = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract:
            (
              bytes, {
              required sourceName,
              passwordPrompt,
              required maxPasswordAttempts,
            }) async {
              observedMaxAttempts = maxPasswordAttempts;
              for (var i = 0; i < maxPasswordAttempts; i++) {
                final pw = await passwordPrompt!(previousAttemptFailed: i > 0);
                if (pw == null) break;
                triedPasswords.add(pw);
                if (pw == 'fresh-pw') {
                  return _simpleExtractedDoc(
                    sourceName,
                    header: 'Date Unmatched Cols',
                  );
                }
              }
              throw const PdfWrongPasswordException();
            },
      );

      final res = await multiSvc.intake(
        accountId: bank.id,
        bytes: fakePdfBytes,
        sourceName: 'multi.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async {
          expect(previousAttemptFailed, isTrue);
          return 'fresh-pw';
        },
      );
      expect(observedMaxAttempts, 5);
      expect(triedPasswords, ['pw-4', 'pw-2', 'fresh-pw']);
      expect(res, isA<IntakeNeedsLayout>());
      expect((res as IntakeNeedsLayout).rememberedPasswordFailed, isTrue);

      // stageWithLayout(useProfileId, rememberPassword: true) overwrites stale stored password.
      await multiSvc.stageWithLayout(
        accountId: bank.id,
        layout: _minimalBankLayout(),
        headerLineIndex: 1,
        useProfileId: profs[3].id,
        rememberPassword: true,
      );
      expect(
        await secrets.read(SecretNames.pdfPassword(profs[3].id)),
        'fresh-pw',
      );
    });

    test(
      'activeProfiles, archiveProfile, stageWithProfile, and previewCellsFor',
      () async {
        final profiles = BankProfileRepository(
          h.db,
          clock: h.clock,
          ids: h.ids,
        );
        final pBeta = await profiles.create(
          name: 'Beta PDF',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          pdfLayout: _minimalBankLayout(),
          signature: 'date|description|debit|credit',
        );
        final pAlpha = await profiles.create(
          name: 'Alpha CSV',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.csv,
          csvMapping: const CsvMapping(
            dateColumn: 'Date',
            narrationColumn: 'Narration',
            debitColumn: 'Debit',
            creditColumn: 'Credit',
          ),
        );
        final pArchived = await profiles.create(
          name: 'Gamma Archived',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          pdfLayout: _minimalBankLayout(),
        );
        await profiles.archive(pArchived.id);

        // activeProfiles returns non-archived profiles sorted by name.
        expect((await service.activeProfiles()).map((p) => p.id).toList(), [
          pAlpha.id,
          pBeta.id,
        ]);

        // previewCellsFor requires an in-memory PDF.
        expect(
          () => service.previewCellsFor(
            headerLineIndex: 0,
            columns: _minimalBankLayout().columns,
          ),
          throwsStateError,
        );

        // stageWithProfile validates unknown / archived / non-PDF profiles.
        final pwSvc = ImportService(
          h.db,
          clock: h.clock,
          ids: h.ids,
          secrets: secrets,
          pdfExtract: _encryptedExtractor(
            acceptedPasswords: {'pw'},
            doc: _simpleExtractedDoc('p.pdf', header: 'Date Item Out In'),
          ),
        );
        final intakeRes = await pwSvc.intake(
          accountId: bank.id,
          bytes: fakePdfBytes,
          sourceName: 'p.pdf',
          passwordPrompt: ({required previousAttemptFailed}) async => 'pw',
        );
        expect(intakeRes, isA<IntakeNeedsLayout>());
        expect(
          pwSvc.previewCellsFor(
            headerLineIndex: 1,
            columns: _minimalBankLayout().columns,
          ),
          [
            ['05/04/2026', 'COFFEE', '100.00', ''],
          ],
        );
        expect(
          pwSvc.previewCellsFor(
            headerLineIndex: 2,
            columns: _minimalBankLayout().columns,
          ),
          isEmpty,
        );

        for (final badId in ['missing', pArchived.id, pAlpha.id]) {
          await expectLater(
            pwSvc.stageWithProfile(accountId: bank.id, profileId: badId),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.message,
                'msg',
                'Unknown PDF profile.',
              ),
            ),
          );
        }

        final stagedId = await pwSvc.stageWithProfile(
          accountId: bank.id,
          profileId: pBeta.id,
          rememberPassword: true,
        );
        expect((await pwSvc.draft(stagedId)).profileId, pBeta.id);
        expect(await pwSvc.hasRememberedPassword(pBeta.id), isTrue);

        // archiveProfile fails without archiving if forgetPassword fails.
        final failingSvc = ImportService(
          h.db,
          clock: h.clock,
          ids: h.ids,
          secrets: _FailingSecretStore(delegate: secrets, failDeletes: true),
        );
        await expectLater(
          failingSvc.archiveProfile(pBeta.id),
          throwsStateError,
        );
        expect((await profiles.byId(pBeta.id))!.archived, isFalse);
        expect(await secrets.read(SecretNames.pdfPassword(pBeta.id)), 'pw');

        // Successful archiveProfile deletes remembered password and archives profile.
        await pwSvc.archiveProfile(pBeta.id);
        expect((await profiles.byId(pBeta.id))!.archived, isTrue);
        expect(await secrets.read(SecretNames.pdfPassword(pBeta.id)), isNull);
      },
    );
  });

  group('AI layout (TASK-035)', () {
    const model = 'gemini-test-model';

    Future<({int headerIndex, List<LayoutColumn> proposed})> intakeBank(
      String sourceName,
    ) async {
      final pdf = await _buildBankPdf(
        opening: '1,000.00',
        closing: '850.00',
        txns: const [
          ('05/04/2026', 'GROCERY MART', 'REF001', '200.00', '', '800.00'),
          ('12/04/2026', 'REFUND CAFE', 'REF002', '', '50.00', '850.00'),
        ],
      );
      final res = await service.intake(
        accountId: bank.id,
        bytes: pdf,
        sourceName: sourceName,
      );
      final needs = res as IntakeNeedsLayout;
      final headerIndex = needs.pages.first.lines.indexWhere(
        (l) => l.contains('Description') && l.contains('Debit'),
      );
      return (
        headerIndex: headerIndex,
        proposed: service.proposeColumnsFor(headerIndex),
      );
    }

    Future<Map<String, Object?>> rawEvidence(String batchId) async {
      final row = (await h.db.select(h.db.importBatches).get()).firstWhere(
        (b) => b.id == batchId,
      );
      return jsonDecode(row.evidenceJson) as Map<String, Object?>;
    }

    test('accepted proposal: staged batch carries only the four ai fields '
        'and the saved profile has origin ai', () async {
      final setup = await intakeBank('ai.pdf');
      final request = service.buildAiLayoutRequest(accountId: bank.id);
      final client = FakeAiClient(
        jsonResults: [_aiAnswer(setup.headerIndex, setup.proposed)],
      );
      final proposal = await service.inferAiLayout(
        accountId: bank.id,
        client: client,
        request: request,
        model: model,
      );
      expect(proposal, isA<LayoutAccepted>());
      final accepted = proposal as LayoutAccepted;
      expect(accepted.headerLineIndex, setup.headerIndex);
      expect(client.calls.single.body, request.payload.body);

      // The user may still edit the layout; the evidence stays.
      final edited = PdfLayout(
        statementType: accepted.layout.statementType,
        columns: accepted.layout.columns,
        twoDigitYearCentury: 2000,
        summaryLabels: accepted.layout.summaryLabels,
      );
      final batchId = await service.stageWithLayout(
        accountId: bank.id,
        layout: edited,
        headerLineIndex: accepted.headerLineIndex,
        saveAsProfileName: 'AI Bank',
      );

      final draft = await service.draft(batchId);
      expect(draft.ai, isNotNull);
      expect(draft.ai!.toJson(), {
        'route': 'layout',
        'promptVersion': 'layout-v1',
        'model': model,
        'payloadSha256': request.payload.sha256Hex,
      });
      final ai = (await rawEvidence(batchId))['ai']! as Map<String, Object?>;
      expect(ai.keys, unorderedEquals(AiEvidence.fromJson(ai).toJson().keys));
      expect(ai, hasLength(4));
      expect(
        jsonEncode(await rawEvidence(batchId)),
        isNot(contains(request.payload.body.substring(0, 20))),
      );

      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      expect((await profiles.byId(draft.profileId!))!.origin, ProfileOrigin.ai);
      expect((await service.evaluate(batchId)).label, 'reconciled');
    });

    test('accepted proposal: ai evidence survives restageWithMetadata and '
        'commit', () async {
      final setup = await intakeBank('ai-keep.pdf');
      final request = service.buildAiLayoutRequest(accountId: bank.id);
      final client = FakeAiClient(
        jsonResults: [_aiAnswer(setup.headerIndex, setup.proposed)],
      );
      final accepted = await service.inferAiLayout(
        accountId: bank.id,
        client: client,
        request: request,
        model: model,
      ) as LayoutAccepted;
      final batchId = await service.stageWithLayout(
        accountId: bank.id,
        layout: accepted.layout,
        headerLineIndex: accepted.headerLineIndex,
      );
      await service.restageWithMetadata(batchId, const StatementMetadata());
      expect(
        (await service.draft(batchId)).ai?.payloadSha256,
        request.payload.sha256Hex,
      );
      expect((await service.evaluate(batchId)).label, 'reconciled');
      await service.commit(batchId);
      final committed = await rawEvidence(batchId);
      expect(committed.containsKey('summary'), isTrue);
      expect(
        (committed['ai']! as Map<String, Object?>)['payloadSha256'],
        request.payload.sha256Hex,
      );
      expect((await service.draft(batchId)).ai?.model, model);
    });

    test('staging with a saved profile after an accepted proposal carries no '
        'ai evidence and keeps the profile manual', () async {
      final setup = await intakeBank('ai-profile.pdf');
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final manualLayout = PdfLayout(
        statementType: StatementType.bank,
        columns: setup.proposed,
        twoDigitYearCentury: 2000,
      );
      final saved = await profiles.create(
        name: 'Manual Bank',
        institution: '',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: manualLayout,
        signature: 'some other header',
      );
      final request = service.buildAiLayoutRequest(accountId: bank.id);
      final client = FakeAiClient(
        jsonResults: [_aiAnswer(setup.headerIndex, setup.proposed)],
      );
      final proposal = await service.inferAiLayout(
        accountId: bank.id,
        client: client,
        request: request,
        model: model,
      );
      expect(proposal, isA<LayoutAccepted>());

      final batchId = await service.stageWithLayout(
        accountId: bank.id,
        layout: manualLayout,
        headerLineIndex: setup.headerIndex,
        useProfileId: saved.id,
      );
      expect((await service.draft(batchId)).ai, isNull);
      expect((await rawEvidence(batchId)).containsKey('ai'), isFalse);
      expect((await profiles.byId(saved.id))!.origin, ProfileOrigin.manual);
    });

    test('a manually assigned layout has no ai object', () async {
      final setup = await intakeBank('manual.pdf');
      final batchId = await service.stageWithLayout(
        accountId: bank.id,
        layout: _bankLayoutFromColumns(setup.proposed),
        headerLineIndex: setup.headerIndex,
        saveAsProfileName: 'Manual Bank',
      );
      expect((await service.draft(batchId)).ai, isNull);
      expect((await rawEvidence(batchId)).containsKey('ai'), isFalse);
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final draft = await service.draft(batchId);
      expect(
        (await profiles.byId(draft.profileId!))!.origin,
        ProfileOrigin.manual,
      );
    });

    test(
      'a rejected proposal followed by a manual layout has no ai object',
      () async {
        final setup = await intakeBank('rejected.pdf');
        final request = service.buildAiLayoutRequest(accountId: bank.id);
        final proposal = await service.inferAiLayout(
          accountId: bank.id,
          client: FakeAiClient(
            jsonResults: [
              _aiAnswer(
                setup.headerIndex,
                setup.proposed,
                headerLineId: 'p1l99',
              ),
            ],
          ),
          request: request,
          model: model,
        );
        expect((proposal as LayoutRejected).reason, LayoutRejection.headerLine);
        final batchId = await service.stageWithLayout(
          accountId: bank.id,
          layout: _bankLayoutFromColumns(setup.proposed),
          headerLineIndex: setup.headerIndex,
          saveAsProfileName: 'After Reject',
        );
        expect((await service.draft(batchId)).ai, isNull);
        final profiles = BankProfileRepository(
          h.db,
          clock: h.clock,
          ids: h.ids,
        );
        final draft = await service.draft(batchId);
        expect(
          (await profiles.byId(draft.profileId!))!.origin,
          ProfileOrigin.manual,
        );
      },
    );

    test('accepted then an AiException keeps the earlier evidence; the '
        'exception passes through', () async {
      final setup = await intakeBank('error.pdf');
      final request = service.buildAiLayoutRequest(accountId: bank.id);
      const error = AiException(AiErrorCode.timeout);
      final client = FakeAiClient(
        jsonResults: [_aiAnswer(setup.headerIndex, setup.proposed), error],
      );
      await service.inferAiLayout(
        accountId: bank.id,
        client: client,
        request: request,
        model: model,
      );
      await expectLater(
        service.inferAiLayout(
          accountId: bank.id,
          client: client,
          request: request,
          model: model,
        ),
        throwsA(same(error)),
      );
      final batchId = await service.stageWithLayout(
        accountId: bank.id,
        layout: _bankLayoutFromColumns(setup.proposed),
        headerLineIndex: setup.headerIndex,
      );
      expect(
        (await service.draft(batchId)).ai?.payloadSha256,
        request.payload.sha256Hex,
      );
    });

    test(
      'accepted then a rejected proposal keeps the earlier evidence',
      () async {
        final setup = await intakeBank('accept-reject.pdf');
        final request = service.buildAiLayoutRequest(accountId: bank.id);
        final client = FakeAiClient(
          jsonResults: [
            _aiAnswer(setup.headerIndex, setup.proposed),
            _aiAnswer(setup.headerIndex, setup.proposed, headerLineId: 'p1l99'),
          ],
        );
        expect(
          await service.inferAiLayout(
            accountId: bank.id,
            client: client,
            request: request,
            model: model,
          ),
          isA<LayoutAccepted>(),
        );
        final second = await service.inferAiLayout(
          accountId: bank.id,
          client: client,
          request: request,
          model: model,
        );
        expect((second as LayoutRejected).reason, LayoutRejection.headerLine);
        final batchId = await service.stageWithLayout(
          accountId: bank.id,
          layout: _bankLayoutFromColumns(setup.proposed),
          headerLineIndex: setup.headerIndex,
          saveAsProfileName: 'Kept Evidence',
        );
        final draft = await service.draft(batchId);
        expect(draft.ai?.payloadSha256, request.payload.sha256Hex);
        expect(draft.ai?.model, model);
        final profiles = BankProfileRepository(
          h.db,
          clock: h.clock,
          ids: h.ids,
        );
        expect(
          (await profiles.byId(draft.profileId!))!.origin,
          ProfileOrigin.ai,
        );
      },
    );

    test(
      'a new intake after an accepted proposal drops the evidence',
      () async {
        final setup = await intakeBank('first.pdf');
        await service.inferAiLayout(
          accountId: bank.id,
          client: FakeAiClient(
            jsonResults: [_aiAnswer(setup.headerIndex, setup.proposed)],
          ),
          request: service.buildAiLayoutRequest(accountId: bank.id),
          model: model,
        );
        final second = await intakeBank('second.pdf');
        final batchId = await service.stageWithLayout(
          accountId: bank.id,
          layout: _bankLayoutFromColumns(second.proposed),
          headerLineIndex: second.headerIndex,
          saveAsProfileName: 'Second',
        );
        expect((await service.draft(batchId)).ai, isNull);
      },
    );

    test('the client receives the same instruction and payload instances '
        'the request holds', () async {
      final setup = await intakeBank('same.pdf');
      final request = service.buildAiLayoutRequest(accountId: bank.id);
      final client = _CapturingAiClient(
        _aiAnswer(setup.headerIndex, setup.proposed),
      );
      await service.inferAiLayout(
        accountId: bank.id,
        client: client,
        request: request,
        model: model,
      );
      expect(client.payloads.single, same(request.payload));
      expect(client.prompts.single, same(request.prompt));
      expect(request.prompt, AiPrompt.statementLayoutV1);
    });

    test('no in-memory PDF or another account: Pick the file again', () async {
      final pick = throwsA(
        isA<StateError>().having((e) => e.message, 'm', 'Pick the file again.'),
      );
      expect(() => service.buildAiLayoutRequest(accountId: bank.id), pick);
      final setup = await intakeBank('state.pdf');
      final request = service.buildAiLayoutRequest(accountId: bank.id);
      final other = await h.createBankAccount(name: 'Other');
      expect(() => service.buildAiLayoutRequest(accountId: other.id), pick);
      final client = FakeAiClient(
        jsonResults: [_aiAnswer(setup.headerIndex, setup.proposed)],
      );
      await expectLater(
        service.inferAiLayout(
          accountId: other.id,
          client: client,
          request: request,
          model: model,
        ),
        pick,
      );
      expect(client.calls, isEmpty);
      service.cancelIntake();
      await expectLater(
        service.inferAiLayout(
          accountId: bank.id,
          client: client,
          request: request,
          model: model,
        ),
        pick,
      );
    });
  });

  group('useDifferentLayout (TASK-059 B-2)', () {
    test('after single-profile auto-match discards batch, returns profile as sole candidate, and keeps doc and password flags', () async {
      final pdf1 = await _buildBankPdf(
        opening: '1,000.00',
        closing: '900.00',
        txns: const [('05/04/2026', 'COFFEE', 'REF1', '100.00', '', '900.00')],
      );
      final first = await service.intake(
        accountId: bank.id,
        bytes: pdf1,
        sourceName: 'april.pdf',
      ) as IntakeNeedsLayout;
      final headerIndex = first.pages.first.lines.indexWhere(
        (l) => l.contains('Description') && l.contains('Debit'),
      );
      final proposed = service.proposeColumnsFor(headerIndex);
      final batch1 = await service.stageWithLayout(
        accountId: bank.id,
        layout: _bankLayoutFromColumns(proposed),
        headerLineIndex: headerIndex,
        saveAsProfileName: 'Synth Bank PDF',
      );
      final savedProfileId = (await service.draft(batch1)).profileId!;
      await service.commit(batch1);

      // Save a stale password so the second intake experiences
      // passwordWasNeeded == true and rememberedPasswordFailed == true.
      await secrets.write(SecretNames.pdfPassword(savedProfileId), 'old-pw');
      final encDoc = _simpleExtractedDoc(
        'may.pdf',
        header: 'Date Description Ref No Debit Credit Balance',
      );
      final encService = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: secrets,
        pdfExtract: _encryptedExtractor(
          acceptedPasswords: const {'new-pw'},
          doc: encDoc,
        ),
      );
      final autoRes = await encService.intake(
        accountId: bank.id,
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nmay')),
        sourceName: 'may.pdf',
        passwordPrompt: ({required previousAttemptFailed}) async => 'new-pw',
      );
      expect(autoRes, isA<IntakeStaged>());
      final staged = autoRes as IntakeStaged;
      expect(staged.profile?.id, savedProfileId);
      expect(staged.passwordWasNeeded, isTrue);
      expect(staged.rememberedPasswordFailed, isTrue);

      final needs = await encService.useDifferentLayout(staged.batchId);
      expect(
        await encService.batches(bank.id),
        hasLength(1),
      ); // only committed batch1
      expect(needs.candidates.map((c) => c.id), [savedProfileId]);
      expect(needs.pages.first.lines, [
        for (final l in encDoc.pages.single.lines) l.text,
      ]);
      expect(needs.passwordWasNeeded, isTrue);
      expect(needs.rememberedPasswordFailed, isTrue);
      expect(encService.proposeColumnsFor(1), isNotEmpty);

      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
      final savedProfile = (await profiles.byId(savedProfileId))!;
      final reStaged = await encService.stageWithLayout(
        accountId: bank.id,
        layout: savedProfile.pdfLayout!,
        headerLineIndex: 1,
      );
      expect(reStaged, isNotEmpty);
    });

    test('rejects manually laid-out batches (even when saved as a profile) and stale batchIds', () async {
      final pdf = await _buildBankPdf(
        opening: '1,000.00',
        closing: '900.00',
        txns: const [('05/04/2026', 'COFFEE', 'REF1', '100.00', '', '900.00')],
      );
      final first = await service.intake(
        accountId: bank.id,
        bytes: pdf,
        sourceName: 'april.pdf',
      ) as IntakeNeedsLayout;
      final headerIndex = first.pages.first.lines.indexWhere(
        (l) => l.contains('Description') && l.contains('Debit'),
      );
      final manualBatch = await service.stageWithLayout(
        accountId: bank.id,
        layout: _bankLayoutFromColumns(service.proposeColumnsFor(headerIndex)),
        headerLineIndex: headerIndex,
        saveAsProfileName: 'Manual Saved',
      );

      await expectLater(
        service.useDifferentLayout(manualBatch),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Pick the file again.',
          ),
        ),
      );
      expect((await service.batches(bank.id)).single.id, manualBatch);

      await expectLater(
        service.useDifferentLayout('wrong-batch-id'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Pick the file again.',
          ),
        ),
      );
    });
  });
}
