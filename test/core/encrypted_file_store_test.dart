import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Directory directory;
  late _RecordingKeyStore keys;
  late EncryptedFileStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('encrypted-file-store-test-');
    directory = Directory(p.join(root.path, 'attachments'));
    keys = _RecordingKeyStore();
    store = EncryptedFileStore(directory: directory, keyStore: keys);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  File fileFor(String id) => File(p.join(directory.path, '$id.enc'));

  test('round-trips binary and empty files across store restart', () async {
    final bytes = Uint8List.fromList(List.generate(256, (i) => i));
    final id = await store.store(bytes);
    final emptyId = await store.store(Uint8List(0));
    expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(id, isNot(emptyId));
    expect(await store.read(id), bytes);
    expect(await store.read(emptyId), isEmpty);

    final reopened = EncryptedFileStore(directory: directory, keyStore: keys);
    await reopened.initialize();
    expect(await reopened.read(id), bytes);
    expect(await reopened.read(emptyId), isEmpty);
    expect(keys.createCalls, 1);
    expect(keys.createdNames, [KeyNames.attachments]);
    expect(await keys.read(KeyNames.attachments), hasLength(32));
    expect(await keys.read(KeyNames.database), isNull);
  });

  test(
    'takes a snapshot before queuing and returns independent bytes',
    () async {
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final pending = store.store(bytes);
      bytes.fillRange(0, bytes.length, 99);
      final id = await pending;
      final read = await store.read(id);
      expect(read, [1, 2, 3, 4]);
      read[0] = 99;
      expect(await store.read(id), [1, 2, 3, 4]);
    },
  );

  test(
    'disk contains only a versioned AES-GCM envelope, not plaintext',
    () async {
      final plaintext = Uint8List.fromList(
        utf8.encode(
          'PRIVATE RECEIPT: merchant account 8675309, total INR 1234.56',
        ),
      );
      final id = await store.store(plaintext);
      final disk = await fileFor(id).readAsBytes();
      expect(disk, hasLength(plaintext.length + 33));
      expect(disk.sublist(0, 5), [0x45, 0x46, 0x53, 0, 1]);
      expect(_containsBytes(disk, plaintext), isFalse);
      expect(
        await directory.list().map((entry) => p.basename(entry.path)).toList(),
        ['$id.enc'],
      );

      // Independent cryptography decode verifies the documented interoperable
      // envelope layout, key choice, and binding of header + immutable ID.
      final decoded = await AesGcm.with256bits().decrypt(
        SecretBox(
          disk.sublist(17, disk.length - 16),
          nonce: disk.sublist(5, 17),
          mac: Mac(disk.sublist(disk.length - 16)),
        ),
        secretKey: SecretKey((await keys.read(KeyNames.attachments))!),
        aad: [...disk.sublist(0, 5), ...ascii.encode(id)],
      );
      expect(decoded, plaintext);
    },
  );

  test('each write has a fresh random nonce and new immutable ID', () async {
    final plaintext = Uint8List.fromList(utf8.encode('same content'));
    final ids = <String>[];
    final nonces = <String>{};
    for (var i = 0; i < 12; i++) {
      final id = await store.store(plaintext);
      ids.add(id);
      nonces.add(
        base64Encode((await fileFor(id).readAsBytes()).sublist(5, 17)),
      );
    }
    expect(ids.toSet(), hasLength(12));
    expect(nonces, hasLength(12));
    for (final id in ids) {
      expect(await store.read(id), plaintext);
    }
  });

  for (final field in ['nonce', 'ciphertext', 'tag']) {
    test('detects tampered $field and leaves stored data untouched', () async {
      final id = await store.store(Uint8List.fromList(utf8.encode('receipt')));
      final disk = await fileFor(id).readAsBytes();
      final offset = switch (field) {
        'nonce' => 5,
        'ciphertext' => 17,
        _ => disk.length - 1,
      };
      disk[offset] ^= 0x01;
      await fileFor(id).writeAsBytes(disk);
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.authenticationFailed),
      );
      expect(await fileFor(id).readAsBytes(), disk);
      expect(keys.createCalls, 1);
    });
  }

  test('renaming or swapping valid envelopes fails authentication', () async {
    final a = await store.store(Uint8List.fromList([1, 2, 3]));
    final b = await store.store(Uint8List.fromList([4, 5, 6]));
    final aBytes = await fileFor(a).readAsBytes();
    final bBytes = await fileFor(b).readAsBytes();
    await fileFor(a).writeAsBytes(bBytes);
    await fileFor(b).writeAsBytes(aBytes);
    await expectLater(
      store.read(a),
      _failsWith(EncryptedFileStoreError.authenticationFailed),
    );
    await expectLater(
      store.read(b),
      _failsWith(EncryptedFileStoreError.authenticationFailed),
    );
  });

  test(
    'a different 256-bit key fails authentication without replacement',
    () async {
      final id = await store.store(Uint8List.fromList([1, 2, 3]));
      final wrongKeys = _RecordingKeyStore();
      final wrongKey = await wrongKeys.create(KeyNames.attachments);
      final reopened = EncryptedFileStore(
        directory: directory,
        keyStore: wrongKeys,
      );
      await expectLater(
        reopened.read(id),
        _failsWith(EncryptedFileStoreError.authenticationFailed),
      );
      expect(await wrongKeys.read(KeyNames.attachments), wrongKey);
      expect(wrongKeys.createCalls, 1);
      expect(await store.read(id), [1, 2, 3]);
    },
  );

  test(
    'missing key fails closed on every operation, including live store',
    () async {
      final id = await store.store(Uint8List.fromList([1, 2, 3]));
      final original = await fileFor(id).readAsBytes();
      await keys.delete(KeyNames.attachments);
      final reopened = EncryptedFileStore(directory: directory, keyStore: keys);
      for (final target in [store, reopened]) {
        final actions = <Future<Object?> Function()>[
          target.initialize,
          () => target.store(Uint8List.fromList([4])),
          () => target.read(id),
          () => target.delete(id),
          target.list,
          target.storageUsage,
        ];
        for (final action in actions) {
          await expectLater(
            action(),
            _failsWith(EncryptedFileStoreError.missingKey),
          );
        }
      }
      expect(keys.createCalls, 1);
      expect(await keys.read(KeyNames.attachments), isNull);
      expect(await fileFor(id).readAsBytes(), original);
    },
  );

  test(
    'any existing directory content prevents missing-key recreation',
    () async {
      await directory.create();
      final leftover = await directory.createTemp('.pending-');
      await File(p.join(leftover.path, 'payload')).writeAsBytes([1, 2, 3]);
      await expectLater(
        store.initialize(),
        _failsWith(EncryptedFileStoreError.missingKey),
      );
      expect(keys.createCalls, 0);
      await leftover.delete(recursive: true);
      await File(p.join(directory.path, 'unrecognized')).writeAsBytes([1]);
      await expectLater(
        store.initialize(),
        _failsWith(EncryptedFileStoreError.missingKey),
      );
      expect(keys.createCalls, 0);
    },
  );

  test('invalid-length existing keys fail without alteration', () async {
    final key = await keys.create(KeyNames.attachments, length: 16);
    await expectLater(
      store.store(Uint8List.fromList([1])),
      _failsWith(EncryptedFileStoreError.invalidKey),
    );
    expect(await keys.read(KeyNames.attachments), key);
    expect(keys.createCalls, 1);
    expect(await directory.list().toList(), isEmpty);
  });

  test('inclusive 10 MiB cap round-trips the largest permitted file', () async {
    final plaintext = Uint8List(EncryptedFileStore.maxPlaintextBytes);
    plaintext[0] = 12;
    plaintext[plaintext.length - 1] = 34;
    final id = await store.store(plaintext);
    expect(await store.read(id), plaintext);
    expect(
      await fileFor(id).length(),
      EncryptedFileStore.maxPlaintextBytes +
          EncryptedFileStore.envelopeOverheadBytes,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('oversized input fails before creating a directory or a key', () async {
    await expectLater(
      store.store(Uint8List(EncryptedFileStore.maxPlaintextBytes + 1)),
      _failsWith(EncryptedFileStoreError.tooLarge),
    );
    expect(await directory.exists(), isFalse);
    expect(keys.createCalls, 0);
  });

  test(
    'oversized on-disk input is rejected before reading its contents',
    () async {
      final id = await store.store(Uint8List.fromList([1]));
      final handle = await fileFor(id).open(mode: FileMode.write);
      try {
        await handle.truncate(
          EncryptedFileStore.maxPlaintextBytes +
              EncryptedFileStore.envelopeOverheadBytes +
              1,
        );
      } finally {
        await handle.close();
      }
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.tooLarge),
      );
    },
  );

  test('rejects every truncated fixed-header/tag length', () async {
    final id = await store.store(Uint8List.fromList([1, 2, 3]));
    final original = await fileFor(id).readAsBytes();
    for (
      var length = 0;
      length < EncryptedFileStore.envelopeOverheadBytes;
      length++
    ) {
      await fileFor(id).writeAsBytes(original.sublist(0, length));
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.invalidEnvelope),
        reason: 'length $length',
      );
    }
  });

  test('truncated ciphertext or appended bytes fail authentication', () async {
    final id = await store.store(Uint8List.fromList([1, 2, 3, 4]));
    final original = await fileFor(id).readAsBytes();
    for (final bytes in [
      original.sublist(0, original.length - 1),
      [...original, 0],
    ]) {
      await fileFor(id).writeAsBytes(bytes);
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.authenticationFailed),
      );
    }
  });

  test('corrupt magic and unrecognized versions fail explicitly', () async {
    final id = await store.store(Uint8List.fromList([1]));
    final original = await fileFor(id).readAsBytes();
    final badMagic = Uint8List.fromList(original)..[0] ^= 0xff;
    await fileFor(id).writeAsBytes(badMagic);
    await expectLater(
      store.read(id),
      _failsWith(EncryptedFileStoreError.invalidEnvelope),
    );
    for (final version in [0, 2, 255]) {
      final unknown = Uint8List.fromList(original)..[4] = version;
      await fileFor(id).writeAsBytes(unknown);
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.unsupportedVersion),
      );
      expect(await fileFor(id).readAsBytes(), unknown);
    }
  });

  test(
    'invalid IDs and path traversal fail before key/directory mutation',
    () async {
      final invalidIds = [
        '',
        '.',
        '..',
        '../outside',
        '..\\outside',
        '/absolute',
        r'C:\private\file',
        'a' * 31,
        'a' * 33,
        'A' * 32,
        'g' * 32,
        '${'a' * 32}.enc',
        '${'a' * 32}/../outside',
        '${'a' * 32}\n',
        '${'a' * 31}\u0000',
      ];
      for (final id in invalidIds) {
        await expectLater(
          store.read(id),
          _failsWith(EncryptedFileStoreError.invalidId),
        );
        await expectLater(
          store.delete(id),
          _failsWith(EncryptedFileStoreError.invalidId),
        );
      }
      expect(await directory.exists(), isFalse);
      expect(keys.createCalls, 0);
    },
  );

  test(
    'absent read fails and delete is idempotent without deleting keys',
    () async {
      final id = await store.store(Uint8List.fromList([1]));
      final key = await keys.read(KeyNames.attachments);
      expect(await store.delete(id), isTrue);
      expect(await store.delete(id), isFalse);
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.notFound),
      );
      expect(await keys.read(KeyNames.attachments), key);
      expect((await store.storageUsage()).fileCount, 0);
    },
  );

  test(
    'listing and usage count actual committed encrypted bytes only',
    () async {
      final emptyUsage = await store.storageUsage();
      expect(emptyUsage.fileCount, 0);
      expect(emptyUsage.encryptedBytes, 0);
      final a = await store.store(Uint8List(0));
      final b = await store.store(Uint8List.fromList([1, 2, 3]));
      final c = await store.store(Uint8List.fromList([4, 5, 6, 7, 8]));
      final staging = await directory.createTemp('.pending-');
      await File(p.join(staging.path, 'payload')).writeAsBytes(Uint8List(100));

      final listed = await store.list();
      expect(listed.map((file) => file.id), ([a, b, c]..sort()));
      expect(
        {for (final file in listed) file.id: file.encryptedBytes},
        {a: 33, b: 36, c: 38},
      );
      expect(() => listed.clear(), throwsUnsupportedError);
      final usage = await store.storageUsage();
      expect(usage.fileCount, 3);
      expect(usage.encryptedBytes, 107);

      // Metadata reporting does not authenticate or ignore corrupt files.
      await fileFor(b).writeAsBytes([0, 1]);
      expect((await store.storageUsage()).encryptedBytes, 73);
      expect(await store.delete(b), isTrue);
      final afterDelete = await store.storageUsage();
      expect(afterDelete.fileCount, 2);
      expect(afterDelete.encryptedBytes, 71);
      expect(await fileFor(a).exists(), isTrue);
      expect(await fileFor(c).exists(), isTrue);
    },
  );

  test(
    'unexpected directory entries and directories at IDs are rejected',
    () async {
      await store.initialize();
      final unexpected = File(p.join(directory.path, 'not-a-store-file'));
      await unexpected.writeAsBytes([1]);
      await expectLater(
        store.list(),
        _failsWith(EncryptedFileStoreError.unsafeDirectory),
      );
      await expectLater(
        store.storageUsage(),
        _failsWith(EncryptedFileStoreError.unsafeDirectory),
      );
      await unexpected.delete();
      final id = 'a' * 32;
      await Directory(fileFor(id).path).create();
      await expectLater(
        store.read(id),
        _failsWith(EncryptedFileStoreError.unsafeDirectory),
      );
      await expectLater(
        store.delete(id),
        _failsWith(EncryptedFileStoreError.unsafeDirectory),
      );
      await expectLater(
        store.list(),
        _failsWith(EncryptedFileStoreError.unsafeDirectory),
      );
    },
  );

  test('a file at the root directory fails without touching a key', () async {
    await File(directory.path).writeAsBytes([1]);
    await expectLater(
      store.initialize(),
      _failsWith(EncryptedFileStoreError.unsafeDirectory),
    );
    expect(keys.createCalls, 0);
  });

  test(
    'concurrent startup and stores share one key without lost writes',
    () async {
      final startup = Future.wait(List.generate(20, (_) => store.initialize()));
      final writes = Future.wait(
        List.generate(20, (i) => store.store(Uint8List.fromList([i]))),
      );
      await startup;
      final ids = await writes;
      expect(keys.createCalls, 1);
      expect(ids.toSet(), hasLength(20));
      final read = await Future.wait(ids.map(store.read));
      for (var i = 0; i < read.length; i++) {
        expect(read[i], [i]);
      }
      final usage = await store.storageUsage();
      expect(usage.fileCount, 20);
      expect(usage.encryptedBytes, 20 * 34);
      expect(await directory.list().toList(), hasLength(20));
    },
  );

  for (final failure in ['write', 'rename']) {
    test(
      '$failure failure cleans staging, preserves old files, and queue recovers',
      () async {
        final oldId = await store.store(Uint8List.fromList([1, 2, 3]));
        final original = await fileFor(oldId).readAsBytes();
        await IOOverrides.runWithIOOverrides(() async {
          await expectLater(
            store.store(Uint8List.fromList(utf8.encode('SECRET NEW RECEIPT'))),
            _failsWith(EncryptedFileStoreError.storageFailure),
          );
        }, _FailingPayloadOverrides(failRename: failure == 'rename'));
        expect(
          await directory
              .list()
              .map((entry) => p.basename(entry.path))
              .toList(),
          ['$oldId.enc'],
        );
        expect(await fileFor(oldId).readAsBytes(), original);
        expect(await store.read(oldId), [1, 2, 3]);
        final recoveredId = await store.store(Uint8List.fromList([4]));
        expect(await store.read(recoveredId), [4]);
        expect(keys.createCalls, 1);
      },
    );
  }

  test(
    'queued usage observes complete writes and deletes in invocation order',
    () async {
      final id = await store.store(Uint8List.fromList([1]));
      final write = store.store(Uint8List.fromList([2, 3]));
      final during = store.storageUsage();
      final deletion = store.delete(id);
      final after = store.storageUsage();
      await write;
      expect((await during).encryptedBytes, 69);
      expect(await deletion, isTrue);
      expect((await after).encryptedBytes, 35);
    },
  );

  test(
    'key-store errors are sanitized and do not poison later operations',
    () async {
      const secret = 'SECRET_KEY_VALUE /private/customer-receipt.jpg';
      keys.readFailure = StateError(secret);
      await expectLater(
        store.initialize(),
        _failsWith(EncryptedFileStoreError.storageFailure),
      );
      keys.readFailure = null;
      keys.createFailure = StateError(secret);
      await expectLater(
        store.initialize(),
        _failsWith(EncryptedFileStoreError.storageFailure),
      );
      keys.createFailure = null;
      final id = await store.store(Uint8List.fromList([1]));
      expect(await store.read(id), [1]);
    },
  );

  test('invalid ID exceptions never echo user-supplied content', () async {
    try {
      await store.read('../../PRIVATE_RECEIPT_SECRET');
      fail('Expected invalid ID failure');
    } on EncryptedFileStoreException catch (error) {
      expect(error.toString(), 'EncryptedFileStoreException(invalidId)');
    }
  });
}

Matcher _failsWith(EncryptedFileStoreError code) => throwsA(
  isA<EncryptedFileStoreException>()
      .having((error) => error.code, 'code', code)
      .having(
        (error) => error.toString(),
        'sanitized message',
        'EncryptedFileStoreException(${code.name})',
      ),
);

bool _containsBytes(List<int> haystack, List<int> needle) {
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var matches = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}

final class _RecordingKeyStore extends InMemoryKeyStore {
  int createCalls = 0;
  final List<String> createdNames = [];
  Object? readFailure;
  Object? createFailure;

  @override
  Future<Uint8List?> read(String name) async {
    if (readFailure != null) throw readFailure!;
    return super.read(name);
  }

  @override
  Future<Uint8List> create(String name, {int length = 32}) async {
    createCalls++;
    createdNames.add(name);
    if (createFailure != null) throw createFailure!;
    return super.create(name, length: length);
  }
}

/// Real filesystem I/O, but inject failure after writing a partial staging
/// payload or immediately before rename. No production-only test hooks needed.
final class _FailingPayloadOverrides extends IOOverrides {
  _FailingPayloadOverrides({required this.failRename});

  final bool failRename;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    if (p.basename(path) == 'payload') {
      return _FailingPayload(file, failRename: failRename);
    }
    return file;
  }
}

final class _FailingPayload implements File {
  _FailingPayload(this.delegate, {required this.failRename});

  final File delegate;
  final bool failRename;

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    if (!failRename) {
      await delegate.writeAsBytes(
        bytes.sublist(0, 8),
        mode: mode,
        flush: flush,
      );
      throw FileSystemException('SECRET failing write', delegate.path);
    }
    await delegate.writeAsBytes(bytes, mode: mode, flush: flush);
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    throw FileSystemException('SECRET failing rename', newPath);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
