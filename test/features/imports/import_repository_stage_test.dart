import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  group('stage, restage, discard, deletePermanently, and listings', () {
    test(
      'stage persists batch & default decisions; draft loads round-trip',
      () async {
        final bank = await h.createBankAccount(openingBalance: m(50000));
        await seedBankProfile(h.db, id: 'prof-1');

        final statement = buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(50000),
          closingBalance: m(35000),
          rows: [
            bankRow(
              ordinal: 0,
              date: d('2026-04-05'),
              narration: 'GROCERY SHOP',
              debit: m(15000),
              balance: m(35000),
            ),
          ],
        );

        final batchId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('apr-stmt'),
          sourceName: 'april_bank.csv',
          statementType: StatementType.bank,
          profileId: 'prof-1',
          statement: statement,
        );

        final draft = await h.imports.draft(batchId);
        expect(draft.status, 'staged');
        expect(draft.reconcileStatus, 'pending');
        expect(draft.sourceName, 'april_bank.csv');
        expect(draft.statementType, StatementType.bank);
        expect(draft.profileId, 'prof-1');
        expect(draft.rows.single.narration, 'GROCERY SHOP');
        expect(draft.decisions[0]!.action, RowAction.create);

        final list = await h.imports.batches(bank.id);
        expect(list.single.id, batchId);
        expect(list.single.counts.create, 1);
        expect(list.single.period?.start, d('2026-04-01'));
        expect(list.single.period?.end, d('2026-04-30'));
      },
    );

    test(
      'restage replaces rows and resets decisions; discard frees slot',
      () async {
        final bank = await h.createBankAccount();
        final s1 = buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(0),
          closingBalance: m(0),
          rows: [bankRow(ordinal: 0, date: d('2026-04-02'), debit: m(1000))],
        );
        final batchId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('f1'),
          sourceName: 'f1.csv',
          statementType: StatementType.bank,
          statement: s1,
        );
        await h.imports.setDecision(
          batchId,
          0,
          RowDecision(action: RowAction.skipUser),
        );
        expect(
          (await h.imports.draft(batchId)).decisions[0]!.action,
          RowAction.skipUser,
        );

        final s2 = buildStatement(
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(0),
          closingBalance: m(2000),
          rows: [
            bankRow(ordinal: 0, date: d('2026-04-03'), credit: m(5000)),
            bankRow(ordinal: 1, date: d('2026-04-04'), debit: m(3000)),
          ],
        );
        await h.imports.restage(batchId, s2);
        final afterRestage = await h.imports.draft(batchId);
        expect(afterRestage.rows, hasLength(2));
        expect(afterRestage.decisions[0]!.action, RowAction.create);
        expect(afterRestage.metadata.closingBalance, m(2000));

        await h.imports.discard(batchId);
        expect(await h.imports.batches(bank.id), isEmpty);

        // Re-staging exact same fileHash is allowed once discarded.
        final secondId = await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('f1'),
          sourceName: 'f1.csv',
          statementType: StatementType.bank,
          statement: s1,
        );
        expect(secondId, isNot(batchId));
      },
    );

    test('stage refusals: blank hash, archived account, missing profile, unique constraints', () async {
      final bank = await h.createBankAccount();
      final otherBank = await h.createBankAccount(name: 'Second Bank');
      final archived = await h.createBankAccount(
        name: 'Closed',
        archived: true,
      );
      final s = buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        rows: [bankRow(ordinal: 0, date: d('2026-04-01'), credit: m(10000))],
      );

      await expectLater(
        h.imports.stage(
          accountId: bank.id,
          fileHash: '  ',
          sourceName: 'a.csv',
          statementType: StatementType.bank,
          statement: s,
        ),
        throwsArgumentError,
      );
      await expectLater(
        h.imports.stage(
          accountId: archived.id,
          fileHash: hashOf('x'),
          sourceName: 'a.csv',
          statementType: StatementType.bank,
          statement: s,
        ),
        throwsStateError,
      );
      await expectLater(
        h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('x'),
          sourceName: 'a.csv',
          statementType: StatementType.bank,
          profileId: 'missing-profile',
          statement: s,
        ),
        throwsStateError,
      );

      final secretStatement = buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(10000),
        rows: [
          bankRow(
            ordinal: 0,
            date: d('2026-04-02'),
            narration: 'SECRET_NARRATION 9988776655',
            credit: m(10000),
          ),
        ],
      );
      final stagedId = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('dup'),
        sourceName: 'dup.csv',
        statementType: StatementType.bank,
        statement: secretStatement,
      );

      // Different file hash on same account blocked by open staged draft.
      try {
        await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('other'),
          sourceName: 'other.csv',
          statementType: StatementType.bank,
          statement: s,
        );
        fail('Expected open-draft StateError');
      } on StateError catch (e) {
        expect(e.message, contains('open draft'));
        expectNoSensitiveLeak(e);
      }

      // Same file hash on ANOTHER account is allowed.
      final otherId = await h.imports.stage(
        accountId: otherBank.id,
        fileHash: hashOf('dup'),
        sourceName: 'dup.csv',
        statementType: StatementType.bank,
        statement: secretStatement,
      );
      expect(otherId, isNotEmpty);

      // Commit stagedId, then block duplicate live fileHash with batch ID notice.
      await h.imports.commit(stagedId);
      await expectLater(h.imports.discard(stagedId), throwsStateError);
      await expectLater(h.imports.restage(stagedId, s), throwsStateError);
      await expectLater(
        h.imports.deletePermanently(stagedId),
        throwsStateError,
      );

      try {
        await h.imports.stage(
          accountId: bank.id,
          fileHash: hashOf('dup'),
          sourceName: 'dup.csv',
          statementType: StatementType.bank,
          statement: secretStatement,
        );
        fail('Expected duplicate-hash StateError');
      } on StateError catch (e) {
        expect(e.message, contains(stagedId));
        expectNoSensitiveLeak(e);
      }

      // Undo allows re-staging exact same fileHash; deletePermanently removes undone batch.
      await h.imports.undo(stagedId);
      final restagedAfterUndo = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('dup'),
        sourceName: 'dup.csv',
        statementType: StatementType.bank,
        statement: secretStatement,
      );
      expect(restagedAfterUndo, isNot(stagedId));
      await h.imports.deletePermanently(stagedId);
      final summaryIds = (await h.imports.batches(bank.id)).map((b) => b.id);
      expect(summaryIds, [restagedAfterUndo]);
    });

    test('batches ordering is newest first with accurate row counts', () async {
      final bank = await h.createBankAccount();
      final s1 = buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(1000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-02'), credit: m(1000))],
      );
      final manual = await h.personal.addManual(
        accountId: bank.id,
        date: d('2026-05-02'),
        amount: m(100),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: 'food',
        narration: 'Existing',
      );
      expect(manual.id, isNotEmpty);

      final b1 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('m1'),
        sourceName: 'may.csv',
        statementType: StatementType.bank,
        statement: buildStatement(
          periodStart: d('2026-05-01'),
          periodEnd: d('2026-05-31'),
          openingBalance: m(-500),
          closingBalance: m(-1100),
          rows: [
            bankRow(ordinal: 0, date: d('2026-05-02'), debit: m(100)),
            bankRow(ordinal: 1, date: d('2026-05-03'), debit: m(200)),
            bankRow(ordinal: 2, date: d('2026-05-04'), debit: m(300)),
          ],
        ),
      );
      await h.imports.setDecision(
        b1,
        0,
        RowDecision(action: RowAction.adoptExisting, matchedEntryId: manual.id),
      );
      await h.imports.setDecision(
        b1,
        1,
        RowDecision(action: RowAction.skipUser),
      );
      await h.imports.commit(b1, acceptIncomplete: true);

      h.clock.advance(const Duration(days: 5));
      final b2 = await h.imports.stage(
        accountId: bank.id,
        fileHash: hashOf('m2'),
        sourceName: 'jun.csv',
        statementType: StatementType.bank,
        statement: s1,
      );

      final list = await h.imports.batches(bank.id);
      expect(list.map((b) => b.id).toList(), [b2, b1]);
      expect(
        list[1].counts,
        const ImportRowCounts(create: 1, adoptExisting: 1, skipUser: 1),
      );
      expect(list[1].committedAt, isNotNull);
    });

    test('evidence codec round-trips cardDue, omits when null, and rejects malformed cardDue', () async {
      final card = await h.createCardAccount();

      final withoutDue = buildStatement(
        statementType: StatementType.creditCard,
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(5000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(5000))],
      );
      final noDueId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('no-due'),
        sourceName: 'nodue.pdf',
        statementType: StatementType.creditCard,
        statement: withoutDue,
      );
      final noDueBatch = await (h.db.select(
        h.db.importBatches,
      )..where((t) => t.id.equals(noDueId))).getSingle();
      final noDueJson =
          jsonDecode(noDueBatch.evidenceJson) as Map<String, Object?>;
      expect(noDueJson.containsKey('cardDue'), isFalse);
      expect((await h.imports.draft(noDueId)).cardDue, isNull);
      await h.imports.discard(noDueId);

      final withDue = ParsedStatement(
        parserId: 'pdf-layout/v1',
        metadata: StatementMetadata(
          type: StatementType.creditCard,
          periodStart: d('2026-04-01'),
          periodEnd: d('2026-04-30'),
          openingBalance: m(0),
          closingBalance: m(5000),
        ),
        rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(5000))],
        cardDue: CardDueInfo(
          totalDue: m(5000),
          minimumDue: m(500),
          dueDate: d('2026-05-18'),
        ),
      );
      final dueId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('with-due'),
        sourceName: 'withdue.pdf',
        statementType: StatementType.creditCard,
        statement: withDue,
      );
      final loaded = await h.imports.draft(dueId);
      expect(loaded.cardDue?.totalDue, m(5000));
      expect(loaded.cardDue?.minimumDue, m(500));
      expect(loaded.cardDue?.dueDate, d('2026-05-18'));
      expect(loaded.evidence.cardDue?.dueDate, d('2026-05-18'));

      final dueBatch = await (h.db.select(
        h.db.importBatches,
      )..where((t) => t.id.equals(dueId))).getSingle();
      final baseDecoded =
          jsonDecode(dueBatch.evidenceJson) as Map<String, Object?>;

      for (final badCardDue in <Object?>[
        'not-a-map',
        123,
        {'totalDue': '5000'},
        {'minimumDue': 12.5},
        {'dueDate': 20260518},
        {'dueDate': '2026-02-30'},
      ]) {
        final mutated = Map<String, Object?>.from(baseDecoded)
          ..['cardDue'] = badCardDue;
        await h.db.customUpdate(
          'UPDATE import_batches SET evidence_json = ? WHERE id = ?',
          updates: {h.db.importBatches},
          variables: [Variable(jsonEncode(mutated)), Variable(dueId)],
        );
        await expectLater(h.imports.draft(dueId), throwsFormatException);
      }

      final withExtraKey = Map<String, Object?>.from(baseDecoded)
        ..['cardDue'] = {
          'totalDue': 5000,
          'minimumDue': 500,
          'dueDate': '2026-05-18',
          'extra': 1,
        };
      await h.db.customUpdate(
        'UPDATE import_batches SET evidence_json = ? WHERE id = ?',
        updates: {h.db.importBatches},
        variables: [Variable(jsonEncode(withExtraKey)), Variable(dueId)],
      );
      final ignoredExtra = await h.imports.draft(dueId);
      expect(ignoredExtra.cardDue?.totalDue, m(5000));
      expect(ignoredExtra.cardDue?.minimumDue, m(500));
      expect(ignoredExtra.cardDue?.dueDate, d('2026-05-18'));
    });

    test('recentPdfProfileIds returns distinct PDF profiles for the account newest first', () async {
      final acc1 = await h.createBankAccount(
        name: 'Bank 1',
        openingDate: d('2026-01-01'),
      );
      final acc2 = await h.createBankAccount(
        name: 'Bank 2',
        openingDate: d('2026-01-01'),
      );
      final profiles = BankProfileRepository(h.db, clock: h.clock, ids: h.ids);

      final layout = PdfLayout(
        statementType: StatementType.bank,
        columns: [
          LayoutColumn(field: LayoutField.date, left: 30, right: 90),
          LayoutColumn(field: LayoutField.narration, left: 95, right: 300),
          LayoutColumn(field: LayoutField.debit, left: 305, right: 380),
          LayoutColumn(field: LayoutField.credit, left: 385, right: 460),
        ],
      );
      final csvProf = await profiles.create(
        name: 'CSV Profile',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
        ),
      );
      final pdf1 = await profiles.create(
        name: 'PDF 1',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
      );
      final pdf2 = await profiles.create(
        name: 'PDF 2',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
      );
      final pdf3 = await profiles.create(
        name: 'PDF 3',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
      );
      final pdf4Archived = await profiles.create(
        name: 'PDF 4',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
      );
      await profiles.archive(pdf4Archived.id);
      final otherAccPdf = await profiles.create(
        name: 'PDF Other',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.pdf,
        pdfLayout: layout,
      );

      final stmt = buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(0),
      );

      Future<void> stageCommitAndAdvance(
        String accountId,
        String? profileId,
        String seed,
        int month,
      ) async {
        final start = LocalDate(2026, month, 1);
        final end = start.yearMonth.lastDay;
        final batchId = await h.imports.stage(
          accountId: accountId,
          fileHash: hashOf(seed),
          sourceName: '$seed.pdf',
          statementType: StatementType.bank,
          profileId: profileId,
          statement: buildStatement(
            periodStart: start,
            periodEnd: end,
            openingBalance: m(0),
            closingBalance: m(0),
          ),
        );
        await h.imports.commit(batchId, acceptIncomplete: true);
        h.clock.advance(const Duration(minutes: 1));
      }

      // Oldest: pdf3 (committed), then pdf4Archived (undone), csvProf, null, pdf1, pdf2, pdf1 again (staged).
      await stageCommitAndAdvance(acc1.id, pdf3.id, 'b1', 1);
      final undoneId = await h.imports.stage(
        accountId: acc1.id,
        fileHash: hashOf('b2'),
        sourceName: 'b2.pdf',
        statementType: StatementType.bank,
        profileId: pdf4Archived.id,
        statement: buildStatement(
          periodStart: d('2026-02-01'),
          periodEnd: d('2026-02-28'),
          openingBalance: m(0),
          closingBalance: m(0),
        ),
      );
      await h.imports.commit(undoneId, acceptIncomplete: true);
      await h.imports.undo(undoneId);
      h.clock.advance(const Duration(minutes: 1));

      await stageCommitAndAdvance(acc1.id, csvProf.id, 'b3', 3);
      await stageCommitAndAdvance(acc1.id, null, 'b4', 4);
      await stageCommitAndAdvance(acc1.id, pdf1.id, 'b5', 5);
      await stageCommitAndAdvance(acc1.id, pdf2.id, 'b6', 6);

      // Other account's newer batch must not leak into acc1.
      await stageCommitAndAdvance(acc2.id, otherAccPdf.id, 'other', 1);

      // Staged batch on acc1 using pdf1 again makes pdf1 newest without duplicating it.
      await h.imports.stage(
        accountId: acc1.id,
        fileHash: hashOf('b7'),
        sourceName: 'b7.pdf',
        statementType: StatementType.bank,
        profileId: pdf1.id,
        statement: stmt,
      );

      expect(await h.imports.recentPdfProfileIds(acc1.id), [
        pdf1.id,
        pdf2.id,
        pdf4Archived.id,
      ]);
      expect(await h.imports.recentPdfProfileIds(acc2.id), [otherAccPdf.id]);
    });

    test('stage refuses mismatched statementType per account type without writing anything', () async {
      final bank = await h.createBankAccount();
      final card = await h.createCardAccount();
      final cash = await h.createCashAccount();
      final wallet = await h.personal.createAccount(
        name: 'UPI Wallet',
        type: AccountType.wallet,
        openingBalance: m(0),
        openingDate: d('2026-04-01'),
      );
      final loan = await h.personal.createAccount(
        name: 'Home Loan',
        type: AccountType.loan,
        openingBalance: m(-500000),
        openingDate: d('2026-04-01'),
      );

      final bankStatement = buildStatement(
        statementType: StatementType.bank,
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(10000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-05'), credit: m(10000))],
      );
      final cardStatement = buildStatement(
        statementType: StatementType.creditCard,
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(0),
        closingBalance: m(10000),
        rows: [bankRow(ordinal: 0, date: d('2026-04-05'), debit: m(10000))],
      );

      final fitError = throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'This statement type does not fit the account.',
        ),
      );

      final before = await dumpAllTables(h.db);

      // Card statement on bank, cash, wallet, loan -> refused, nothing written.
      for (final account in [bank, cash, wallet, loan]) {
        await expectLater(
          h.imports.stage(
            accountId: account.id,
            fileHash: hashOf('card-on-${account.type.name}'),
            sourceName: 'card.pdf',
            statementType: StatementType.creditCard,
            statement: cardStatement,
          ),
          fitError,
        );
      }

      // Bank statement on creditCard -> refused, nothing written.
      await expectLater(
        h.imports.stage(
          accountId: card.id,
          fileHash: hashOf('bank-on-card'),
          sourceName: 'bank.pdf',
          statementType: StatementType.bank,
          statement: bankStatement,
        ),
        fitError,
      );

      expect(await dumpAllTables(h.db), before);

      // Fitting combinations succeed: bank statement on cash, wallet, loan; card on creditCard.
      for (final account in [cash, wallet, loan]) {
        final id = await h.imports.stage(
          accountId: account.id,
          fileHash: hashOf('bank-on-${account.type.name}'),
          sourceName: '${account.type.name}.pdf',
          statementType: StatementType.bank,
          statement: bankStatement,
        );
        expect((await h.imports.draft(id)).status, 'staged');
      }
      final cardBatchId = await h.imports.stage(
        accountId: card.id,
        fileHash: hashOf('card-on-card'),
        sourceName: 'card.pdf',
        statementType: StatementType.creditCard,
        statement: cardStatement,
      );
      expect((await h.imports.draft(cardBatchId)).status, 'staged');
    });
  });
}
