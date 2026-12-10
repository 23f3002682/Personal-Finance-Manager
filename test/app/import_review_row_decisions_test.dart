import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/import_review_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/income/data/income_source_repository.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/rules/data/rule_repository.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _csv =
    'Statement Period,01/04/2026 to 30/04/2026\n'
    'Opening Balance,1000.00\n'
    'Closing Balance,5850.00\n'
    'Date,Narration,Debit,Credit,Balance\n'
    '10/04/2026,CORNER STORE,200.00,,800.00\n'
    '11/04/2026,ACME SALARY,,5000.00,5800.00\n'
    '12/04/2026,REFUND CAFE,,50.00,5850.00\n';

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late String batchId;
  late Rule rule;
  late IncomeSource salarySource;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('review-row-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 4, 30));
    final ids = SequentialIdGenerator(prefix: 'rr');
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
    final bank = await personal.createAccount(
      name: 'HDFC Bank',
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
      ),
    );
    rule = await RuleRepository(database, clock: clock, ids: ids).create(
      name: 'Corner rule',
      source: RuleSource.manual,
      conditions: [NarrationContains('corner')],
      actions: RuleActions(kind: TransactionKind.expense, merchant: 'x'),
    );
    salarySource = await IncomeSourceRepository(
      database,
      ids: ids,
    ).create(name: 'Acme Payroll', type: IncomeSourceType.salary);

    final intake = await services.imports.intake(
      accountId: bank.id,
      bytes: Uint8List.fromList(utf8.encode(_csv)),
      sourceName: 'april.csv',
    );
    batchId = await services.imports.stageWithMapping(
      accountId: bank.id,
      mapping: (intake as IntakeNeedsMapping).suggested!,
      statementType: StatementType.bank,
    );
    // Rule-supplied data, as a rule would have left it on each row.
    await services.imports.setDecision(
      batchId,
      0,
      RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'groceries',
        merchant: 'Corner Store',
        ruleId: rule.id,
      ),
    );
    await services.imports.setDecision(
      batchId,
      1,
      RowDecision(
        action: RowAction.create,
        kind: TransactionKind.income,
        categoryId: 'salary',
        merchant: 'Acme Corp',
        incomeSourceId: salarySource.id,
        ruleId: rule.id,
      ),
    );
    await services.imports.setDecision(
      batchId,
      2,
      RowDecision(action: RowAction.create, merchant: 'Cafe Refunds'),
    );
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  Future<RowDecision> decision(int ordinal) async =>
      (await services.imports.draft(batchId)).decisions[ordinal]!;

  Finder drop(String prefix, int ordinal) => find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('$prefix-$ordinal-'),
  );

  Future<void> choose(
    WidgetTester tester,
    String prefix,
    int ordinal,
    String label,
  ) async {
    final field = drop(prefix, ordinal);
    await tester.scrollUntilVisible(field, 150);
    // Clear of the bottom bar before tapping.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -150));
    await tester.pumpAndSettle();
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    group(
      'review row dropdowns at ${size.width.toInt()}x${size.height.toInt()}',
      () {
        Future<void> pumpReview(WidgetTester tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                servicesProvider.overrideWith((ref) async => services),
              ],
              child: MaterialApp(home: ImportReviewScreen(batchId: batchId)),
            ),
          );
          await tester.pumpAndSettle();
        }

        testWidgets('Category change keeps merchant and drops the rule', (
          tester,
        ) async {
          await pumpReview(tester);
          await choose(tester, 'cat', 0, 'Food & dining');
          final d = await decision(0);
          expect(d.categoryId, 'food');
          expect(d.kind, TransactionKind.expense);
          expect(d.merchant, 'Corner Store');
          expect(d.ruleId, isNull);
        });

        testWidgets('Category change on an income row keeps the source', (
          tester,
        ) async {
          await pumpReview(tester);
          await choose(tester, 'cat', 1, 'Bonus');
          final d = await decision(1);
          expect(d.categoryId, 'bonus');
          expect(d.kind, TransactionKind.income);
          expect(d.incomeSourceId, salarySource.id);
          expect(d.merchant, 'Acme Corp');
          expect(d.ruleId, isNull);
        });

        testWidgets('Kind change away from income drops the source only', (
          tester,
        ) async {
          await pumpReview(tester);
          // A credit row cannot become an expense; refund is its other
          // non-income spending-side kind.
          await choose(tester, 'kind', 1, 'Refund');
          final d = await decision(1);
          expect(d.kind, TransactionKind.refund);
          expect(d.incomeSourceId, isNull);
          expect(d.merchant, 'Acme Corp');
          expect(d.ruleId, isNull);
        });

        testWidgets('Kind change to income keeps merchant, no source', (
          tester,
        ) async {
          await pumpReview(tester);
          await choose(tester, 'kind', 2, 'Income');
          final d = await decision(2);
          expect(d.kind, TransactionKind.income);
          expect(d.incomeSourceId, isNull);
          expect(d.merchant, 'Cafe Refunds');
        });

        testWidgets('Kind change on an expense row keeps merchant', (
          tester,
        ) async {
          await pumpReview(tester);
          await choose(tester, 'kind', 0, 'Adjustment');
          final d = await decision(0);
          expect(d.kind, TransactionKind.adjustment);
          expect(d.merchant, 'Corner Store');
          expect(d.ruleId, isNull);
          expect(tester.takeException(), isNull);
        });
      },
    );
  }
}
