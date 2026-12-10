// TASK-061: multi-page / cover-page PDFs through ImportService.
// Statement content is invented; no real data.
import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/ai_extraction.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../helpers/fake_ai_client.dart';
import '../../helpers/synthetic_pdf.dart';
import 'import_repository_test_helpers.dart';

/// Date, description, ref, debit, credit, balance.
typedef _Txn = (String, String, String, String, String, String);

const _signature = 'date|description|ref|no|debit|credit|balance';

const _page3Txns = <_Txn>[
  ('02/04/2026', 'UPI/DR/GROCERY MART', 'UPI0001', '250.00', '', '750.00'),
  ('05/04/2026', 'SALARY SAMPLE CO', 'NEFT0002', '', '5,000.00', '5,750.00'),
  ('09/04/2026', 'ATM WDL SAMPLE ATM', 'ATM0003', '1,000.00', '', '4,750.00'),
  ('15/04/2026', 'BBPS ELECTRICITY', 'BBPS0004', '750.00', '', '4,000.00'),
];

const _page4Txns = <_Txn>[
  ('20/04/2026', 'UPI/DR/MOBILE RECHARGE', 'UPI0005', '199.00', '', '3,801.00'),
  ('25/04/2026', 'UPI/CR/STORE REFUND', 'UPI0006', '', '99.00', '3,900.00'),
];

/// Account summary cover: one line has a date in the table's date column and
/// words outside every column.
const _coverPage = [
  PdfText('SAMPLE BANK LIMITED', 40, 30, size: 12),
  PdfText('Account Summary', 40, 50),
  PdfText('Customer ID: XXXX7788', 40, 66),
  PdfText('31/03/2026', SyntheticColumns.date, 90),
  PdfText('Relationship value', 250, 90),
  PdfText('2,45,000.00', 590, 90, alignRight: true),
  PdfText('Savings Account XXXXXX4321', 40, 110),
];

const _disclaimerPage = [
  PdfText('Important Information', 40, 40),
  PdfText('Check every entry and report errors within 30 days.', 40, 56),
  PdfText('Deposits are insured up to the limit set by the regulator.', 40, 72),
  PdfText('Never share your PIN, OTP or password with anyone.', 40, 88),
];

/// Heading at [y], then [txns] 14 pt apart.
List<PdfText> _headerAndRows(double y, List<_Txn> txns) {
  const xs = [
    SyntheticColumns.date,
    SyntheticColumns.description,
    SyntheticColumns.reference,
    SyntheticColumns.debit,
    SyntheticColumns.credit,
    SyntheticColumns.balance,
  ];
  const heads = ['Date', 'Description', 'Ref No', 'Debit', 'Credit', 'Balance'];
  final items = [for (var c = 0; c < 6; c++) PdfText(heads[c], xs[c], y)];
  for (final (i, t) in txns.indexed) {
    final cells = [t.$1, t.$2, t.$3, t.$4, t.$5, t.$6];
    for (var c = 0; c < 6; c++) {
      if (cells[c].isEmpty) continue;
      items.add(PdfText(cells[c], xs[c], y + 18 + i * 14));
    }
  }
  return items;
}

/// Cover, disclaimers, then the table on page 3 with the heading on line
/// [headerLine]. With [continued] the heading repeats on page 4.
Future<Uint8List> _coverStatementPdf({
  int headerLine = 20,
  bool continued = false,
}) {
  final page3 = <PdfText>[
    const PdfText('SAMPLE BANK LIMITED', 40, 20),
    const PdfText('Statement From: 01/04/2026', 40, 28),
    const PdfText('Statement To: 30/04/2026', 40, 36),
    const PdfText('Opening Balance: 1,000.00', 40, 44),
    for (var i = 4; i < headerLine; i++)
      PdfText('ACCOUNT NOTICE ${i - 3}', 40, 52 + (i - 4) * 8.0),
  ];
  final headerY = 52 + (headerLine - 4) * 8.0;
  page3.addAll(_headerAndRows(headerY, _page3Txns));
  if (!continued) {
    page3.add(PdfText('Closing Balance: 4,000.00', 40, headerY + 84));
  }
  return buildSyntheticPdf([
    _coverPage,
    _disclaimerPage,
    page3,
    if (continued)
      [
        const PdfText('SAMPLE BANK LIMITED', 40, 20),
        const PdfText('Statement continued', 40, 36),
        ..._headerAndRows(60, _page4Txns),
        const PdfText('Closing Balance: 3,900.00', 40, 116),
      ],
  ]);
}

PdfLayout _bankLayout(List<LayoutColumn> columns) => PdfLayout(
  statementType: StatementType.bank,
  columns: columns,
  summaryLabels: const {
    'Statement From': 'periodStart',
    'Statement To': 'periodEnd',
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
  },
);

bool _leaksCover(List<ParsedRow> rows, List<ImportIssue> issues) =>
    rows.any((r) => r.sourcePage == 1) ||
    issues.any((i) => i.code == 'misaligned_row');

void main() {
  late ImportRepoHarness h;
  late ImportService service;
  late Account bank;
  late BankProfileRepository profiles;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  setUp(() async {
    h = await ImportRepoHarness.create();
    service = ImportService(
      h.db,
      clock: h.clock,
      ids: h.ids,
      secrets: InMemorySecretStore(),
    );
    bank = await h.createBankAccount(
      name: 'Main Bank',
      openingBalance: const Money(100000),
      openingDate: LocalDate(2026, 4, 1),
    );
    profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
  });

  tearDown(() => h.db.close());

  Future<IntakeResult> intake(Uint8List bytes) =>
      service.intake(accountId: bank.id, bytes: bytes, sourceName: 's.pdf');

  int headerOn(IntakeNeedsLayout needs, int pageNumber) => needs.pages
      .firstWhere((p) => p.pageNumber == pageNumber)
      .lines
      .indexWhere((l) => l.contains('Description') && l.contains('Debit'));

  /// The layout a user gets by tapping the page-3 heading.
  Future<PdfLayout> page3Layout() async {
    final needs = await intake(await _coverStatementPdf()) as IntakeNeedsLayout;
    final cols = service.proposeColumnsFor(headerOn(needs, 3), pageNumber: 3);
    service.cancelIntake();
    return _bankLayout(cols);
  }

  Future<BankProfile> saveProfile(
    PdfLayout layout, {
    String name = 'Synthetic Bank',
    String signature = _signature,
  }) => profiles.create(
    name: name,
    statementType: StatementType.bank,
    sourceFormat: SourceFormat.pdf,
    signature: signature,
    pdfLayout: layout,
  );

  Future<ParsedStatement> parseWhole(PdfLayout layout) async => parseWithLayout(
    await PdfTextExtractor().extract(
      await _coverStatementPdf(),
      sourceName: 's.pdf',
    ),
    layout,
    parserId: 'pdf',
  );

  Future<void> expectPage3RowsOnly(String batchId) async {
    final draft = await service.draft(batchId);
    expect(draft.rows.map((r) => r.date), [
      LocalDate(2026, 4, 2),
      LocalDate(2026, 4, 5),
      LocalDate(2026, 4, 9),
      LocalDate(2026, 4, 15),
    ]);
    expect(draft.rows.every((r) => r.sourcePage == 3), isTrue);
    expect(_leaksCover(draft.rows, draft.evidence.issues), isFalse);
  }

  test('control: parsed from page 1, the cover line leaks in', () async {
    // Lets the other tests tell a table start from a whole-document parse.
    final whole = await parseWhole(await page3Layout());
    expect(_leaksCover(whole.rows, whole.issues), isTrue);
  });

  group('intake', () {
    test('3-page PDF: every page returned, opens on the table page', () async {
      final needs =
          await intake(await _coverStatementPdf()) as IntakeNeedsLayout;
      expect(needs.pages.map((p) => p.pageNumber), [1, 2, 3]);
      expect(needs.initialPageNumber, 3);
      expect(needs.pages[0].lines, contains('Account Summary'));
      expect(needs.pages[1].lines, contains('Important Information'));
      expect(headerOn(needs, 3), 20);
      expect(needs.candidates, isEmpty);
    });

    test('empty page 1: no page-1 requirement, opens on page 2', () async {
      final pdf = await buildSyntheticPdf([const [], _disclaimerPage]);
      final needs = await intake(pdf) as IntakeNeedsLayout;
      expect(needs.pages.map((p) => p.pageNumber), [1, 2]);
      expect(needs.pages.first.lines, isEmpty);
      expect(needs.initialPageNumber, 2);
    });

    test('page-3 signature auto-stages from page 3; useDifferentLayout '
        'reopens on page 3 with every page', () async {
      final profile = await saveProfile(await page3Layout());
      final staged = await intake(await _coverStatementPdf()) as IntakeStaged;
      expect(staged.profile?.id, profile.id);
      await expectPage3RowsOnly(staged.batchId);
      expect((await service.evaluate(staged.batchId)).label, 'reconciled');

      final needs = await service.useDifferentLayout(staged.batchId);
      expect(needs.initialPageNumber, 3);
      expect(needs.pages.map((p) => p.pageNumber), [1, 2, 3]);
      expect(needs.candidates.map((p) => p.id), [profile.id]);
      expect(await service.batches(bank.id), isEmpty);
    });

    test(
      'heading repeated on page 4: first occurrence (page 3) wins',
      () async {
        await saveProfile(await page3Layout());
        final pdf = await _coverStatementPdf(continued: true);
        final staged = await intake(pdf) as IntakeStaged;
        // Starting at page 4 would drop the four page-3 rows.
        final draft = await service.draft(staged.batchId);
        expect(draft.rows.map((r) => r.sourcePage), [3, 3, 3, 3, 4, 4]);
        expect((await service.evaluate(staged.batchId)).label, 'reconciled');
      },
    );

    test('80-line cap per page: heading on line 85 is not matched, on '
        'line 10 it is', () async {
      final profile = await saveProfile(await page3Layout());
      final far = await intake(await _coverStatementPdf(headerLine: 85));
      expect(headerOn(far as IntakeNeedsLayout, 3), 85);
      expect(far.candidates, isEmpty);
      expect(far.initialPageNumber, 3);
      service.cancelIntake();

      final near = await intake(await _coverStatementPdf(headerLine: 10));
      expect((near as IntakeStaged).profile?.id, profile.id);
      await expectPage3RowsOnly(near.batchId);
    });

    test('two profiles with the page-3 signature: both candidates; picking '
        'one stages from page 3', () async {
      final layout = await page3Layout();
      final a = await saveProfile(layout, name: 'Bank A');
      final b = await saveProfile(layout, name: 'Bank B');
      final needs =
          await intake(await _coverStatementPdf()) as IntakeNeedsLayout;
      expect(needs.candidates.map((p) => p.id), unorderedEquals([a.id, b.id]));
      expect(needs.initialPageNumber, 3);
      expect(await service.batches(bank.id), isEmpty);

      final batchId = await service.stageWithProfile(
        accountId: bank.id,
        profileId: a.id,
      );
      await expectPage3RowsOnly(batchId);
    });
  });

  group('page-aware service API', () {
    late int header;
    late PdfLayout layout;

    setUp(() async {
      final needs =
          await intake(await _coverStatementPdf()) as IntakeNeedsLayout;
      header = headerOn(needs, 3);
      layout = _bankLayout(service.proposeColumnsFor(header, pageNumber: 3));
    });

    Future<String> stageOnPage3({String? saveAs}) => service.stageWithLayout(
      accountId: bank.id,
      layout: layout,
      headerLineIndex: header,
      headerPageNumber: 3,
      saveAsProfileName: saveAs,
    );

    test('propose / preview read the chosen page; unknown page -> '
        'ArgumentError; bad line -> RangeError', () async {
      expect(
        layout.columns.map((c) => c.field),
        containsAll([LayoutField.date, LayoutField.debit, LayoutField.balance]),
      );
      final cols = layout.columns;
      final preview = service.previewCellsFor(
        headerLineIndex: header,
        columns: cols,
        pageNumber: 3,
      );
      expect(preview.take(4).map((r) => r.first), [
        '02/04/2026',
        '05/04/2026',
        '09/04/2026',
        '15/04/2026',
      ]);
      final unknownPage = throwsA(
        isA<ArgumentError>()
            .having((e) => e.name, 'name', 'pageNumber')
            .having((e) => e.message, 'message', 'Unknown page.'),
      );
      expect(() => service.proposeColumnsFor(0, pageNumber: 9), unknownPage);
      expect(
        () => service.previewCellsFor(
          headerLineIndex: 0,
          columns: cols,
          pageNumber: 9,
        ),
        unknownPage,
      );
      expect(
        () => service.proposeColumnsFor(99, pageNumber: 3),
        throwsRangeError,
      );
      expect(
        () => service.previewCellsFor(
          headerLineIndex: -1,
          columns: cols,
          pageNumber: 3,
        ),
        throwsRangeError,
      );
      await expectLater(
        service.stageWithLayout(
          accountId: bank.id,
          layout: layout,
          headerLineIndex: 99,
          headerPageNumber: 9,
        ),
        unknownPage,
      );
      await expectLater(
        service.stageWithLayout(
          accountId: bank.id,
          layout: layout,
          headerLineIndex: 99,
          headerPageNumber: 3,
        ),
        throwsRangeError,
      );
      expect(await service.batches(bank.id), isEmpty);
    });

    test('stageWithLayout on page 3 saves the page-3 signature; the same '
        'bytes then auto-stage with it', () async {
      final batchId = await stageOnPage3(saveAs: 'Synthetic Bank');
      await expectPage3RowsOnly(batchId);
      final saved = await profiles.byId(
        (await service.draft(batchId)).profileId!,
      );
      expect(saved!.signature, _signature);

      await service.discard(batchId);
      final again = await intake(await _coverStatementPdf());
      expect((again as IntakeStaged).profile?.id, saved.id);
      await expectPage3RowsOnly(again.batchId);
    });

    test('restageWithMetadata keeps the page-3 table start', () async {
      final batchId = await stageOnPage3();
      await service.restageWithMetadata(
        batchId,
        StatementMetadata(
          type: StatementType.bank,
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(400000),
        ),
      );
      await expectPage3RowsOnly(batchId);
      expect((await service.evaluate(batchId)).label, 'reconciled');
    });

    test('stageWithProfile whose heading is not in the document parses the '
        'whole document (as before)', () async {
      final other = await saveProfile(
        layout,
        name: 'Other Bank',
        signature: 'txn|date|particulars|withdrawal|deposit',
      );
      final batchId = await service.stageWithProfile(
        accountId: bank.id,
        profileId: other.id,
      );
      final whole = await parseWhole(layout);
      final draft = await service.draft(batchId);
      expect(draft.rows.length, whole.rows.length);
      expect(draft.evidence.issues.map((i) => i.code), [
        for (final i in whole.issues) i.code,
      ]);
      expect(_leaksCover(draft.rows, draft.evidence.issues), isTrue);
    });

    test('buildAiLayoutRequest sends only the chosen page', () {
      List<String> ids(int? page) => [
        for (final l
            in service
                .buildAiLayoutRequest(accountId: bank.id, pageNumber: page)
                .sent
                .lines)
          l.id,
      ];
      expect(ids(3), isNotEmpty);
      expect(ids(3).every((id) => id.startsWith('p3l')), isTrue);
      expect(ids(null), ids(3)); // the suggested page is 3
      expect(ids(2).every((id) => id.startsWith('p2l')), isTrue);
      expect(
        () => ids(9),
        throwsA(isA<ArgumentError>().having((e) => e.name, 'n', 'pageNumber')),
      );
      expect(
        () => service.buildAiLayoutRequest(accountId: 'x', pageNumber: 3),
        throwsStateError,
      );
    });

    test('AI-accepted page-3 proposal: evidence kept, rows exclude the '
        'cover', () async {
      final request = service.buildAiLayoutRequest(
        accountId: bank.id,
        pageNumber: 3,
      );
      final answer = {
        'statementType': 'bank',
        'headerLineId': 'p3l${header + 1}',
        'columns': [for (final c in layout.columns) c.toJson()],
        'dateHasTime': false,
        'twoDigitYear': false,
        'newestFirst': false,
        'unsignedAmountMeans': 'none',
        'summaryLabels': [
          for (final e in layout.summaryLabels.entries)
            {'label': e.key, 'field': e.value},
        ],
      };
      final proposal = await service.inferAiLayout(
        accountId: bank.id,
        client: FakeAiClient(jsonResults: [answer]),
        request: request,
        model: 'gemini-test',
      );
      final accepted = proposal as LayoutAccepted;
      expect(accepted.headerPageNumber, 3);
      expect(accepted.headerLineIndex, header);

      final batchId = await service.stageWithLayout(
        accountId: bank.id,
        layout: accepted.layout,
        headerLineIndex: accepted.headerLineIndex,
        headerPageNumber: accepted.headerPageNumber,
      );
      final draft = await service.draft(batchId);
      expect(draft.ai?.payloadSha256, request.payload.sha256Hex);
      expect(draft.ai?.model, 'gemini-test');
      await expectPage3RowsOnly(batchId);
    });
  });
}
