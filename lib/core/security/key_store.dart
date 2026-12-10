import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Names of the secrets the app keeps.
abstract final class KeyNames {
  /// Passphrase of the encrypted SQLite database.
  static const String database = 'db_key_v1';

  /// Key used for per-file attachment encryption.
  static const String attachments = 'attachment_key_v1';
}

/// Storage for small secrets (random encryption keys).
///
/// Implementations must keep keys in device-protected storage (Android
/// Keystore / iOS Keychain) and must never log key material.
abstract interface class KeyStore {
  /// Returns the key, or `null` when it does not exist.
  Future<Uint8List?> read(String name);

  /// Creates and stores a new random key. Throws [StateError] if it exists.
  Future<Uint8List> create(String name, {int length = 32});

  Future<void> delete(String name);
}

final _getOrCreateQueues = Expando<_KeyOperationQueue>();

extension KeyStoreX on KeyStore {
  /// Reads the key or creates it, serializing concurrent callers per key/store.
  /// Callers that protect existing data must use [read] and decide what a
  /// missing key means (see `AppDatabaseOpener`).
  Future<Uint8List> getOrCreate(String name, {int length = 32}) {
    final queue = _getOrCreateQueues[this] ??= _KeyOperationQueue();
    return queue.run(name, () async {
      final existing = await read(name);
      if (existing != null) return Uint8List.fromList(existing);
      try {
        return Uint8List.fromList(await create(name, length: length));
      } on _KeyAlreadyExistsError {
        // Another store instance or a direct create may have won the race.
        // Never delete or replace that key, and never retry a failed write.
        final winner = await read(name);
        if (winner == null) rethrow;
        return Uint8List.fromList(winner);
      }
    });
  }
}

final class _KeyAlreadyExistsError extends StateError {
  _KeyAlreadyExistsError(String name) : super('Key "$name" already exists');
}

/// Serializes operations without retaining results or poisoning later calls
/// after an error. Different key names remain independent.
final class _KeyOperationQueue {
  final Map<String, Future<void>> _pending = {};

  Future<T> run<T>(String name, Future<T> Function() action) async {
    final previous = _pending[name];
    final done = Completer<void>();
    _pending[name] = done.future;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      done.complete();
      if (identical(_pending[name], done.future)) {
        unawaited(_pending.remove(name));
      }
    }
  }
}

/// Cryptographically secure random bytes.
Uint8List secureRandomBytes(int length, {Random? random}) {
  if (length < 1) throw RangeError.range(length, 1, null, 'length');
  final rng = random ?? Random.secure();
  return Uint8List.fromList(
    List<int>.generate(length, (_) => rng.nextInt(256)),
  );
}

/// Keys held in memory only. For tests and previews; never use in production.
class InMemoryKeyStore implements KeyStore {
  InMemoryKeyStore({Random? random}) : _random = random;

  final Random? _random;
  final Map<String, Uint8List> _keys = {};

  @override
  Future<Uint8List?> read(String name) async {
    final key = _keys[name];
    return key == null ? null : Uint8List.fromList(key);
  }

  @override
  Future<Uint8List> create(String name, {int length = 32}) async {
    if (_keys.containsKey(name)) {
      throw _KeyAlreadyExistsError(name);
    }
    final key = secureRandomBytes(length, random: _random);
    _keys[name] = key;
    return Uint8List.fromList(key);
  }

  @override
  Future<void> delete(String name) async => _keys.remove(name);
}

/// Keys stored through `flutter_secure_storage` (Android Keystore-backed
/// encrypted preferences / iOS Keychain).
///
/// * Android: `resetOnError: false` — a storage error must surface, not
///   silently wipe the database key (which would make data unrecoverable).
/// * iOS: `first_unlock_this_device` — keys are not migrated to other devices
///   or iCloud backups; use the passphrase backup to move data.
///
/// Mutations are serialized across instances in the same isolate. The plugin
/// has no cross-isolate/process compare-and-set; key creation must be owned by
/// one isolate rather than performed independently by background isolates.
class SecureKeyStore implements KeyStore {
  SecureKeyStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: false),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;
  static final _mutations = _KeyOperationQueue();

  @override
  Future<Uint8List?> read(String name) async {
    final value = await _storage.read(key: name);
    if (value == null) return null;
    return base64Decode(value);
  }

  @override
  Future<Uint8List> create(String name, {int length = 32}) =>
      _mutations.run(name, () async {
        if (await _storage.containsKey(key: name)) {
          throw _KeyAlreadyExistsError(name);
        }
        final key = secureRandomBytes(length);
        await _storage.write(key: name, value: base64Encode(key));
        return key;
      });

  @override
  Future<void> delete(String name) =>
      _mutations.run(name, () => _storage.delete(key: name));
}
