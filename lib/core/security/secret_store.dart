import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Prefix required on every [SecretStore] key name so secrets never collide
/// with `KeyNames`.
const String secretNamePrefix = 'secret_';

/// Maximum allowed length (in UTF-16 code units) for a stored secret value.
const int maxSecretValueLength = 1024;

/// Names of user-supplied secrets. Never overlap with `KeyNames`.
abstract final class SecretNames {
  /// User-supplied Gemini API key.
  static const String geminiApiKey = 'secret_gemini_api_key_v1';

  /// Statement password remembered for one bank profile (D-029).
  static String pdfPassword(String profileId) =>
      'secret_pdf_password_v1_$profileId';
}

/// Validates that [name] uses the `secret_` namespace without exposing it.
void validateSecretName(String name) {
  if (!name.startsWith(secretNamePrefix)) {
    throw ArgumentError('Secret name must start with "$secretNamePrefix".');
  }
}

/// Validates that [value] is non-empty and within [maxSecretValueLength],
/// without including [value] in the exception message.
void validateSecretValue(String value) {
  if (value.isEmpty) {
    throw ArgumentError('Secret value must not be empty.');
  }
  if (value.length > maxSecretValueLength) {
    throw ArgumentError(
      'Secret value must be at most $maxSecretValueLength characters.',
    );
  }
}

/// Storage for user-supplied secrets (statement PDF passwords, Gemini API key).
///
/// Implementations must keep secrets in device-protected storage (Android
/// Keystore / iOS Keychain) and must never log or expose secret values.
/// Secure storage is not included in `.embk` backups; a remembered password
/// must be re-entered after a restore (D-029).
abstract interface class SecretStore {
  /// Returns the stored secret for [name], or `null` when absent.
  Future<String?> read(String name);

  /// Stores [value] under [name], overwriting any existing value.
  Future<void> write(String name, String value);

  /// Deletes any secret stored under [name]. Succeeds when absent.
  Future<void> delete(String name);
}

/// Secrets held in memory only. For tests; never use in production.
class InMemorySecretStore implements SecretStore {
  final Map<String, String> _secrets = {};

  @override
  Future<String?> read(String name) async {
    validateSecretName(name);
    return _secrets[name];
  }

  @override
  Future<void> write(String name, String value) async {
    validateSecretName(name);
    validateSecretValue(value);
    _secrets[name] = value;
  }

  @override
  Future<void> delete(String name) async {
    validateSecretName(name);
    _secrets.remove(name);
  }
}

/// User-supplied secrets stored through `flutter_secure_storage` (Android
/// Keystore-backed encrypted preferences / iOS Keychain).
///
/// Uses the same options as `SecureKeyStore`:
/// * Android: `resetOnError: false` — surface storage errors instead of
///   silently wiping secrets.
/// * iOS: `first_unlock_this_device` — secrets stay on this device and are not
///   migrated to iCloud backups or other devices.
///
/// Secure storage is not included in `.embk` backups; a remembered password
/// must be re-entered after a restore (D-029).
class SecureSecretStore implements SecretStore {
  /// Creates a [SecureSecretStore] backed by [storage], defaulting to
  /// Keystore/Keychain options matching `SecureKeyStore`.
  SecureSecretStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: false),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;
  static final _mutations = _SecretOperationQueue();

  @override
  Future<String?> read(String name) async {
    validateSecretName(name);
    return _storage.read(key: name);
  }

  @override
  Future<void> write(String name, String value) async {
    validateSecretName(name);
    validateSecretValue(value);
    return _mutations.run(name, () => _storage.write(key: name, value: value));
  }

  @override
  Future<void> delete(String name) async {
    validateSecretName(name);
    return _mutations.run(name, () => _storage.delete(key: name));
  }
}

/// Serializes mutations per secret name without retaining results or poisoning
/// later calls after an error. Different secret names remain independent.
final class _SecretOperationQueue {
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
