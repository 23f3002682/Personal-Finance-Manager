import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/expense_app.dart';
import 'package:expense_manager/app/import_screen.dart';
import 'package:expense_manager/app/incoming_files.dart';
import 'package:expense_manager/app/investments/investments_providers.dart';
import 'package:expense_manager/app/ledger_forms.dart';
import 'package:expense_manager/app/settings_screen.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/income/data/income_source_repository.dart';
import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Files extends AppFiles {
  PickedDocument? receipt;
  PickedDocument? backup;
  Uint8List? saved;
  @override
  Future<PickedDocument?> pickReceipt({bool camera = false}) async => receipt;
  @override
  Future<PickedDocument?> pickBackup() async => backup;
  @override
  Future<bool> saveBackup(Uint8List bytes) async {
    saved = bytes;
    return true;
  }
}

final class _FakeIncoming implements IncomingFiles {
  /// Each entry is the next `take()` result: a file, null, or an exception.
  final pending = <Object?>[];
  final _arrivals = StreamController<void>.broadcast();
  int takes = 0;

  void arrive(Object? next) {
    pending.add(next);
    _arrivals.add(null);
  }

  @override
  Stream<void> get arrivals => _arrivals.stream;

  @override
  Future<IncomingFile?> take() async {
    takes++;
    if (pending.isEmpty) return null;
    final next = pending.removeAt(0);
    if (next is IncomingFileException) throw next;
    return next as IncomingFile?;
  }
}

IncomingFile _csv(String name) => IncomingFile(
  bytes: Uint8List.fromList(
    utf8.encode(
      'Date,Narration,Debit,Credit,Balance\n'
      '10/10/2026,SUPERMARKET,200.00,,800.00\n',
    ),
  ),
  name: name,
  mimeType: 'text/csv',
);

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late _Files files;
  late Account bank;
  final date = LocalDate(2026, 10, 30);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expense-ui-');
    database = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(DateTime.utc(2026, 10, 30));
    final ids = SequentialIdGenerator();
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
      name: 'My bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 1, 1),
      openingBalance: const Money(100000),
    );
    files = _Files();
    services = AppServices(
      database: database,
      encryptedFiles: encrypted,
      personal: personal,
      categories: categories,
      clock: clock,
      platformFiles: files,
      secrets: InMemorySecretStore(),
      attachments: AttachmentService(
        database: database,
        files: encrypted,
        clock: clock,
        ids: ids,
      ),
      settings: SettingsRepository(database),
      backups: BackupService(database: database, files: encrypted),
    );
  });
  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, [Widget? home]) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          servicesProvider.overrideWith((ref) async => services),
          incomingFilesProvider.overrideWithValue(const NoIncomingFiles()),
          investmentPriceFeedsProvider.overrideWithValue((clock) => const []),
        ],
        child: home == null ? const ExpenseApp() : MaterialApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<OverviewSnapshot> snapshot() async => OverviewSnapshot(
    await services.personal.accounts(),
    await services.categories.categories(),
    await services.personal.transactions(),
  );
  Future<LedgerTransaction> expense({
    String note = 'Lunch',
    int paise = 5000,
  }) => services.personal.addManual(
    accountId: bank.id,
    date: date,
    amount: Money(paise),
    direction: EntryDirection.debit,
    kind: TransactionKind.expense,
    categoryId: 'food',
    narration: note,
  );
  Future<void> drainIo(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// Scrolls the Overview list the way a user would until [target] shows.
  Future<void> scrollTo(
    WidgetTester tester,
    Finder target, {
    double delta = 200,
  }) async {
    final list = find
        .descendant(
          of: find.byType(OverviewScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(target, delta, scrollable: list);
    await tester.pumpAndSettle();
  }

  testWidgets('shell shows five destinations and import tab', (tester) async {
    await pump(tester);
    expect(find.byType(NavigationDestination), findsNWidgets(5));
    await scrollTo(tester, find.text('My bank'));
    expect(find.text('My bank'), findsOneWidget);
    await tap(tester, find.text('Import').last);
    expect(find.byType(ImportScreen), findsOneWidget);
    expect(find.text('Pick statement (PDF, CSV, XLSX)'), findsOneWidget);
    expect(find.text('Add transaction'), findsNothing);
  });

  group('incoming files', () {
    late _FakeIncoming incoming;
    setUp(() => incoming = _FakeIncoming());

    Future<void> pumpShell(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            servicesProvider.overrideWith((ref) async => services),
            incomingFilesProvider.overrideWithValue(incoming),
          ],
          child: const ExpenseApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    String title(WidgetTester tester) =>
        (tester.widget<AppBar>(find.byType(AppBar)).title! as Text).data!;

    testWidgets(
      'a file pending at startup opens Import with the Received card',
      (tester) async {
        incoming.pending.add(_csv('opened-with.csv'));
        await pumpShell(tester);
        expect(title(tester), 'Import');
        expect(find.byType(ImportScreen), findsOneWidget);
        expect(find.text('Received: opened-with.csv'), findsOneWidget);

        await tap(tester, find.text('Continue'));
        expect(find.text('Map statement columns'), findsOneWidget);
        await tap(tester, find.text('Cancel'));
        expect(find.text('Received: opened-with.csv'), findsNothing);
      },
    );

    testWidgets('Dismiss drops the file and does not take again by itself', (
      tester,
    ) async {
      incoming.pending.add(_csv('dismiss-me.csv'));
      await pumpShell(tester);
      expect(incoming.takes, 1);
      await tap(tester, find.text('Dismiss'));
      expect(find.textContaining('dismiss-me.csv'), findsNothing);

      await tap(tester, find.text('Overview').last);
      await tap(tester, find.text('Import').last);
      expect(find.textContaining('dismiss-me.csv'), findsNothing);
      expect(incoming.takes, 1);
    });

    testWidgets('an arrival switches to Import; a second one replaces it', (
      tester,
    ) async {
      await pumpShell(tester);
      expect(title(tester), 'Overview');
      await tap(tester, find.text('Transactions').last);
      expect(title(tester), 'Transactions');

      incoming.arrive(_csv('first.csv'));
      await tester.pumpAndSettle();
      expect(title(tester), 'Import');
      expect(find.text('Received: first.csv'), findsOneWidget);

      incoming.arrive(_csv('second.csv'));
      await tester.pumpAndSettle();
      expect(find.text('Received: second.csv'), findsOneWidget);
      expect(find.textContaining('first.csv'), findsNothing);
      expect(incoming.takes, 3);
    });

    testWidgets('read errors show their message and change nothing else', (
      tester,
    ) async {
      incoming.pending.add(
        const IncomingFileException(IncomingFileError.tooLarge),
      );
      await pumpShell(tester);
      expect(find.text('This file is larger than 30 MB.'), findsOneWidget);
      expect(title(tester), 'Overview');
      // Let the first snack bar time out so the next one is shown.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      incoming.arrive(
        const IncomingFileException(IncomingFileError.unreadable),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          "The file could not be read. Open it from the app with 'Pick file' instead.",
        ),
        findsOneWidget,
      );
      expect(title(tester), 'Overview');
      expect(find.textContaining('Received:'), findsNothing);
    });
  });

  testWidgets(
    'account form validates and saves, then supports edit and archive',
    (tester) async {
      await pump(tester);
      await tap(tester, find.byTooltip('Accounts'));
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Save account'));
      expect(find.text('Enter a name'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Account name'),
        'Travel cash',
      );
      await tap(tester, find.text('Save account'));
      expect(
        (await services.personal.accounts()).any(
          (a) => a.name == 'Travel cash',
        ),
        isTrue,
      );
      await tap(tester, find.text('Travel cash'));
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Account name'),
        'Trip cash',
      );
      await tap(tester, find.byType(Switch));
      await tap(tester, find.text('Save account'));
      final account = (await services.personal.accounts()).singleWhere(
        (a) => a.name == 'Trip cash',
      );
      expect(account.archived, isTrue);
    },
  );

  testWidgets(
    'manual entry validates precision and dates and refreshes overview',
    (tester) async {
      await pump(tester);
      await tap(tester, find.text('Add transaction'));
      await tap(tester, find.text('Save transaction'));
      expect(find.textContaining('Enter a positive amount'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount (INR)'),
        '50.999',
      );
      await tap(tester, find.text('Save transaction'));
      expect(await services.personal.transactions(), isEmpty);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount (INR)'),
        '50.25',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Date (YYYY-MM-DD)'),
        '2026-02-30',
      );
      await tap(tester, find.text('Save transaction'));
      expect(find.text('Enter a valid date'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Date (YYYY-MM-DD)'),
        date.toIso(),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Note / payee'),
        'Tea and lunch',
      );
      await tap(tester, find.text('Save transaction'));
      expect(
        (await services.personal.transactions()).single.amount.paise,
        5025,
      );
      expect(find.text('₹50.25'), findsWidgets);
    },
  );

  testWidgets('transfer form requires a target and writes a balanced pair', (
    tester,
  ) async {
    await services.personal.createAccount(
      name: 'Cash',
      type: AccountType.cash,
      openingDate: date,
    );
    await pump(
      tester,
      TransactionForm(services: services, snapshot: await snapshot()),
    );
    await tap(tester, find.text('Expense'));
    await tap(tester, find.text('Transfer').last);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Amount (INR)'),
      '100',
    );
    await tap(tester, find.text('Save transaction'));
    expect(find.text('Choose a different destination account'), findsOneWidget);
    expect(await services.personal.transactions(), isEmpty);
    await tap(
      tester,
      find.widgetWithText(DropdownButtonFormField<String>, 'To account'),
    );
    // The default first account is Cash; the other available destination is My bank.
    await tap(tester, find.text('My bank').last);
    await tap(tester, find.text('Save transaction'));
    final rows = await services.personal.transactions();
    expect(rows.length, 2);
    expect(rows.map((r) => r.linkGroupId).toSet().length, 1);
    expect(rows.map((r) => r.direction).toSet(), EntryDirection.values.toSet());
  });

  testWidgets('transactions search and details allow edit and delete', (
    tester,
  ) async {
    await expense();
    await expense(note: 'Bus fare', paise: 2000);
    await pump(tester);
    await tap(tester, find.text('Transactions').last);
    await tester.enterText(
      find.widgetWithText(TextField, 'Search note / payee'),
      'Lunch',
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Lunch'), findsOneWidget);
    expect(find.text('Bus fare'), findsNothing);
    await tap(tester, find.widgetWithText(ListTile, 'Lunch'));
    await tap(tester, find.byTooltip('Edit transaction'));
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Amount (INR)'),
      '60',
    );
    await tap(tester, find.text('Save transaction'));
    expect(
      (await services.personal.transactions(search: 'Lunch'))
          .single
          .amount
          .paise,
      6000,
    );
    await tap(tester, find.widgetWithText(ListTile, 'Lunch'));
    await tap(tester, find.byTooltip('Delete transaction'));
    await tap(tester, find.text('Confirm'));
    expect(await services.personal.transactions(search: 'Lunch'), isEmpty);
  });

  testWidgets('categories screen adds and edits a category', (tester) async {
    await pump(tester);
    await tap(tester, find.byTooltip('Categories'));
    await tap(tester, find.text('Add category'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Category name'),
      'Pets',
    );
    await tap(tester, find.text('Save category'));
    final category = (await services.categories.categories()).singleWhere(
      (c) => c.name == 'Pets',
    );
    expect(category.archived, isFalse);
    await tester.scrollUntilVisible(find.text('Pets'), 200);
    await tap(tester, find.text('Pets'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Category name'),
      'Pet care',
    );
    await tap(tester, find.text('Save category'));
    expect(
      (await services.categories.categories()).any(
        (c) => c.id == category.id && c.name == 'Pet care',
      ),
      isTrue,
    );
  });

  testWidgets('overview toggles cash and purchases and flags uncertain data', (
    tester,
  ) async {
    final card = await services.personal.createAccount(
      name: 'Credit card',
      type: AccountType.creditCard,
      openingDate: date,
    );
    await services.personal.addManual(
      accountId: card.id,
      date: date,
      amount: const Money(9000),
      direction: EntryDirection.debit,
      kind: TransactionKind.expense,
    );
    await services.personal.addManual(
      accountId: bank.id,
      date: date,
      amount: const Money(200),
      direction: EntryDirection.debit,
      kind: TransactionKind.unclassified,
    );
    await pump(tester);
    await scrollTo(
      tester,
      find.descendant(
        of: find.byKey(const Key('overview-spending-total')),
        matching: find.text('₹0.00'),
      ),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('overview-spending-total')),
        matching: find.text('₹0.00'),
      ),
      findsOneWidget,
    );
    await scrollTo(
      tester,
      find.textContaining('1 entries need classification'),
    );
    expect(
      find.textContaining('1 entries need classification'),
      findsOneWidget,
    );
    await scrollTo(tester, find.text('Purchases'), delta: -200);
    await tap(tester, find.text('Purchases'));
    expect(find.text('₹90.00'), findsWidgets);
    await tester.drag(find.byType(ListView).first, const Offset(0, 600));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Previous month'));
    expect(find.text('2026-09'), findsOneWidget);
  });

  testWidgets('settings stores reporting year and displays encrypted storage', (
    tester,
  ) async {
    await pump(tester, SettingsScreen(services: services));
    await drainIo(tester);
    expect(find.textContaining('0 files'), findsOneWidget);
    await tap(tester, find.text('April'));
    // The open menu is positioned on April, so January is not built until the
    // menu (the last Scrollable) is scrolled up.
    await tester.scrollUntilVisible(
      find.text('January'),
      -100,
      scrollable: find.byType(Scrollable).last,
    );
    await tap(tester, find.text('January').last);
    expect(await services.settings.financialYearStartMonth(), 1);
    await tap(tester, find.text('January'));
    await tap(tester, find.text('April').last);
    expect(await services.settings.financialYearStartMonth(), 4);
    expect(
      (await services.personal.accounts()).single.openingBalance.paise,
      100000,
    );
  });

  testWidgets(
    'backup passphrase form rejects short or mismatched confirmation',
    (tester) async {
      await pump(tester, SettingsScreen(services: services));
      await drainIo(tester);
      await tap(tester, find.text('Export encrypted backup'));
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Passphrase'),
        'short',
      );
      await tap(tester, find.text('Continue'));
      expect(find.text('Use at least 12 characters'), findsOneWidget);
      expect(files.saved, isNull);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Passphrase'),
        'long enough passphrase',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Confirm passphrase'),
        'different',
      );
      await tap(tester, find.text('Continue'));
      expect(find.text('Passphrases must match exactly'), findsOneWidget);
    },
  );

  testWidgets('backup export and confirmed restore use encrypted local data', (
    tester,
  ) async {
    await expense();
    await pump(tester, SettingsScreen(services: services));
    await drainIo(tester);
    Future<void> realTap(String label) async {
      final finder = find.text(label);
      await tester.ensureVisible(finder);
      await tester.runAsync(() => tester.tap(finder));
      await tester.pumpAndSettle();
    }

    Future<void> waitFor(bool Function() condition) async {
      bool busy() => tester
          .widget<AbsorbPointer>(
            find
                .descendant(
                  of: find.byType(SettingsScreen),
                  matching: find.byType(AbsorbPointer),
                )
                .first,
          )
          .absorbing;
      for (var i = 0; i < 60 && (!condition() || busy()); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(condition(), isTrue);
      expect(busy(), isFalse);
      await tester.pumpAndSettle();
    }

    await realTap('Export encrypted backup');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Passphrase'),
      'a unique test passphrase',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Confirm passphrase'),
      'a unique test passphrase',
    );
    // Do not settle the progress animation until crypto/file futures complete.
    await tester.runAsync(() => tester.tap(find.text('Continue')));
    await waitFor(() => files.saved != null);
    expect(latin1.decode(files.saved!), isNot(contains('Lunch')));
    await expense(note: 'After export');
    files.backup = PickedDocument(
      name: 'test.embk',
      bytes: files.saved!,
      mediaType: 'application/octet-stream',
    );
    await realTap('Restore encrypted backup');
    await realTap('Confirm');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Passphrase'),
      'a unique test passphrase',
    );
    await tester.runAsync(() => tester.tap(find.text('Continue')));
    await waitFor(
      () => find.text('Backup restored successfully.').evaluate().isNotEmpty,
    );
    expect((await services.personal.transactions()).single.narration, 'Lunch');
  });

  testWidgets('startup failure is safe and retry can recover', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          servicesProvider.overrideWith((ref) async {
            if (attempts++ == 0) {
              throw StateError('synthetic unavailable device storage');
            }
            return services;
          }),
          incomingFilesProvider.overrideWithValue(const NoIncomingFiles()),
          investmentPriceFeedsProvider.overrideWithValue((clock) => const []),
        ],
        child: const ExpenseApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('No data or keys were reset'), findsOneWidget);
    expect(find.textContaining('synthetic unavailable'), findsNothing);
    await tap(tester, find.text('Retry'));
    await scrollTo(tester, find.text('My bank'));
    expect(find.text('My bank'), findsOneWidget);
  });

  testWidgets(
    'receipt selection is stored encrypted and removable through detail',
    (tester) async {
      final entry = await expense();
      files.receipt = PickedDocument(
        name: 'invoice.jpg',
        mediaType: 'image/jpeg',
        bytes: Uint8List.fromList(utf8.encode('invented invoice fixture')),
      );
      await pump(
        tester,
        TransactionDetail(
          services: services,
          snapshot: await snapshot(),
          entry: entry,
        ),
      );
      await drainIo(tester);
      await tester.runAsync(() async {
        await tester.tap(find.text('Attach receipt'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await drainIo(tester);
      expect(find.text('invoice.jpg'), findsOneWidget);
      final attachment = (await services.attachments.forEntry(entry.id)).single;
      expect(
        await tester.runAsync(() => services.attachments.read(attachment.id)),
        files.receipt!.bytes,
      );
      await tap(tester, find.byTooltip('Remove receipt'));
      await tap(tester, find.text('Confirm'));
      await drainIo(tester);
      expect(await services.attachments.forEntry(entry.id), isEmpty);
    },
  );

  testWidgets(
    'D-2: editing the date of a manual income entry keeps its income_source_id',
    (tester) async {
      final source = await IncomeSourceRepository(
        database,
        ids: const UuidGenerator(),
      ).create(name: 'Employer Salary', type: IncomeSourceType.salary);
      final incomeEntry = await services.personal.addManual(
        accountId: bank.id,
        date: date,
        amount: const Money(500000),
        direction: EntryDirection.credit,
        kind: TransactionKind.income,
        categoryId: 'salary',
        narration: 'October salary',
        incomeSourceId: source.id,
      );

      await pump(
        tester,
        TransactionForm(
          services: services,
          snapshot: await snapshot(),
          entry: incomeEntry,
        ),
      );

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Date (YYYY-MM-DD)'),
        '2026-10-29',
      );
      await tap(tester, find.text('Save transaction'));

      final updated = await services.personal.entry(incomeEntry.id);
      expect(updated.date, LocalDate(2026, 10, 29));
      expect(updated.incomeSourceId, source.id);
    },
  );
}
