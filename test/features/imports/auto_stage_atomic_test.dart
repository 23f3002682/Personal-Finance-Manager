import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../helpers/synthetic_pdf.dart';
import 'import_repository_test_helpers.dart';

const _aprilCsv =
    'Statement Period,01/04/2026 to 30/04/2026\n'
    'Opening Balance,1000.00\n'
    'Closing Balance,850.00\n'
    'Date,Narration,Debit,Credit,Balance\n'
    '05/04/2026,GROCERY MART,200.00,,800.00\n'
    '12/04/2026,REFUND CAFE,,50.00,850.00\n';

const _mayCsv =
    'Statement Period,01/05/2026 to 31/05/2026\n'
    'Opening Balance,850.00\n'
    'Closing Balance,730.00\n'
    'Date,Narration,Debit,Credit,Balance\n'
    '10/05/2026,METRO PASS,100.00,,750.00\n'
    '11/05/2026,TEA STALL,20.00,,730.00\n';

/// One-row synthetic bank PDF; [rows] are (date, description, debit, balance).
Future<Uint8List> _bankPdf({
  required String from,
  required String to,
  required String opening,
  required String closing,
  required List<(String, String, String, String)> rows,
}) {
  final items = <PdfText>[
    const PdfText('SAMPLE BANK LIMITED', 40, 20, size: 12),
    PdfText('Statement From: $from', 40, 36),
    PdfText('Statement To: $to', 240, 36),
    PdfText('Opening Balance: $opening', 40, 50),
    const PdfText('Date', SyntheticColumns.date, 64),
    const PdfText('Description', SyntheticColumns.description, 64),
    const PdfText('Ref No', SyntheticColumns.reference, 64),
    const PdfText('Debit', SyntheticColumns.debit, 64),
    const PdfText('Credit', SyntheticColumns.credit, 64),
    const PdfText('Balance', SyntheticColumns.balance, 64),
  ];
  var y = 82.0;
  for (final (date, desc, debit, bal) in rows) {
    items
      ..add(PdfText(date, SyntheticColumns.date, y))
      ..add(PdfText(desc, SyntheticColumns.description, y))
      ..add(PdfText(debit, SyntheticColumns.debit, y))
      ..add(PdfText(bal, SyntheticColumns.balance, y));
    y += 14;
  }
  items.add(PdfText('Closing Balance: $closing', 40, y + 10));
  return buildSyntheticPdf([items]);
}

void main() {
  late ImportRepoHarness h;
  late ImportService service;
  late Account bank;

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
  });

  tearDown(() async {
    await h.db.close();
  });

  Uint8List utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

  Future<int> batchCount() async =>
      (await h.db.select(h.db.importBatches).get()).length;

  Future<void> createMetroRule() async {
    await RuleRepository(h.db, clock: h.clock, ids: h.ids).create(
      name: 'Metro rule',
      source: RuleSource.manual,
      conditions: [NarrationContains('metro')],
      actions: RuleActions(kind: TransactionKind.expense, categoryId: 'food'),
    );
  }

  /// The rule repository is private to the service, so the fault is injected
  /// in the database: the "METRO" rule gives a row a default, so the suggestion
  /// step must update that staged row, and this trigger makes the update fail.
  Future<void> armSuggestionFailure() async {
    await createMetroRule();
    await h.db.customStatement(
      'CREATE TRIGGER fail_row_update BEFORE UPDATE ON import_rows '
      "BEGIN SELECT RAISE(ABORT, 'forced failure'); END",
    );
  }

  Future<void> saveCsvProfileAndCommit() async {
    final intake = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes(_aprilCsv),
      sourceName: 'april.csv',
    );
    final batch = await service.stageWithMapping(
      accountId: bank.id,
      mapping: (intake as IntakeNeedsMapping).suggested!,
      statementType: StatementType.bank,
      saveAsProfileName: 'Synth Bank CSV',
    );
    await service.commit(batch);
  }

  test(
    'control: the rule gives the row a default when nothing fails',
    () async {
      await saveCsvProfileAndCommit();
      await createMetroRule();
      final result = await service.intake(
        accountId: bank.id,
        bytes: utf8Bytes(_mayCsv),
        sourceName: 'may.csv',
      );
      final draft = await service.draft((result as IntakeStaged).batchId);
      expect(draft.decisions[0]!.categoryId, 'food');
    },
  );

  test(
    'sheet auto-stage whose suggestion step fails leaves no batch',
    () async {
      await saveCsvProfileAndCommit();
      final before = await batchCount();
      await armSuggestionFailure();

      await expectLater(
        service.intake(
          accountId: bank.id,
          bytes: utf8Bytes(_mayCsv),
          sourceName: 'may.csv',
        ),
        throwsA(anything),
      );

      expect(await batchCount(), before);
      expect(
        () => service.proposeColumnsFor(0),
        throwsStateError,
        reason: 'no file stays in memory after the failed auto-stage',
      );
    },
  );

  test('PDF auto-stage whose suggestion step fails leaves no batch', () async {
    final aprilPdf = await _bankPdf(
      from: '01/04/2026',
      to: '30/04/2026',
      opening: '1,000.00',
      closing: '800.00',
      rows: const [('05/04/2026', 'GROCERY MART', '200.00', '800.00')],
    );
    final needs = await service.intake(
      accountId: bank.id,
      bytes: aprilPdf,
      sourceName: 'april.pdf',
    ) as IntakeNeedsLayout;
    final headerIndex = needs.pages.first.lines.indexWhere(
      (line) => line.contains('Description') && line.contains('Debit'),
    );
    final layout = PdfLayout(
      statementType: StatementType.bank,
      columns: service.proposeColumnsFor(headerIndex),
      summaryLabels: const {
        'Statement From': 'periodStart',
        'Statement To': 'periodEnd',
        'Opening Balance': 'openingBalance',
        'Closing Balance': 'closingBalance',
      },
    );
    final batch = await service.stageWithLayout(
      accountId: bank.id,
      layout: layout,
      headerLineIndex: headerIndex,
      saveAsProfileName: 'Synth Bank PDF',
    );
    await service.commit(batch);
    final profileId = (await service.draft(batch)).profileId!;
    final before = await batchCount();
    await armSuggestionFailure();

    final mayPdf = await _bankPdf(
      from: '01/05/2026',
      to: '31/05/2026',
      opening: '800.00',
      closing: '700.00',
      rows: const [('10/05/2026', 'METRO PASS', '100.00', '700.00')],
    );
    await expectLater(
      service.intake(accountId: bank.id, bytes: mayPdf, sourceName: 'may.pdf'),
      throwsA(anything),
    );

    expect(await batchCount(), before);
    // As for a fresh intake: no PDF is held, so a profile stage has no file.
    expect(
      () => service.stageWithProfile(accountId: bank.id, profileId: profileId),
      throwsStateError,
    );
  });

  test(
    'restageWithMetadata whose suggestion step fails keeps rows and decisions',
    () async {
      await saveCsvProfileAndCommit();
      final staged = await service.intake(
        accountId: bank.id,
        bytes: utf8Bytes(_mayCsv),
        sourceName: 'may.csv',
      ) as IntakeStaged;
      // A user decision on the row no rule touches; a reset would lose it.
      await service.setDecision(
        staged.batchId,
        1,
        RowDecision(action: RowAction.skipUser),
      );
      final before = await service.draft(staged.batchId);
      await armSuggestionFailure();

      await expectLater(
        service.restageWithMetadata(
          staged.batchId,
          StatementMetadata(
            periodStart: LocalDate(2026, 5, 1),
            periodEnd: LocalDate(2026, 5, 31),
            openingBalance: const Money(85000),
            closingBalance: const Money(70000),
          ),
        ),
        throwsA(anything),
      );

      final after = await service.draft(staged.batchId);
      expect(after.decisions, before.decisions);
      expect(after.decisions[1]!.action, RowAction.skipUser);
      expect(after.metadata.toJson(), before.metadata.toJson());
      expect(
        [for (final r in after.rows) r.toJson()],
        [for (final r in before.rows) r.toJson()],
      );
    },
  );
}
