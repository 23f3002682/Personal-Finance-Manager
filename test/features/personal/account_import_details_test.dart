import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/ledger_forms.dart';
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
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final opening = LocalDate(2026, 4, 1);

  group('Account model validation', () {
    test('accepts null and 4 ASCII digits, rejects invalid numberLast4', () {
      final defaultAcc = Account(
        id: 'a1',
        name: 'Cash',
        type: AccountType.cash,
        openingDate: opening,
      );
      expect(defaultAcc.numberLast4, isNull);
      expect(defaultAcc.tracking, AccountTracking.manual);

      final stmtAcc = Account(
        id: 'a2',
        name: 'HDFC',
        type: AccountType.bank,
        openingDate: opening,
        numberLast4: '1234',
        tracking: AccountTracking.statement,
      );
      expect(stmtAcc.numberLast4, '1234');
      expect(stmtAcc.tracking, AccountTracking.statement);

      for (final bad in const ['123', '12345', '12a4', '']) {
        expect(
          () => Account(
            id: 'bad',
            name: 'Bad',
            type: AccountType.bank,
            openingDate: opening,
            numberLast4: bad,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Last 4 digits must be exactly four digits.',
            ),
          ),
        );
      }
    });
  });

  group('PersonalRepository account import details', () {
    late AppDatabase db;
    late FixedClock clock;
    late SequentialIdGenerator ids;
    late PersonalRepository personal;
    late ImportRepository imports;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      clock = FixedClock(DateTime.utc(2026, 4, 30, 12));
      ids = SequentialIdGenerator(prefix: 'id');
      personal = PersonalRepository(database: db, clock: clock, ids: ids);
      imports = ImportRepository(db, clock: clock, ids: ids);
    });

    tearDown(() async {
      await db.close();
    });

    Future<String> snapshotAccountsAndLogs() async {
      final accounts =
          (await db.customSelect('SELECT * FROM accounts ORDER BY id').get())
              .map((r) => r.data)
              .toList();
      final logs =
          (await db.customSelect('SELECT * FROM change_logs ORDER BY id').get())
              .map((r) => r.data)
              .toList();
      return jsonEncode({'accounts': accounts, 'change_logs': logs});
    }

    ParsedStatement sampleStatement() => ParsedStatement(
      parserId: 'test/v1',
      metadata: StatementMetadata(
        type: StatementType.bank,
        periodStart: LocalDate(2026, 4, 1),
        periodEnd: LocalDate(2026, 4, 30),
        openingBalance: const Money(10000),
        closingBalance: const Money(5000),
      ),
      rows: [
        ParsedRow(
          ordinal: 0,
          date: LocalDate(2026, 4, 10),
          narration: 'SYNTH',
          amount: const Money(5000),
          direction: EntryDirection.debit,
          raw: const {'raw': '0'},
        ),
      ],
    );

    test('createAccount round-trips numberLast4 and tracking and editAccount without importDetails preserves them', () async {
      final created = await personal.createAccount(
        name: 'Primary Bank',
        type: AccountType.bank,
        openingDate: opening,
        numberLast4: '9876',
        tracking: AccountTracking.statement,
      );
      expect(created.numberLast4, '9876');
      expect(created.tracking, AccountTracking.statement);

      final readBack = await personal.account(created.id);
      expect(readBack.numberLast4, '9876');
      expect(readBack.tracking, AccountTracking.statement);

      await personal.editAccount(
        id: created.id,
        name: 'Renamed Bank',
        openingDate: opening,
        openingBalance: Money.zero,
        archived: false,
      );
      final afterNameEdit = await personal.account(created.id);
      expect(afterNameEdit.name, 'Renamed Bank');
      expect(afterNameEdit.numberLast4, '9876');
      expect(afterNameEdit.tracking, AccountTracking.statement);

      await personal.editAccount(
        id: created.id,
        name: 'Renamed Bank',
        openingDate: opening,
        openingBalance: Money.zero,
        archived: false,
        importDetails: (numberLast4: null, tracking: AccountTracking.manual),
      );
      final afterClear = await personal.account(created.id);
      expect(afterClear.numberLast4, isNull);
      expect(afterClear.tracking, AccountTracking.manual);
    });

    test('editAccount allows manual -> statement and statement -> manual with no batches or only undone batches', () async {
      final acc = await personal.createAccount(
        name: 'Bank',
        type: AccountType.bank,
        openingDate: opening,
        openingBalance: const Money(10000),
      );
      expect(acc.tracking, AccountTracking.manual);

      // manual -> statement always allowed.
      await personal.editAccount(
        id: acc.id,
        name: acc.name,
        openingDate: opening,
        openingBalance: const Money(10000),
        archived: false,
        importDetails: (
          numberLast4: '1111',
          tracking: AccountTracking.statement,
        ),
      );
      expect(
        (await personal.account(acc.id)).tracking,
        AccountTracking.statement,
      );

      // statement -> manual allowed with no batches.
      await personal.editAccount(
        id: acc.id,
        name: acc.name,
        openingDate: opening,
        openingBalance: const Money(10000),
        archived: false,
        importDetails: (numberLast4: '1111', tracking: AccountTracking.manual),
      );
      expect((await personal.account(acc.id)).tracking, AccountTracking.manual);

      // Commit then undo a batch -> account is statement, and statement -> manual is allowed.
      final batchId = await imports.stage(
        accountId: acc.id,
        fileHash: 'h1',
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: sampleStatement(),
      );
      await imports.commit(batchId);
      await imports.undo(batchId);

      await personal.editAccount(
        id: acc.id,
        name: acc.name,
        openingDate: opening,
        openingBalance: const Money(10000),
        archived: false,
        importDetails: (numberLast4: '2222', tracking: AccountTracking.manual),
      );
      final read = await personal.account(acc.id);
      expect(read.tracking, AccountTracking.manual);
      expect(read.numberLast4, '2222');
    });

    test('editAccount refuses statement -> manual with staged or committed batch and rolls back all edits', () async {
      final acc = await personal.createAccount(
        name: 'Card',
        type: AccountType.bank,
        openingDate: opening,
        openingBalance: const Money(10000),
        numberLast4: '5555',
        tracking: AccountTracking.statement,
      );

      final stagedId = await imports.stage(
        accountId: acc.id,
        fileHash: 'h-staged',
        sourceName: 'apr.csv',
        statementType: StatementType.bank,
        statement: sampleStatement(),
      );

      final beforeStaged = await snapshotAccountsAndLogs();
      await expectLater(
        personal.editAccount(
          id: acc.id,
          name: 'Should Not Save',
          openingDate: LocalDate(2026, 3, 1),
          openingBalance: const Money(99999),
          archived: true,
          importDetails: (
            numberLast4: '9999',
            tracking: AccountTracking.manual,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'This account has imported statements; it stays statement-tracked.',
          ),
        ),
      );
      expect(await snapshotAccountsAndLogs(), beforeStaged);

      await imports.commit(stagedId);
      final beforeCommitted = await snapshotAccountsAndLogs();
      await expectLater(
        personal.editAccount(
          id: acc.id,
          name: 'Also Should Not Save',
          openingDate: opening,
          openingBalance: const Money(10000),
          archived: false,
          importDetails: (
            numberLast4: '8888',
            tracking: AccountTracking.manual,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'This account has imported statements; it stays statement-tracked.',
          ),
        ),
      );
      expect(await snapshotAccountsAndLogs(), beforeCommitted);
    });
  });

  group('AccountForm widget', () {
    late Directory directory;
    late AppDatabase db;
    late AppServices services;
    late ImportRepository imports;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('account-form-');
      db = AppDatabase(NativeDatabase.memory());
      final clock = FixedClock(DateTime.utc(2026, 4, 30, 12));
      final ids = SequentialIdGenerator(prefix: 'ui');
      final encrypted = EncryptedFileStore(
        directory: Directory('${directory.path}/receipts'),
        keyStore: InMemoryKeyStore(),
      );
      await encrypted.initialize();
      final personal = PersonalRepository(database: db, clock: clock, ids: ids);
      final categories = CategoryRepository(
        database: db,
        clock: clock,
        ids: ids,
      );
      imports = ImportRepository(db, clock: clock, ids: ids);
      services = AppServices(
        database: db,
        encryptedFiles: encrypted,
        personal: personal,
        categories: categories,
        clock: clock,
        platformFiles: AppFiles(),
        secrets: InMemorySecretStore(),
        attachments: AttachmentService(
          database: db,
          files: encrypted,
          clock: clock,
          ids: ids,
        ),
        settings: SettingsRepository(db),
        backups: BackupService(database: db, files: encrypted),
      );
    });

    tearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });

    testWidgets(
      'shows both inputs, saves them on create at phone size without overflow, and shows refusal on forbidden statement -> manual edit',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final overflowErrors = <FlutterErrorDetails>[];
        final originalOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          if (details.exceptionAsString().contains('RenderFlex overflowed')) {
            overflowErrors.add(details);
          } else {
            originalOnError?.call(details);
          }
        };
        addTearDown(() => FlutterError.onError = originalOnError);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<bool>(
                        builder: (_) => AccountForm(services: services),
                      ),
                    ),
                    child: const Text('Open create'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open create'));
        await tester.pumpAndSettle();

        expect(find.text('Last 4 digits (optional)'), findsOneWidget);
        expect(find.text('Balance comes from'), findsOneWidget);
        expect(find.text('Manual entries'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextFormField, 'Account name'),
          'HDFC Salary',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Last 4 digits (optional)'),
          '12a345',
        );
        final trackingDropdown = find.byType(
          DropdownButtonFormField<AccountTracking>,
        );
        await tester.ensureVisible(trackingDropdown);
        await tester.pumpAndSettle();
        await tester.tap(trackingDropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Imported statements').last);
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Save account'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save account'));
        await tester.pumpAndSettle();

        expect(overflowErrors, isEmpty);

        final created = (await services.personal.accounts()).single;
        expect(created.name, 'HDFC Salary');
        expect(created.numberLast4, '1234');
        expect(created.tracking, AccountTracking.statement);

        // Stage a batch so statement -> manual is refused.
        await imports.stage(
          accountId: created.id,
          fileHash: 'ui-staged-hash',
          sourceName: 'apr.csv',
          statementType: StatementType.bank,
          statement: ParsedStatement(
            parserId: 'test/v1',
            metadata: StatementMetadata(
              type: StatementType.bank,
              periodStart: LocalDate(2026, 4, 1),
              periodEnd: LocalDate(2026, 4, 30),
            ),
            rows: const [],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: AccountForm(
              key: ValueKey(created.id),
              services: services,
              account: created,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Imported statements'), findsOneWidget);
        await tester.ensureVisible(trackingDropdown);
        await tester.pumpAndSettle();
        await tester.tap(trackingDropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Manual entries').last);
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Save account'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save account'));
        await tester.pumpAndSettle();

        expect(
          find.text(
            'This account has imported statements; it stays statement-tracked.',
          ),
          findsOneWidget,
        );
        expect(
          (await services.personal.account(created.id)).tracking,
          AccountTracking.statement,
        );
        expect(overflowErrors, isEmpty);
      },
    );
  });
}
