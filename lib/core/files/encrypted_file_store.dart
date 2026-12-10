import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../security/key_store.dart';

/// Safe, stable failure categories; no paths, IDs, key material or underlying
/// platform/crypto exception messages are exposed by [EncryptedFileStore].
enum EncryptedFileStoreError {
  invalidId,
  tooLarge,
  notFound,
  missingKey,
  invalidKey,
  invalidEnvelope,
  unsupportedVersion,
  authenticationFailed,
  unsafeDirectory,
  storageFailure,
}

/// A sanitized file-store failure. [code] is suitable for application handling.
final class EncryptedFileStoreException implements Exception {
  const EncryptedFileStoreException(this.code);

  final EncryptedFileStoreError code;

  @override
  String toString() => 'EncryptedFileStoreException(${code.name})';
}

/// A committed file's opaque ID and on-disk file length (including encryption
/// overhead). This is filesystem metadata, not a claim of authenticity; use
/// [EncryptedFileStore.read] to validate an envelope and its authentication tag.
final class EncryptedFileInfo {
  const EncryptedFileInfo({required this.id, required this.encryptedBytes});

  final String id;
  final int encryptedBytes;
}

/// A consistent snapshot of committed files, excluding staging directories.
/// Counts actual encrypted bytes, even for corrupt/unsupported envelopes, with
/// no decryption and no database, thumbnail or backup usage included.
final class EncryptedFileUsage {
  const EncryptedFileUsage({
    required this.fileCount,
    required this.encryptedBytes,
  });

  final int fileCount;
  final int encryptedBytes;
}

/// App-private, in-memory AES-256-GCM attachment storage (10 MiB plaintext cap).
///
/// Inject a **dedicated app-private directory**, not a user-selected/shared
/// folder. This class never chooses a platform path or writes plaintext to disk.
/// The directory and its parents must not be changed by other writers. Symlinks
/// at the root or at store entries are rejected; this is not a sandbox against
/// a hostile process that can mutate the app's private filesystem concurrently.
///
/// Own exactly one instance per directory in the main isolate. Await
/// [initialize] during main-isolate startup, before starting background work;
/// operations also initialize lazily. Calls on this instance are serialized,
/// including key creation and usage snapshots. There is deliberately no
/// cross-instance/isolate/process locking: background callers must route work
/// through the owner rather than open another store or create attachment keys.
///
/// Keys are read from [KeyNames.attachments] on every operation, not cached.
/// A new 32-byte key is created ONLY if the dedicated directory is empty. Any
/// existing entry (including a crash-leftover staging directory) with a missing
/// key fails closed. Corrupt/wrong keys are never replaced or deleted.
///
/// [store] generates immutable 128-bit lowercase hex IDs. There is no overwrite
/// API, and [read]/[delete] accept IDs, never paths. Replacing content means
/// storing a new file and later deleting the old ID. IDs are also authenticated
/// so renaming/swapping envelopes cannot silently substitute another file.
///
/// Envelope v1 (all offsets in bytes): `EFS\0` magic [0..3], version [4],
/// random 96-bit nonce [5..16], ciphertext [17..n-17], 128-bit GCM tag [n-16..n-1].
/// AAD is the 5-byte magic/version header followed by the ASCII file ID. Empty
/// files are valid; fixed overhead is [envelopeOverheadBytes]. Unknown versions
/// are rejected, never guessed. Reads are bounded before allocation/decryption.
///
/// Writes stage ciphertext in an exclusively created sibling directory, flush
/// it, then atomically rename onto a new final ID on the same filesystem. The
/// staging directory is removed on success and handled failures. A process/OS
/// crash can leave encrypted staging data; it is neither listed nor promoted
/// automatically. Atomic visibility is provided, not power-loss durability of
/// directory metadata (dart:io has no portable directory fsync).
final class EncryptedFileStore {
  EncryptedFileStore({required Directory directory, required KeyStore keyStore})
    : _directory = Directory(p.normalize(p.absolute(directory.path))),
      _keyStore = keyStore;

  static const int maxPlaintextBytes = 10 * 1024 * 1024;
  static const int envelopeVersion = 1;
  static const int envelopeOverheadBytes = 5 + 12 + 16;

  static const _magic = [0x45, 0x46, 0x53, 0x00];
  static final _idPattern = RegExp(r'^[0-9a-f]{32}$');
  static final _pendingPattern = RegExp(r'^\.pending-[A-Za-z0-9]+$');

  final Directory _directory;
  final KeyStore _keyStore;
  final AesGcm _cipher = AesGcm.with256bits();
  Future<void> _pending = Future<void>.value();

  /// Verifies/creates the directory and attachment key under the rules above.
  Future<void> initialize() => _run(() async {
    await _loadKey();
  });

  /// Encrypts a defensive snapshot and returns its new immutable ID. The limit
  /// is inclusive. Oversized input is rejected before any disk/key mutation.
  Future<String> store(Uint8List plaintext) {
    if (plaintext.length > maxPlaintextBytes) {
      return Future.error(
        const EncryptedFileStoreException(EncryptedFileStoreError.tooLarge),
      );
    }
    final snapshot = Uint8List.fromList(plaintext);
    return _run(() async {
      final key = await _loadKey();
      final id = await _newId();
      final header = <int>[..._magic, envelopeVersion];
      final box = await _cipher.encrypt(
        snapshot,
        secretKey: key,
        nonce: _cipher.newNonce(),
        aad: [...header, ...ascii.encode(id)],
      );
      final envelope = Uint8List(snapshot.length + envelopeOverheadBytes)
        ..setRange(0, 5, header)
        ..setRange(5, 17, box.nonce)
        ..setRange(17, 17 + box.cipherText.length, box.cipherText)
        ..setRange(
          17 + box.cipherText.length,
          snapshot.length + envelopeOverheadBytes,
          box.mac.bytes,
        );
      Directory? staging;
      try {
        staging = await _directory.createTemp('.pending-');
        final payload = File(p.join(staging.path, 'payload'));
        await payload.writeAsBytes(envelope, flush: true);
        // Defensive second check: rename can overwrite on some platforms. The
        // single-owner contract prevents races between this check and rename.
        if (await _type(_file(id).path) != FileSystemEntityType.notFound) {
          throw const EncryptedFileStoreException(
            EncryptedFileStoreError.storageFailure,
          );
        }
        await payload.rename(_file(id).path);
      } finally {
        if (staging != null) await staging.delete(recursive: true);
      }
      return id;
    });
  }

  /// Authenticates and decrypts a committed file. Tampering and a different
  /// valid-length key both produce [EncryptedFileStoreError.authenticationFailed].
  /// Missing files produce [EncryptedFileStoreError.notFound].
  Future<Uint8List> read(String id) => _run(() async {
    _validateId(id);
    final key = await _loadKey();
    final file = await _existingFile(id);
    final handle = await file.open();
    late Uint8List envelope;
    try {
      final length = await handle.length();
      if (length < envelopeOverheadBytes) _invalidEnvelope();
      if (length > maxPlaintextBytes + envelopeOverheadBytes) {
        throw const EncryptedFileStoreException(
          EncryptedFileStoreError.tooLarge,
        );
      }
      envelope = await handle.read(length);
      if (envelope.length != length) _invalidEnvelope();
    } finally {
      await handle.close();
    }
    for (var i = 0; i < _magic.length; i++) {
      if (envelope[i] != _magic[i]) _invalidEnvelope();
    }
    if (envelope[4] != envelopeVersion) {
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.unsupportedVersion,
      );
    }
    final tagOffset = envelope.length - 16;
    final box = SecretBox(
      Uint8List.sublistView(envelope, 17, tagOffset),
      nonce: Uint8List.sublistView(envelope, 5, 17),
      mac: Mac(Uint8List.sublistView(envelope, tagOffset)),
    );
    try {
      return Uint8List.fromList(
        await _cipher.decrypt(
          box,
          secretKey: key,
          aad: [...envelope.sublist(0, 5), ...ascii.encode(id)],
        ),
      );
    } on SecretBoxAuthenticationError {
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.authenticationFailed,
      );
    }
  });

  /// Deletes a committed ID without decrypting it (corrupt files may be removed).
  /// Returns false when absent. Does not delete keys or follow symlinks.
  Future<bool> delete(String id) => _run(() async {
    _validateId(id);
    await _loadKey();
    final file = _file(id);
    final type = await _type(file.path);
    if (type == FileSystemEntityType.notFound) return false;
    _requireRegularFile(type);
    await file.delete();
    return true;
  });

  /// Lists committed IDs, sorted lexically, with actual encrypted sizes.
  /// Does not decrypt/validate envelopes; staging data is excluded. Unexpected
  /// entries in this dedicated directory are rejected rather than followed.
  Future<List<EncryptedFileInfo>> list() => _run(() async {
    await _loadKey();
    return _listFiles();
  });

  /// Sums committed encrypted file lengths using the same listing rules
  /// as [list]. This does not include filesystem block/metadata overhead. No plaintext length, key material or file contents are returned.
  Future<EncryptedFileUsage> storageUsage() => _run(() async {
    await _loadKey();
    final files = await _listFiles();
    return EncryptedFileUsage(
      fileCount: files.length,
      encryptedBytes: files.fold(
        0,
        (total, file) => total + file.encryptedBytes,
      ),
    );
  });

  Future<SecretKey> _loadKey() async {
    var type = await _type(_directory.path);
    if (type == FileSystemEntityType.notFound) {
      await _directory.create(recursive: true);
      type = await _type(_directory.path);
    }
    if (type != FileSystemEntityType.directory) {
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.unsafeDirectory,
      );
    }
    var bytes = await _keyStore.read(KeyNames.attachments);
    if (bytes == null) {
      if (!await _directory.list(followLinks: false).isEmpty) {
        throw const EncryptedFileStoreException(
          EncryptedFileStoreError.missingKey,
        );
      }
      bytes = await _keyStore.create(KeyNames.attachments, length: 32);
    }
    if (bytes.length != 32) {
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.invalidKey,
      );
    }
    return SecretKey(Uint8List.fromList(bytes));
  }

  Future<List<EncryptedFileInfo>> _listFiles() async {
    final files = <EncryptedFileInfo>[];
    await for (final entry in _directory.list(followLinks: false)) {
      final name = p.basename(entry.path);
      final type = await _type(entry.path);
      if (type == FileSystemEntityType.directory &&
          _pendingPattern.hasMatch(name)) {
        continue;
      }
      _requireRegularFile(type);
      if (!name.endsWith('.enc') ||
          !_validId(name.substring(0, name.length - 4))) {
        throw const EncryptedFileStoreException(
          EncryptedFileStoreError.unsafeDirectory,
        );
      }
      files.add(
        EncryptedFileInfo(
          id: name.substring(0, name.length - 4),
          encryptedBytes: await File(entry.path).length(),
        ),
      );
    }
    files.sort((a, b) => a.id.compareTo(b.id));
    return List.unmodifiable(files);
  }

  Future<String> _newId() async {
    for (var attempt = 0; attempt < 8; attempt++) {
      final id = secureRandomBytes(16)
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      if (await _type(_file(id).path) == FileSystemEntityType.notFound) {
        return id;
      }
    }
    throw const EncryptedFileStoreException(
      EncryptedFileStoreError.storageFailure,
    );
  }

  File _file(String id) => File(p.join(_directory.path, '$id.enc'));

  Future<File> _existingFile(String id) async {
    final file = _file(id);
    final type = await _type(file.path);
    if (type == FileSystemEntityType.notFound) {
      throw const EncryptedFileStoreException(EncryptedFileStoreError.notFound);
    }
    _requireRegularFile(type);
    return file;
  }

  static Future<FileSystemEntityType> _type(String path) =>
      FileSystemEntity.type(path, followLinks: false);

  static bool _validId(String id) => id.length == 32 && _idPattern.hasMatch(id);

  static void _validateId(String id) {
    if (!_validId(id)) {
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.invalidId,
      );
    }
  }

  static void _requireRegularFile(FileSystemEntityType type) {
    if (type != FileSystemEntityType.file) {
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.unsafeDirectory,
      );
    }
  }

  static Never _invalidEnvelope() => throw const EncryptedFileStoreException(
    EncryptedFileStoreError.invalidEnvelope,
  );

  Future<T> _run<T>(Future<T> Function() action) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    await previous;
    try {
      return await action();
    } on EncryptedFileStoreException {
      rethrow;
    } catch (_) {
      // Never attach an underlying exception: OS/plugin errors may contain
      // private paths, platform values or key material.
      throw const EncryptedFileStoreException(
        EncryptedFileStoreError.storageFailure,
      );
    } finally {
      done.complete();
    }
  }
}
