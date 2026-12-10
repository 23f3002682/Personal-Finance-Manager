import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/personal/services/attachment_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late AppDatabase db;
  late Directory root;
  late Directory directory;
  late InMemoryKeyStore keys;
  late EncryptedFileStore files;
  late AttachmentService service;
  late PersonalRepository personal;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late String firstEntry;
  late String secondEntry;
  final receipt = Uint8List.fromList(
    utf8.encode('PRIVATE RECEIPT: groceries INR 1234.56, account 8675309'),
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    root = await Directory.systemTemp.createTemp('attachment-service-test-');
    addTearDown(() => root.delete(recursive: true));
    directory = Directory(p.join(root.path, 'receipts'));
    keys = InMemoryKeyStore();
    files = EncryptedFileStore(directory: directory, keyStore: keys);
    clock = FixedClock(DateTime.utc(2024, 3, 1, 12));
    ids = SequentialIdGenerator(prefix: 'attachment');
    service = AttachmentService(
      database: db,
      files: files,
      clock: clock,
      ids: ids,
    );
    personal = PersonalRepository(
      database: db,
      clock: clock,
      ids: SequentialIdGenerator(prefix: 'personal'),
    );
    final account = await personal.createAccount(
      name: 'Bank',
      type: AccountType.bank,
      openingDate: LocalDate(2024, 1, 1),
    );
    Future<String> addEntry(String narration) async =>
        (await personal.addManual(
          accountId: account.id,
          date: LocalDate(2024, 2, 29),
          amount: const Money(123456),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          narration: narration,
        )).id;
    firstEntry = await addEntry('Groceries');
    secondEntry = await addEntry('Another purchase');
  });

  Future<Attachment> attach({
    Uint8List? bytes,
    String? entry,
    String name = 'receipt.pdf',
    String mediaType = 'application/pdf',
  }) => service.attach(
    bytes: bytes ?? receipt,
    displayName: name,
    mediaType: mediaType,
    ledgerEntryId: entry ?? firstEntry,
  );

  File fileFor(String id) => File(p.join(directory.path, '$id.enc'));

  Future<String> databaseSnapshot() async {
    final snapshot = <String, Object?>{};
    for (final table in db.allTables) {
      final name = table.actualTableName;
      final order = switch (name) {
        'app_settings' => 'key',
        'schedule_changes' => 'schedule_id, effective_month',
        'prices' => 'instrument_id, date',
        'entry_tags' => '"entry_id", "tag_id"',
        'budget_templates' => '"category_id"',
        'budgets' => '"owner_id", "month", "category_id"',
        'networth_snapshots' => '"owner_id", "month"',
        _ => 'id',
      };
      snapshot[name] =
          (await db.customSelect('SELECT * FROM $name ORDER BY $order').get())
              .map((row) => row.data)
              .toList();
    }
    return jsonEncode(snapshot);
  }

  Future<void> expectCounts({
    required int attachments,
    required int links,
  }) async {
    expect(await db.select(db.attachments).get(), hasLength(attachments));
    expect(await db.select(db.attachmentLinks).get(), hasLength(links));
  }

  Matcher fileError(EncryptedFileStoreError code) =>
      isA<EncryptedFileStoreException>().having((e) => e.code, 'code', code);

  Future<void> rejectsUnchanged(
    Future<Object?> Function() action,
    Matcher error,
  ) async {
    final before = await databaseSnapshot();
    final beforeFiles = <String, String>{
      for (final file in await files.list())
        file.id: base64Encode(await fileFor(file.id).readAsBytes()),
    };
    await expectLater(action(), throwsA(error));
    expect(await databaseSnapshot(), before);
    expect({
      for (final file in await files.list())
        file.id: base64Encode(await fileFor(file.id).readAsBytes()),
    }, beforeFiles);
  }

  test('SHA256 dedupes copied bytes on the same target idempotently', () async {
    final first = await attach();
    final diskBefore = await fileFor(first.fileId).readAsBytes();
    clock.advance(const Duration(days: 1));
    final again = await attach(
      bytes: Uint8List.fromList(receipt),
      name: 'renamed.png',
      mediaType: 'image/png',
    );

    expect(first.sha256, crypto.sha256.convert(receipt).toString());
    expect(first.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(again, first);
    expect(again.displayName, 'receipt.pdf');
    expect(again.mediaType, 'application/pdf');
    expect(again.createdAt, DateTime.utc(2024, 3, 1, 12).toIso8601String());
    await expectCounts(attachments: 1, links: 1);
    expect(await service.forEntry(firstEntry), [first]);
    expect(await fileFor(first.fileId).readAsBytes(), diskBefore);
    expect((await service.storageUsage()).fileCount, 1);
  });

  test(
    'same bytes on different ledger targets share one encrypted file',
    () async {
      final first = await attach();
      final second = await attach(entry: secondEntry);

      expect(second, first);
      await expectCounts(attachments: 1, links: 2);
      expect(await service.forEntry(firstEntry), [first]);
      expect(await service.forEntry(secondEntry), [first]);
      expect(await service.forEntry('unknown-entry'), isEmpty);
      final links = await db.select(db.attachmentLinks).get();
      expect(
        links.map((link) => link.ledgerEntryId),
        unorderedEquals([firstEntry, secondEntry]),
      );
      expect((await service.storageUsage()).fileCount, 1);
    },
  );

  test(
    'different content with identical names creates distinct receipts',
    () async {
      final first = await attach();
      final different = Uint8List.fromList(receipt)..[0] ^= 1;
      final second = await attach(bytes: different);

      expect(second.id, isNot(first.id));
      expect(second.fileId, isNot(first.fileId));
      expect(second.sha256, crypto.sha256.convert(different).toString());
      expect(second.sha256, isNot(first.sha256));
      await expectCounts(attachments: 2, links: 2);
      expect(
        await service.forEntry(firstEntry),
        unorderedEquals([first, second]),
      );
      expect(await service.read(first.id), receipt);
      expect(await service.read(second.id), different);
    },
  );

  test(
    'concurrent attachments dedupe and preserve all distinct targets',
    () async {
      final results = await Future.wait([
        attach(),
        attach(),
        attach(entry: secondEntry),
      ]);
      expect(results.toSet(), hasLength(1));
      await expectCounts(attachments: 1, links: 2);
      expect((await service.storageUsage()).fileCount, 1);
    },
  );

  test('encrypted roundtrip survives service/store recreation and counts disk bytes', () async {
    final first = await attach();
    final binary = Uint8List.fromList(List.generate(256, (i) => i));
    final second = await attach(bytes: binary);
    final empty = await attach(bytes: Uint8List(0));
    await attach(entry: secondEntry);

    expect(first.sizeBytes, receipt.length);
    expect(second.sizeBytes, binary.length);
    expect(empty.sizeBytes, 0);
    expect(first.createdAt, clock.nowUtc().toIso8601String());
    final disk = await fileFor(first.fileId).readAsBytes();
    expect(
      disk,
      hasLength(receipt.length + EncryptedFileStore.envelopeOverheadBytes),
    );
    expect(disk.sublist(0, 5), [0x45, 0x46, 0x53, 0, 1]);
    expect(latin1.decode(disk), isNot(contains(latin1.decode(receipt))));
    final entries = await directory.list().toList();
    expect(
      entries.map((e) => p.basename(e.path)),
      unorderedEquals([
        '${first.fileId}.enc',
        '${second.fileId}.enc',
        '${empty.fileId}.enc',
      ]),
    );
    final usage = await service.storageUsage();
    expect(usage.fileCount, 3);
    expect(
      usage.encryptedBytes,
      receipt.length +
          binary.length +
          3 * EncryptedFileStore.envelopeOverheadBytes,
    );
    var diskBytes = 0;
    for (final entry in entries) {
      diskBytes += await File(entry.path).length();
    }
    expect(usage.encryptedBytes, diskBytes);

    final reopened = AttachmentService(
      database: db,
      files: EncryptedFileStore(directory: directory, keyStore: keys),
      clock: clock,
      ids: ids,
    );
    expect(await reopened.read(first.id), receipt);
    expect(await reopened.read(second.id), binary);
    expect(await reopened.read(empty.id), isEmpty);
    expect(await reopened.forEntry(firstEntry), hasLength(3));
    expect(
      (await reopened.storageUsage()).encryptedBytes,
      usage.encryptedBytes,
    );
  });

  test(
    'snapshots input bytes before queued work and returns independent reads',
    () async {
      final bytes = Uint8List.fromList(receipt);
      final pending = attach(bytes: bytes);
      bytes.fillRange(0, bytes.length, 0);
      final row = await pending;
      expect(row.sha256, crypto.sha256.convert(receipt).toString());
      final read = await service.read(row.id);
      expect(read, receipt);
      read.fillRange(0, read.length, 0);
      expect(await service.read(row.id), receipt);
    },
  );

  test(
    'nonexistent ledger FK rolls back metadata and cleans the new file',
    () async {
      final before = await databaseSnapshot();
      await expectLater(
        service.attach(
          bytes: receipt,
          displayName: 'receipt.pdf',
          mediaType: 'application/pdf',
          ledgerEntryId: 'missing-entry',
        ),
        throwsA(
          isA<SqliteException>().having((e) => e.resultCode, 'constraint', 19),
        ),
      );
      expect(await databaseSnapshot(), before);
      await expectCounts(attachments: 0, links: 0);
      expect(await directory.list().toList(), isEmpty);
      expect((await service.storageUsage()).encryptedBytes, 0);
      final valid = await attach();
      expect(
        await service.read(valid.id),
        receipt,
        reason: 'A failed transaction must not poison the service queue',
      );
    },
  );

  test(
    'failed new link to a deduped receipt never deletes its shared file',
    () async {
      final row = await attach();
      await rejectsUnchanged(
        () => attach(entry: 'missing-entry'),
        isA<SqliteException>(),
      );
      expect(await service.read(row.id), receipt);
      expect(await service.forEntry(firstEntry), [row]);
    },
  );

  test(
    'removing one link and collecting retains a receipt used by another entry',
    () async {
      final row = await attach();
      await attach(entry: secondEntry);
      final link = await (db.select(
        db.attachmentLinks,
      )..where((t) => t.ledgerEntryId.equals(firstEntry))).getSingle();
      await service.removeLink(link.id);
      await service.removeLink(link.id);
      await service.removeLink('missing-link');

      expect(await service.forEntry(firstEntry), isEmpty);
      expect(await service.forEntry(secondEntry), [row]);
      await expectCounts(attachments: 1, links: 1);
      expect(await service.collectOrphans(), 0);
      expect(await service.read(row.id), receipt);
      expect((await service.storageUsage()).fileCount, 1);
    },
  );

  test(
    'removing the last link defers file deletion until orphan collection',
    () async {
      final row = await attach();
      final link = await db.select(db.attachmentLinks).getSingle();
      await service.removeLink(link.id);
      await expectCounts(attachments: 1, links: 0);
      expect(await service.read(row.id), receipt);
      expect(await service.collectOrphans(), 1);
      await expectCounts(attachments: 0, links: 0);
      expect(await fileFor(row.fileId).exists(), isFalse);
      expect(await service.collectOrphans(), 0);
      expect((await service.storageUsage()).encryptedBytes, 0);
    },
  );

  test(
    'deleting a transaction cascades links and collects only unshared receipts',
    () async {
      final shared = await attach();
      await attach(entry: secondEntry);
      final exclusive = await attach(bytes: Uint8List.fromList([1, 2, 3]));
      await personal.deleteManual(firstEntry);

      expect(await service.forEntry(firstEntry), isEmpty);
      await expectCounts(attachments: 2, links: 1);
      expect(await fileFor(exclusive.fileId).exists(), isTrue);
      expect(await service.collectOrphans(), 1);
      expect(await fileFor(exclusive.fileId).exists(), isFalse);
      expect(await service.read(shared.id), receipt);
      expect(await service.forEntry(secondEntry), [shared]);

      await personal.deleteManual(secondEntry);
      await expectCounts(attachments: 1, links: 0);
      expect(await service.collectOrphans(), 1);
      await expectCounts(attachments: 0, links: 0);
      expect(await files.list(), isEmpty);
    },
  );

  test('orphan collection removes crash-leftover files without touching linked data', () async {
    final linked = await attach();
    final orphan = await files.store(Uint8List.fromList([9, 8, 7]));
    final before = await databaseSnapshot();
    expect(await service.collectOrphans(), 1);
    expect(await databaseSnapshot(), before);
    expect(await fileFor(orphan).exists(), isFalse);
    expect(await service.read(linked.id), receipt);
    expect(await service.collectOrphans(), 0);
  });

  test(
    'rejects oversized plaintext before any database, directory or key writes',
    () async {
      final before = await databaseSnapshot();
      await expectLater(
        attach(bytes: Uint8List(EncryptedFileStore.maxPlaintextBytes + 1)),
        throwsA(fileError(EncryptedFileStoreError.tooLarge)),
      );
      expect(await databaseSnapshot(), before);
      expect(await directory.exists(), isFalse);
      expect(await keys.read(KeyNames.attachments), isNull);
    },
  );

  for (final metadata in [
    (name: '', mediaType: 'application/pdf'),
    (name: ' \t\n ', mediaType: 'application/pdf'),
    (name: 'receipt.pdf', mediaType: ''),
    (name: 'receipt.pdf', mediaType: ' \t\n '),
    (name: '/private/receipts/   ', mediaType: 'application/pdf'),
    (name: 'C:\\private\\receipts\\', mediaType: 'application/pdf'),
  ]) {
    test(
      'rejects empty metadata ${jsonEncode(metadata.name)} / ${jsonEncode(metadata.mediaType)}',
      () async {
        final before = await databaseSnapshot();
        await expectLater(
          attach(name: metadata.name, mediaType: metadata.mediaType),
          throwsArgumentError,
        );
        expect(await databaseSnapshot(), before);
        expect(await directory.exists(), isFalse);
        expect(await keys.read(KeyNames.attachments), isNull);
      },
    );
  }

  for (final name in [
    '/private/user/receipts/  receipt.pdf  ',
    'C:\\Users\\Private\\receipts\\  receipt.pdf  ',
    '../../private/receipt.pdf',
    'folder\\mixed/path/receipt.pdf',
  ]) {
    test(
      'sanitizes platform path ${jsonEncode(name)} in metadata only',
      () async {
        final row = await attach(name: name, mediaType: '  application/pdf \t');
        expect(row.displayName, 'receipt.pdf');
        expect(row.mediaType, 'application/pdf');
        expect(row.fileId, matches(RegExp(r'^[0-9a-f]{32}$')));
        final stored = await db.select(db.attachments).getSingle();
        expect(stored, row);
        expect(await directory.list().map((e) => p.basename(e.path)).toList(), [
          '${row.fileId}.enc',
        ]);
        expect(await service.read(row.id), receipt);
      },
    );
  }

  for (final field in ['nonce', 'ciphertext', 'tag']) {
    test(
      'rejects tampered $field on read and dedupe without changing links/files',
      () async {
        final row = await attach();
        final disk = await fileFor(row.fileId).readAsBytes();
        final offset = switch (field) {
          'nonce' => 5,
          'ciphertext' => 17,
          _ => disk.length - 1,
        };
        disk[offset] ^= 1;
        await fileFor(row.fileId).writeAsBytes(disk, flush: true);
        await rejectsUnchanged(
          () => service.read(row.id),
          fileError(EncryptedFileStoreError.authenticationFailed),
        );
        await rejectsUnchanged(
          () => attach(entry: secondEntry),
          fileError(EncryptedFileStoreError.authenticationFailed),
        );
        await expectCounts(attachments: 1, links: 1);
      },
    );
  }

  test('wrong encryption key fails closed on reads and dedupe', () async {
    final row = await attach();
    await keys.delete(KeyNames.attachments);
    await keys.create(KeyNames.attachments);
    await rejectsUnchanged(
      () => service.read(row.id),
      fileError(EncryptedFileStoreError.authenticationFailed),
    );
    await rejectsUnchanged(
      () => attach(entry: secondEntry),
      fileError(EncryptedFileStoreError.authenticationFailed),
    );
  });

  test(
    'a missing deduped file is not linked to a new target or silently replaced',
    () async {
      final row = await attach();
      await files.delete(row.fileId);
      await rejectsUnchanged(
        () => attach(entry: secondEntry),
        fileError(EncryptedFileStoreError.notFound),
      );
      await expectCounts(attachments: 1, links: 1);
    },
  );

  for (final field in ['sha256', 'sizeBytes']) {
    test(
      'read rejects authenticated content with mismatched $field metadata',
      () async {
        final row = await attach();
        await (db.update(
          db.attachments,
        )..where((t) => t.id.equals(row.id))).write(
          field == 'sha256'
              ? AttachmentsCompanion(sha256: Value('0' * 64))
              : AttachmentsCompanion(sizeBytes: Value(row.sizeBytes + 1)),
        );
        await rejectsUnchanged(() => service.read(row.id), isA<StateError>());
      },
    );
  }

  test(
    'dedupe rejects an authenticated but wrong file before adding a link',
    () async {
      final row = await attach();
      final wrongFile = await files.store(Uint8List.fromList([1, 2, 3]));
      await (db.update(db.attachments)..where((t) => t.id.equals(row.id)))
          .write(AttachmentsCompanion(fileId: Value(wrongFile)));
      await expectLater(service.read(row.id), throwsStateError);
      await rejectsUnchanged(
        () => attach(entry: secondEntry),
        isA<StateError>(),
      );
    },
  );
}
