import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/device_files.dart';
import 'package:expense_manager/app/expense_app.dart';
import 'package:expense_manager/app/incoming_files.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Each `take()` returns a future the test completes when it chooses.
final class _ManualIncoming implements IncomingFiles {
  final takes = <Completer<IncomingFile?>>[];
  final _arrivals = StreamController<void>.broadcast();

  void arrive() => _arrivals.add(null);

  @override
  Stream<void> get arrivals => _arrivals.stream;

  @override
  Future<IncomingFile?> take() {
    final completer = Completer<IncomingFile?>();
    takes.add(completer);
    return completer.future;
  }
}

IncomingFile _file(String name) => IncomingFile(
  bytes: Uint8List.fromList(const [0x41]),
  name: name,
  mimeType: 'text/csv',
);

void main() {
  late Directory directory;
  late AppDatabase database;
  late AppServices services;
  late _ManualIncoming incoming;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('incoming-race-');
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
    await personal.createAccount(
      name: 'My bank',
      type: AccountType.bank,
      openingDate: LocalDate(2026, 1, 1),
      openingBalance: const Money(100000),
    );
    services = AppServices(
      database: database,
      encryptedFiles: encrypted,
      personal: personal,
      categories: categories,
      clock: clock,
      platformFiles: AppFiles(),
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
    incoming = _ManualIncoming();
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  /// Pumps the shell; its startup read is `takes[0]`, left pending.
  Future<ProviderContainer> pumpShell(WidgetTester tester) async {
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
    expect(incoming.takes, hasLength(1));
    return ProviderScope.containerOf(tester.element(find.byType(ExpenseApp)));
  }

  testWidgets('a late older read does not replace the newer file', (
    tester,
  ) async {
    final container = await pumpShell(tester);

    incoming.arrive(); // a newer read starts while the first is pending
    await tester.pump();
    expect(incoming.takes, hasLength(2));

    incoming.takes[1].complete(_file('newer.csv'));
    await tester.pumpAndSettle();
    expect(container.read(receivedFileProvider)!.name, 'newer.csv');

    incoming.takes[0].complete(_file('older.csv'));
    await tester.pumpAndSettle();
    expect(container.read(receivedFileProvider)!.name, 'newer.csv');
  });

  testWidgets('a superseded read error shows no message', (tester) async {
    final container = await pumpShell(tester);

    incoming.arrive();
    await tester.pump();
    incoming.takes[1].complete(_file('newer.csv'));
    await tester.pumpAndSettle();

    incoming.takes[0].completeError(
      const IncomingFileException(IncomingFileError.unreadable),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
    expect(container.read(receivedFileProvider)!.name, 'newer.csv');
  });

  testWidgets('the newest read still reports its own error', (tester) async {
    await pumpShell(tester);

    incoming.takes[0].completeError(
      const IncomingFileException(IncomingFileError.tooLarge),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('This file is larger than 30 MB.'), findsOneWidget);
  });
}
