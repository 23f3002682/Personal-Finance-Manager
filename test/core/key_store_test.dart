import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:expense_manager/core/security/key_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('InMemoryKeyStore', () {
    test('creates, reads and deletes keys', () async {
      final store = InMemoryKeyStore();
      expect(await store.read('k'), isNull);

      final created = await store.create('k');
      expect(created, hasLength(32));
      expect(await store.read('k'), created);

      await store.delete('k');
      expect(await store.read('k'), isNull);
    });

    test('create refuses to overwrite an existing key', () async {
      final store = InMemoryKeyStore();
      await store.create('k');
      expect(() => store.create('k'), throwsStateError);
    });

    test(
      'concurrent getOrCreate callers receive one key and separate copies',
      () async {
        final store = InMemoryKeyStore();
        final keys = await Future.wait(
          List.generate(50, (_) => store.getOrCreate('k')),
        );
        final original = Uint8List.fromList(keys.first);
        for (final key in keys) {
          expect(key, original);
        }
        keys.first[0] ^= 0xff;
        expect(keys[1], original);
        expect(await store.read('k'), original);
      },
    );

    test(
      'existing keys are not replaced to satisfy a new requested length',
      () async {
        final store = InMemoryKeyStore();
        final original = await store.create('k', length: 16);
        expect(await store.getOrCreate('k', length: 32), original);
        expect(await store.read('k'), original);
      },
    );

    test('a failed request does not poison queued or later requests', () async {
      final store = InMemoryKeyStore();
      final failure = expectLater(
        store.getOrCreate('k', length: 0),
        throwsRangeError,
      );
      final queued = store.getOrCreate('k');
      await failure;
      final key = await queued;
      expect(key, hasLength(32));
      expect(await store.getOrCreate('k'), key);
    });

    test('getOrCreate does not cache a deleted key', () async {
      final store = InMemoryKeyStore(random: Random(1));
      final original = await store.getOrCreate('k');
      await store.delete('k');
      final replacement = await store.getOrCreate('k');
      expect(replacement, isNot(equals(original)));
      expect(await store.read('k'), replacement);
    });

    test('getOrCreate is stable', () async {
      final store = InMemoryKeyStore();
      final a = await store.getOrCreate('k');
      final b = await store.getOrCreate('k');
      expect(a, b);
    });

    test(
      'returned bytes are copies (mutation does not corrupt the store)',
      () async {
        final store = InMemoryKeyStore();
        final a = await store.create('k');
        a[0] = (a[0] + 1) % 256;
        final b = (await store.read('k'))!;
        expect(b[0], isNot(a[0]));
      },
    );

    test(
      'different keys are different and honour the requested length',
      () async {
        final store = InMemoryKeyStore();
        final a = await store.create('a', length: 16);
        final b = await store.create('b', length: 16);
        expect(a, hasLength(16));
        expect(a, isNot(equals(b)));
      },
    );
  });

  group('SecureKeyStore', () {
    late _TestSecureStorage storage;
    late SecureKeyStore store;

    setUp(() {
      storage = _TestSecureStorage();
      store = SecureKeyStore(storage: storage);
    });

    test('round-trips keys without exposing mutable stored bytes', () async {
      final created = await store.create('k', length: 16);
      final original = Uint8List.fromList(created);
      expect(created, hasLength(16));
      expect(storage.values['k'], base64Encode(original));
      created[0] ^= 0xff;
      final read = (await store.read('k'))!;
      expect(read, original);
      read[0] ^= 0xff;
      expect(await store.read('k'), original);
      await store.delete('k');
      expect(await store.read('k'), isNull);
    });

    test('concurrent getOrCreate calls perform exactly one write', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      storage.beforeWrite = (_) async {
        started.complete();
        await release.future;
      };
      final results = Future.wait(
        List.generate(50, (_) => store.getOrCreate('k')),
      );
      await started.future;
      expect(storage.writeCalls, 1);
      release.complete();
      final keys = await results;
      final original = Uint8List.fromList(keys.first);
      for (final key in keys) {
        expect(key, original);
      }
      keys.first[0] ^= 0xff;
      expect(keys[1], original);
      expect(await store.read('k'), original);
      expect(storage.writeCalls, 1);
    });

    test(
      'concurrent callers across store instances share one persisted key',
      () async {
        final other = SecureKeyStore(storage: storage);
        final keys = await Future.wait(
          List.generate(30, (i) => (i.isEven ? store : other).getOrCreate('k')),
        );
        for (final key in keys) {
          expect(key, keys.first);
        }
        expect(storage.writeCalls, 1);
        expect(await store.read('k'), keys.first);
      },
    );

    test(
      'concurrent direct creates cannot overwrite across store instances',
      () async {
        final other = SecureKeyStore(storage: storage);
        final first = store.create('k');
        final duplicate = expectLater(other.create('k'), throwsStateError);
        final original = await first;
        await duplicate;
        expect(await store.read('k'), original);
        expect(storage.writeCalls, 1);
        expect(storage.deleteCalls, 0);
      },
    );

    test(
      'getOrCreate recovers a key created after a stale missing read',
      () async {
        final readStarted = Completer<void>();
        final releaseRead = Completer<void>();
        var firstRead = true;
        storage.beforeRead = (_) async {
          if (firstRead) {
            firstRead = false;
            readStarted.complete();
            await releaseRead.future;
          }
        };
        final requested = store.getOrCreate('k');
        await readStarted.future;
        final winner = await SecureKeyStore(storage: storage).create('k');
        releaseRead.complete();
        expect(await requested, winner);
        expect(await store.read('k'), winner);
        expect(storage.writeCalls, 1);
      },
    );

    test('different key names do not block one another', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      storage.beforeWrite = (name) async {
        if (name == 'slow') {
          started.complete();
          await release.future;
        }
      };
      final slow = store.getOrCreate('slow');
      await started.future;
      try {
        final fast = await store
            .getOrCreate('fast')
            .timeout(const Duration(seconds: 2));
        expect(fast, hasLength(32));
      } finally {
        release.complete();
      }
      expect(await slow, hasLength(32));
    });

    test(
      'existing keys are preserved regardless of requested length',
      () async {
        final original = await store.create('k', length: 16);
        expect(await store.getOrCreate('k', length: 32), original);
        await expectLater(store.create('k'), throwsStateError);
        expect(await store.read('k'), original);
        expect(storage.writeCalls, 1);
        expect(storage.deleteCalls, 0);
      },
    );

    test(
      'corrupt stored key fails closed without deletion or replacement',
      () async {
        storage.values['k'] = '***not base64***';
        await expectLater(store.getOrCreate('k'), throwsFormatException);
        await expectLater(store.create('k'), throwsStateError);
        expect(storage.values['k'], '***not base64***');
        expect(storage.writeCalls, 0);
        expect(storage.deleteCalls, 0);
      },
    );

    test('read failures propagate without attempting creation', () async {
      final failure = StateError('storage unavailable');
      storage.beforeRead = (_) async => throw failure;
      await expectLater(store.getOrCreate('k'), throwsA(same(failure)));
      expect(storage.writeCalls, 0);
      expect(storage.deleteCalls, 0);
      storage.beforeRead = null;
      expect(await store.getOrCreate('k'), hasLength(32));
    });

    test('existence-check errors never cause a write or reset', () async {
      final failure = StateError('existence check failed');
      storage.beforeContainsKey = (_) async => throw failure;
      await expectLater(store.getOrCreate('k'), throwsA(same(failure)));
      expect(storage.writeCalls, 0);
      expect(storage.deleteCalls, 0);
      storage.beforeContainsKey = null;
      expect(await store.getOrCreate('k'), hasLength(32));
    });

    test(
      'write errors propagate without retry and release both queues',
      () async {
        final failure = StateError('write failed');
        storage.beforeWrite = (_) async => throw failure;
        await expectLater(store.getOrCreate('k'), throwsA(same(failure)));
        expect(storage.writeCalls, 1);
        expect(storage.values, isEmpty);
        expect(storage.deleteCalls, 0);
        storage.beforeWrite = null;
        final key = await store.getOrCreate('k');
        expect(await store.read('k'), key);
        expect(storage.writeCalls, 2);
      },
    );

    test(
      'an uncertain write error is not mistaken for a duplicate key',
      () async {
        final failure = StateError('write result unknown');
        final persisted = Uint8List.fromList(List.filled(32, 7));
        storage.beforeWrite = (name) async {
          storage.values[name] = base64Encode(persisted);
          throw failure;
        };
        await expectLater(store.getOrCreate('k'), throwsA(same(failure)));
        expect(await store.getOrCreate('k'), persisted);
        expect(storage.writeCalls, 1);
        expect(storage.deleteCalls, 0);
      },
    );

    test(
      'delete waits for an in-flight create instead of being undone',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        storage.beforeWrite = (_) async {
          started.complete();
          await release.future;
        };
        final created = store.create('k');
        await started.future;
        final deleted = SecureKeyStore(storage: storage).delete('k');
        release.complete();
        await created;
        await deleted;
        expect(await store.read('k'), isNull);
        expect(storage.deleteCalls, 1);
      },
    );

    test('invalid key lengths never persist an empty key', () async {
      for (final length in [-1, 0]) {
        await expectLater(
          store.getOrCreate('k', length: length),
          throwsRangeError,
        );
        expect(await store.read('k'), isNull);
      }
      expect(storage.writeCalls, 0);
      expect(await store.getOrCreate('k', length: 1), hasLength(1));
    });
  });

  test('secureRandomBytes rejects zero and negative lengths', () {
    expect(() => secureRandomBytes(0), throwsRangeError);
    expect(() => secureRandomBytes(-1), throwsRangeError);
    expect(secureRandomBytes(1), hasLength(1));
  });

  test('secureRandomBytes uses the provided generator deterministically', () {
    final a = secureRandomBytes(8, random: Random(1));
    final b = secureRandomBytes(8, random: Random(1));
    expect(a, b);
  });

  test('two secure random keys do not collide', () {
    expect(secureRandomBytes(32), isNot(equals(secureRandomBytes(32))));
  });
}

class _TestSecureStorage extends FlutterSecureStorage {
  final Map<String, String> values = {};
  int writeCalls = 0;
  int deleteCalls = 0;
  Future<void> Function(String)? beforeRead;
  Future<void> Function(String)? beforeContainsKey;
  Future<void> Function(String)? beforeWrite;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final snapshot = values[key];
    await beforeRead?.call(key);
    return snapshot;
  }

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final snapshot = values.containsKey(key);
    await beforeContainsKey?.call(key);
    return snapshot;
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writeCalls++;
    await beforeWrite?.call(key);
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    deleteCalls++;
    values.remove(key);
  }
}
