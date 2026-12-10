import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import 'import_repository_test_helpers.dart';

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
      openingBalance: const Money(100000), // ₹1,000.00
      openingDate: LocalDate(2026, 4, 1),
    );
  });

  tearDown(() async {
    await h.db.close();
  });

  Uint8List utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

  const aprilCsv =
      'Statement Period,01/04/2026 to 30/04/2026\n'
      'Opening Balance,1000.00\n'
      'Closing Balance,850.00\n'
      'Date,Narration,Debit,Credit,Balance\n'
      '05/04/2026,GROCERY MART,200.00,,800.00\n'
      '12/04/2026,REFUND CAFE,,50.00,850.00\n';

  const mayCsv =
      'Statement Period,01/05/2026 to 31/05/2026\n'
      'Opening Balance,850.00\n'
      'Closing Balance,750.00\n'
      'Date,Narration,Debit,Credit,Balance\n'
      '10/05/2026,METRO PASS,100.00,,750.00\n';

  test('unsupported routes return friendly messages', () async {
    final pdf = await service.intake(
      accountId: bank.id,
      bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nfake')),
      sourceName: 'stmt.pdf',
    );
    expect(pdf, isA<IntakeUnsupported>());
    expect(
      (pdf as IntakeUnsupported).message,
      'This file could not be opened as a PDF. It may be damaged or unsupported.',
    );

    final legacyXls = await service.intake(
      accountId: bank.id,
      bytes: Uint8List.fromList(const [
        0xD0,
        0xCF,
        0x11,
        0xE0,
        0xA1,
        0xB1,
        0x1A,
        0xE1,
      ]),
      sourceName: 'old.xls',
    );
    expect(legacyXls, isA<IntakeUnsupported>());
    expect(
      (legacyXls as IntakeUnsupported).message,
      'Save the file as XLSX or CSV and try again.',
    );

    final html = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes('<html><table><tr><td>Hi</td></tr></table></html>'),
      sourceName: 'fake.xls',
    );
    expect(html, isA<IntakeUnsupported>());
    expect(
      (html as IntakeUnsupported).message,
      'Save the file as XLSX or CSV and try again.',
    );

    final empty = await service.intake(
      accountId: bank.id,
      bytes: Uint8List(0),
      sourceName: 'empty.csv',
    );
    expect(empty, isA<IntakeUnsupported>());
  });

  test(
    'a PNG named .csv is refused as not a statement and stages nothing',
    () async {
      final png = Uint8List.fromList(const [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR chunk
      ]);

      final result = await service.intake(
        accountId: bank.id,
        bytes: png,
        sourceName: 'x.csv',
      );

      expect(result, isA<IntakeUnsupported>());
      expect(
        (result as IntakeUnsupported).message,
        'This file is not a statement. Choose a PDF, XLSX or CSV file.',
      );
      expect(await service.batches(bank.id), isEmpty);
      expect(
        () => service.proposeColumnsFor(0),
        throwsStateError,
        reason: 'no file is kept in memory',
      );
    },
  );

  test('intake -> needsMapping with suggestion -> save profile -> auto-match second file -> commit -> undo', () async {
    final intake1 = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes(aprilCsv),
      sourceName: 'april.csv',
    );
    expect(intake1, isA<IntakeNeedsMapping>());
    final needsMap = intake1 as IntakeNeedsMapping;
    expect(needsMap.suggested, isNotNull);
    expect(needsMap.suggested!.dateColumn, 'Date');
    expect(needsMap.suggested!.narrationColumn, 'Narration');
    expect(needsMap.suggested!.debitColumn, 'Debit');
    expect(needsMap.suggested!.creditColumn, 'Credit');
    expect(needsMap.candidates, isEmpty);

    final batch1 = await service.stageWithMapping(
      accountId: bank.id,
      mapping: needsMap.suggested!,
      statementType: StatementType.bank,
      saveAsProfileName: 'Synth Bank CSV',
    );

    final eval1 = await service.evaluate(batch1);
    expect(eval1.canCommit, isTrue);
    expect(eval1.label, 'reconciled');

    await service.commit(batch1);
    final batchesAfterCommit = await service.batches(bank.id);
    expect(batchesAfterCommit.single.status, 'committed');
    expect(batchesAfterCommit.single.reconcileStatus, 'reconciled');

    // Second file with identical headers auto-matches saved CSV profile.
    final intake2 = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes(mayCsv),
      sourceName: 'may.csv',
    );
    expect(intake2, isA<IntakeStaged>());
    final staged2 = intake2 as IntakeStaged;
    expect(staged2.profile?.name, 'Synth Bank CSV');

    final eval2 = await service.evaluate(staged2.batchId);
    expect(eval2.canCommit, isTrue);
    expect(eval2.label, 'reconciled');
    await service.commit(staged2.batchId);

    // Undo May batch, verify status becomes undone.
    await service.undo(staged2.batchId);
    final batchesAfterUndo = await service.batches(bank.id);
    expect(
      batchesAfterUndo.firstWhere((b) => b.id == staged2.batchId).status,
      'undone',
    );
  });

  test('a failed CSV stage with saveAsProfileName leaves no profile', () async {
    final first = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes(aprilCsv),
      sourceName: 'april.csv',
    );
    await service.stageWithMapping(
      accountId: bank.id,
      mapping: (first as IntakeNeedsMapping).suggested!,
      statementType: StatementType.bank,
    );
    // The account already holds a staged batch, so the next stage fails on
    // import_one_staged after the profile was created.
    final second = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes(mayCsv),
      sourceName: 'may.csv',
    );
    await expectLater(
      service.stageWithMapping(
        accountId: bank.id,
        mapping: (second as IntakeNeedsMapping).suggested!,
        statementType: StatementType.bank,
        saveAsProfileName: 'Rolled Back CSV',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Finish or discard the open draft for this account first.',
        ),
      ),
    );
    expect(await h.db.select(h.db.bankProfiles).get(), isEmpty);
    expect(await service.batches(bank.id), hasLength(1));
  });

  test('ambiguous profile match yields needsMapping with candidates', () async {
    final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);
    const mapping = CsvMapping(
      dateColumn: 'Date',
      narrationColumn: 'Narration',
      debitColumn: 'Debit',
      creditColumn: 'Credit',
    );
    await profiles.create(
      name: 'Bank A',
      statementType: StatementType.bank,
      sourceFormat: SourceFormat.csv,
      csvMapping: mapping,
      signature: 'date|narration|debit|credit|balance',
    );
    await profiles.create(
      name: 'Bank B',
      statementType: StatementType.bank,
      sourceFormat: SourceFormat.csv,
      csvMapping: mapping,
      signature: 'date|narration|debit|credit|balance',
    );
    // An XLSX profile with the same signature must not interfere with CSV.
    await profiles.create(
      name: 'Bank XLSX',
      statementType: StatementType.bank,
      sourceFormat: SourceFormat.xlsx,
      csvMapping: mapping,
      signature: 'date|narration|debit|credit|balance',
    );

    final result = await service.intake(
      accountId: bank.id,
      bytes: utf8Bytes(aprilCsv),
      sourceName: 'april.csv',
    );
    expect(result, isA<IntakeNeedsMapping>());
    final needsMap = result as IntakeNeedsMapping;
    expect(needsMap.candidates.map((c) => c.name), ['Bank A', 'Bank B']);
  });

  test(
    'restageWithMetadata requires in-memory bytes and updates draft',
    () async {
      const csvNoMeta =
          'Date,Narration,Debit,Credit\n'
          '05/04/2026,GROCERY MART,200.00,\n';

      await service.intake(
        accountId: bank.id,
        bytes: utf8Bytes(csvNoMeta),
        sourceName: 'nometa.csv',
      );
      final batchId = await service.stageWithMapping(
        accountId: bank.id,
        mapping: const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
          dateOrder: DateOrder.dayFirst,
        ),
        statementType: StatementType.bank,
      );

      var outcome = await service.evaluate(batchId);
      expect(outcome.canCommit, isFalse);

      await service.restageWithMetadata(
        batchId,
        StatementMetadata(
          type: StatementType.bank,
          periodStart: LocalDate(2026, 4, 1),
          periodEnd: LocalDate(2026, 4, 30),
          openingBalance: const Money(100000),
          closingBalance: const Money(80000),
        ),
      );

      outcome = await service.evaluate(batchId);
      expect(outcome.canCommit, isTrue);
      expect(outcome.label, 'reconciled');

      // A fresh ImportService instance has no bytes in memory -> StateError.
      final restarted = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: InMemorySecretStore(),
      );
      await expectLater(
        () => restarted.restageWithMetadata(batchId, const StatementMetadata()),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Pick the file again to change the statement details.',
          ),
        ),
      );
    },
  );

  test(
    'cancelIntake clears unstaged CSV intake and is a no-op once staged',
    () async {
      final res = await service.intake(
        accountId: bank.id,
        bytes: utf8Bytes(aprilCsv),
        sourceName: 'april.csv',
      );
      expect(res, isA<IntakeNeedsMapping>());
      final mapping = (res as IntakeNeedsMapping).suggested!;

      service.cancelIntake();
      await expectLater(
        () => service.stageWithMapping(
          accountId: bank.id,
          mapping: mapping,
          statementType: StatementType.bank,
        ),
        throwsStateError,
      );

      await service.intake(
        accountId: bank.id,
        bytes: utf8Bytes(aprilCsv),
        sourceName: 'april.csv',
      );
      final batchId = await service.stageWithMapping(
        accountId: bank.id,
        mapping: mapping,
        statementType: StatementType.bank,
      );
      service.cancelIntake();
      expect(service.hasInMemoryBytesFor(batchId), isTrue);
    },
  );
}
