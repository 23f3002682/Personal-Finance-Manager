import 'dart:async';

import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SecretNames', () {
    test('pdfPassword builds distinct names per profile', () {
      final a = SecretNames.pdfPassword('hdfc');
      final b = SecretNames.pdfPassword('icici');
      expect(a, isNot(equals(b)));
      expect(a, startsWith(secretNamePrefix));
      expect(b, startsWith(secretNamePrefix));
      expect(SecretNames.geminiApiKey, startsWith(secretNamePrefix));
    });

    test('never overlaps with KeyNames values', () {
      const keyNames = {KeyNames.database, KeyNames.attachments};
      expect(keyNames, isNot(contains(SecretNames.geminiApiKey)));
      expect(keyNames, isNot(contains(SecretNames.pdfPassword('p1'))));
      for (final keyName in keyNames) {
        expect(keyName, isNot(startsWith(secretNamePrefix)));
      }
    });
  });

  group('validators', () {
    test(
      'validateSecretName rejects non-secret_ names without leaking them',
      () {
        for (final bad in ['', 'db_key_v1', 'SECRET_abc', 'my_secret_key']) {
          expect(
            () => validateSecretName(bad),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.toString(),
                'message',
                allOf(
                  isNot(contains('db_key_v1')),
                  isNot(contains('SECRET_abc')),
                  isNot(contains('my_secret_key')),
                ),
              ),
            ),
          );
        }
      },
    );

    test(
      'validateSecretValue enforces 1..1024 length without leaking value',
      () {
        expect(() => validateSecretValue(''), throwsA(isA<ArgumentError>()));

        final maxOk = 'x' * maxSecretValueLength;
        expect(() => validateSecretValue(maxOk), returnsNormally);

        final tooLong = 'SECRET_VALUE_LEAK_CHECK_${'a' * maxSecretValueLength}';
        expect(tooLong.length, greaterThan(maxSecretValueLength));
        expect(
          () => validateSecretValue(tooLong),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.toString(),
              'message',
              allOf(
                isNot(contains(tooLong)),
                isNot(contains('SECRET_VALUE_LEAK_CHECK')),
              ),
            ),
          ),
        );
      },
    );
  });

  group('InMemorySecretStore', () {
    late InMemorySecretStore store;

    setUp(() {
      store = InMemorySecretStore();
    });

    test('writes, reads, overwrites and deletes secrets', () async {
      const name = SecretNames.geminiApiKey;
      expect(await store.read(name), isNull);

      await store.write(name, 'first-key');
      expect(await store.read(name), 'first-key');

      await store.write(name, 'second-key');
      expect(await store.read(name), 'second-key');

      await store.delete(name);
      expect(await store.read(name), isNull);
    });

    test('delete on absent secret succeeds without error', () async {
      await expectLater(
        store.delete(SecretNames.pdfPassword('missing')),
        completes,
      );
    });

    test(
      'preserves leading, trailing, and all-whitespace values exactly',
      () async {
        final profileSecret = SecretNames.pdfPassword('p1');
        await store.write(profileSecret, '  pass word \t ');
        expect(await store.read(profileSecret), '  pass word \t ');

        await store.write(profileSecret, '   ');
        expect(await store.read(profileSecret), '   ');
      },
    );

    test(
      'accepts 1024-char values and rejects empty and 1025-char values',
      () async {
        const name = SecretNames.geminiApiKey;
        final atLimit = 'k' * 1024;
        await store.write(name, atLimit);
        expect(await store.read(name), atLimit);

        await expectLater(store.write(name, ''), throwsArgumentError);

        final overLimit = 'SENSITIVE_${'z' * 1015}';
        expect(overLimit.length, 1025);
        await expectLater(
          store.write(name, overLimit),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.toString(),
              'message',
              allOf(isNot(contains(overLimit)), isNot(contains('SENSITIVE_'))),
            ),
          ),
        );
        // Existing value remains untouched after rejected write.
        expect(await store.read(name), atLimit);
      },
    );

    test(
      'rejects names without secret_ prefix on read, write and delete',
      () async {
        for (final bad in [KeyNames.database, KeyNames.attachments, 'plain']) {
          await expectLater(store.read(bad), throwsArgumentError);
          await expectLater(store.write(bad, 'value'), throwsArgumentError);
          await expectLater(store.delete(bad), throwsArgumentError);
        }
      },
    );
  });

  group('SecureSecretStore', () {
    late _TestSecureStorage storage;
    late SecureSecretStore store;

    setUp(() {
      storage = _TestSecureStorage();
      store = SecureSecretStore(storage: storage);
    });

    test(
      'writes, reads, overwrites and deletes without altering value',
      () async {
        final name = SecretNames.pdfPassword('axis');
        expect(await store.read(name), isNull);

        await store.write(name, '  p@ss 123  ');
        expect(storage.values[name], '  p@ss 123  ');
        expect(await store.read(name), '  p@ss 123  ');

        await store.write(name, 'new-pass');
        expect(await store.read(name), 'new-pass');

        await store.delete(name);
        expect(await store.read(name), isNull);
      },
    );

    test('delete on absent secret succeeds without error', () async {
      await expectLater(
        store.delete(SecretNames.pdfPassword('absent')),
        completes,
      );
      expect(storage.deleteCalls, 1);
    });

    test('validates name and value before touching storage', () async {
      await expectLater(store.read(KeyNames.database), throwsArgumentError);
      await expectLater(
        store.write(KeyNames.database, 'secret'),
        throwsArgumentError,
      );
      await expectLater(store.delete(KeyNames.database), throwsArgumentError);
      await expectLater(
        store.write(SecretNames.geminiApiKey, ''),
        throwsArgumentError,
      );

      final tooLong = 'SECRET_DO_NOT_LEAK_${'q' * 1006}';
      expect(tooLong.length, 1025);
      await expectLater(
        store.write(SecretNames.geminiApiKey, tooLong),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains('SECRET_DO_NOT_LEAK')),
          ),
        ),
      );
      expect(storage.writeCalls, 0);
      expect(storage.deleteCalls, 0);
      expect(storage.readCalls, 0);
    });

    test('serializes writes and deletes per name across instances', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      var firstWrite = true;
      storage.beforeWrite = (_) async {
        if (firstWrite) {
          firstWrite = false;
          started.complete();
          await release.future;
        }
      };

      final other = SecureSecretStore(storage: storage);
      const name = SecretNames.geminiApiKey;
      final first = store.write(name, 'v1');
      await started.future;

      final deleted = other.delete(name);
      final second = store.write(name, 'v2');
      release.complete();

      await Future.wait([first, deleted, second]);
      expect(await store.read(name), 'v2');
      expect(storage.writeCalls, 2);
      expect(storage.deleteCalls, 1);
    });

    test('different secret names do not block each other', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      storage.beforeWrite = (name) async {
        if (name == SecretNames.pdfPassword('slow')) {
          started.complete();
          await release.future;
        }
      };

      final slow = store.write(SecretNames.pdfPassword('slow'), 'a');
      await started.future;
      try {
        await store
            .write(SecretNames.pdfPassword('fast'), 'b')
            .timeout(const Duration(seconds: 2));
        expect(await store.read(SecretNames.pdfPassword('fast')), 'b');
      } finally {
        release.complete();
      }
      await slow;
    });

    test('write failure propagates and does not poison queue', () async {
      final failure = StateError('keystore locked');
      storage.beforeWrite = (_) async => throw failure;

      await expectLater(
        store.write(SecretNames.geminiApiKey, 'k1'),
        throwsA(same(failure)),
      );
      storage.beforeWrite = null;
      await store.write(SecretNames.geminiApiKey, 'k2');
      expect(await store.read(SecretNames.geminiApiKey), 'k2');
    });

    test(
      'uses SecureKeyStore-matching Android and iOS storage options',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const channel = MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        );
        final recorded = <MethodCall>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              recorded.add(call);
              if (call.method == 'read') {
                return 'stored-secret';
              }
              return null;
            });
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final defaultStore = SecureSecretStore();

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await defaultStore.write(SecretNames.geminiApiKey, 'abc');
        expect(recorded.last.method, 'write');
        final androidArgs = Map<Object?, Object?>.from(
          recorded.last.arguments as Map<Object?, Object?>,
        );
        final androidOptions = Map<Object?, Object?>.from(
          androidArgs['options'] as Map<Object?, Object?>,
        );
        expect(androidOptions['resetOnError'], 'false');

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        expect(
          await defaultStore.read(SecretNames.geminiApiKey),
          'stored-secret',
        );
        expect(recorded.last.method, 'read');
        final iosArgs = Map<Object?, Object?>.from(
          recorded.last.arguments as Map<Object?, Object?>,
        );
        final iosOptions = Map<Object?, Object?>.from(
          iosArgs['options'] as Map<Object?, Object?>,
        );
        expect(iosOptions['accessibility'], 'first_unlock_this_device');
      },
    );
  });
}

class _TestSecureStorage extends FlutterSecureStorage {
  final Map<String, String> values = {};
  int readCalls = 0;
  int writeCalls = 0;
  int deleteCalls = 0;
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
    readCalls++;
    return values[key];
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
