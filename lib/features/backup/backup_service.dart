import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'package:drift/native.dart';

import '../../core/database/app_database.dart';
import '../../core/dates/local_date.dart';
import '../../core/files/encrypted_file_store.dart';
import '../../core/money/money.dart';
import '../../core/security/key_store.dart' show secureRandomBytes;
import '../imports/data/import_repository.dart' show checkBatchEvidenceJson;
import '../imports/domain/bank_profile.dart';
import '../imports/domain/import_draft.dart' show RowDecision;
import '../imports/domain/statement_models.dart' show ImportIssue, ParsedRow;
import '../investments/domain/cas_evidence.dart';
import '../investments/domain/investment_codes.dart';
import '../investments/domain/ledger_links.dart';
import '../networth/domain/close_record.dart';
import '../personal/domain/models.dart'
    show AccountType, EntryDirection, TransactionKind;
import '../recurring/domain/schedule.dart';
import '../rules/domain/payee.dart' show normalizePayee;
import '../rules/domain/rule.dart';
import '../rules/domain/rule_codec.dart';
import '../tags/domain/tag.dart';

part 'src/backup_budgets.dart';
part 'src/backup_close.dart';
part 'src/backup_imports.dart';
part 'src/backup_investments.dart';
part 'src/backup_payload.dart';
part 'src/backup_tags.dart';

/// Stable failure categories, deliberately without platform/SQL/crypto details.
enum BackupError {
  invalidPassphrase,
  tooLarge,
  invalidFormat,
  unsupportedVersion,
  authenticationFailed,
  invalidData,
  storageFailure,
  databaseFailure,
}

final class BackupException implements Exception {
  const BackupException(this.code);
  final BackupError code;

  @override
  String toString() => 'BackupException(${code.name})';
}

/// Portable logical backup of schema 1. See docs/BACKUP_FORMAT.md.
///
/// Own ONE instance per database/file store in the main isolate. This instance
/// serializes its own calls only. The application MUST pause and await all other
/// readers/writers, attachment operations and garbage collection for the entire
/// export/restore. Do not invoke inside another database transaction. There is no
/// cross-instance/isolate/process lock. A restore replaces, rather than merges.
final class BackupService {
  BackupService({
    required AppDatabase database,
    required EncryptedFileStore files,
  }) : _database = database,
       _files = files;

  static const int formatVersion = 1;
  static const int pbkdf2Iterations = 210000;
  static const int minPassphraseRunes = 12;
  static const int maxPassphraseBytes = 1024;
  static const int maxPayloadBytes = 160 * 1024 * 1024;
  static const int envelopeOverheadBytes = 62;
  static const int maxBackupBytes = maxPayloadBytes + envelopeOverheadBytes;
  static const int maxTableBytes = 96 * 1024 * 1024;
  static const int maxTextBytes = 64 * 1024;
  static const int maxRows = 500000;
  static const int maxRowsPerTable = 150000;
  static const int maxAttachments = 1000;
  static const int maxAttachmentBytes = 10 * 1024 * 1024;
  static const int maxTotalAttachmentBytes = 48 * 1024 * 1024;

  /// Lexical token bound for one JSON document (adversarial-allocation guard).
  static const int maxJsonTokens = 30000000;

  static const _headerBytes = 46;
  static const _magic = [0x45, 0x4d, 0x42, 0x4b]; // EMBK
  final AppDatabase _database;
  final EncryptedFileStore _files;
  final AesGcm _cipher = AesGcm.with256bits();
  Future<void> _pending = Future<void>.value();

  Future<Uint8List> export({required String passphrase}) => _run(() async {
    final password = _password(passphrase);
    final tables = await _snapshot(_database);
    // Validate the same logical rules as restore, before reading any files.
    final payload = _Payload(tables, {});
    await _validateStaging(payload);
    var total = 0;
    for (final row in tables['attachments']!) {
      final bytes = await _files.read(row['file_id']! as String);
      total += bytes.length;
      _limit(total, maxTotalAttachmentBytes);
      _verifyAttachment(row, bytes);
      payload.attachments[row['id']! as String] = bytes;
    }
    final plaintext = _encodePayload(payload);
    final header = Uint8List(_headerBytes)
      ..setRange(0, 4, _magic)
      ..[4] = formatVersion
      ..[5] =
          1 // AES-256-GCM
      ..[6] =
          1 // PBKDF2-HMAC-SHA256
      ..[7] =
          0 // no compression/flags
      ..setRange(12, 28, secureRandomBytes(16))
      ..setRange(28, 40, _cipher.newNonce());
    ByteData.sublistView(header)
      ..setUint32(8, pbkdf2Iterations)
      ..setUint32(40, plaintext.length)
      ..setUint16(44, 1);
    final key = await _derive(password, Uint8List.sublistView(header, 12, 28));
    final box = await _cipher.encrypt(
      plaintext,
      secretKey: key,
      nonce: Uint8List.sublistView(header, 28, 40),
      aad: header,
    );
    return Uint8List(plaintext.length + envelopeOverheadBytes)
      ..setRange(0, _headerBytes, header)
      ..setRange(_headerBytes, _headerBytes + plaintext.length, box.cipherText)
      ..setRange(
        _headerBytes + plaintext.length,
        plaintext.length + envelopeOverheadBytes,
        box.mac.bytes,
      );
  });

  Future<void> restore({required Uint8List bytes, required String passphrase}) {
    // Snapshot at invocation, not after a queued operation or asynchronous KDF.
    // Reject oversized inputs before making the defensive copy.
    if (bytes.length > maxBackupBytes) {
      return Future.error(const BackupException(BackupError.tooLarge));
    }
    final snapshot = Uint8List.fromList(bytes);
    return _run(() async {
      final password = _password(passphrase);
      final plaintext = await _decrypt(snapshot, password);
      final payload = _decodePayload(plaintext);
      await _validateStaging(payload);
      // All payload, SQL and business validation completes before any file write.
      final oldFiles = (await _database.select(_database.attachments).get())
          .map((r) => r.fileId)
          .toSet();
      final staged = <String>[];
      try {
        for (final row in payload.tables['attachments']!) {
          final id = await _files.store(payload.attachments[row['id']]!);
          staged.add(id);
          row['file_id'] = id;
        }
        await _replace(
          _database,
          payload.tables,
          deleteExisting: true,
          clearPriceCacheSettings: true,
        );
      } catch (_) {
        await _cleanup(staged);
        rethrow;
      }
      // Commit is the success boundary. Cleanup is best effort and cannot make
      // the caller retry a restore which has already successfully replaced data.
      await _cleanup(oldFiles.difference(staged.toSet()));
    });
  }

  Future<void> _cleanup(Iterable<String> ids) async {
    for (final id in ids) {
      try {
        await _files.delete(id);
      } catch (_) {
        // Only encrypted unreferenced files remain. Explicit orphan collection
        // can retry later, under the same single-owner contract.
      }
    }
  }

  Future<Uint8List> _decrypt(Uint8List bytes, Uint8List password) async {
    if (bytes.length < envelopeOverheadBytes) _fail(BackupError.invalidFormat);
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _magic[i]) _fail(BackupError.invalidFormat);
    }
    if (bytes[4] != formatVersion) _fail(BackupError.unsupportedVersion);
    final data = ByteData.sublistView(bytes);
    if (bytes[5] != 1 ||
        bytes[6] != 1 ||
        bytes[7] != 0 ||
        data.getUint32(8) != pbkdf2Iterations ||
        data.getUint16(44) != 1) {
      _fail(BackupError.invalidFormat);
    }
    final length = data.getUint32(40);
    _limit(length, maxPayloadBytes);
    if (length + envelopeOverheadBytes != bytes.length) {
      _fail(BackupError.invalidFormat);
    }
    final key = await _derive(password, Uint8List.sublistView(bytes, 12, 28));
    try {
      return Uint8List.fromList(
        await _cipher.decrypt(
          SecretBox(
            Uint8List.sublistView(bytes, _headerBytes, bytes.length - 16),
            nonce: Uint8List.sublistView(bytes, 28, 40),
            mac: Mac(Uint8List.sublistView(bytes, bytes.length - 16)),
          ),
          secretKey: key,
          aad: Uint8List.sublistView(bytes, 0, _headerBytes),
        ),
      );
    } on SecretBoxAuthenticationError {
      _fail(BackupError.authenticationFailed);
    }
  }

  static Uint8List _password(String passphrase) {
    // No trim, normalization, truncation or fallback password.
    if (passphrase.length > maxPassphraseBytes ||
        passphrase.runes.length < minPassphraseRunes) {
      _fail(BackupError.invalidPassphrase);
    }
    final bytes = Uint8List.fromList(utf8.encode(passphrase));
    if (bytes.length > maxPassphraseBytes || utf8.decode(bytes) != passphrase) {
      _fail(BackupError.invalidPassphrase);
    }
    return bytes;
  }

  static Future<SecretKey> _derive(Uint8List password, Uint8List salt) =>
      Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: pbkdf2Iterations,
        bits: 256,
      ).deriveKey(secretKey: SecretKey(password), nonce: salt);

  Future<T> _run<T>(Future<T> Function() action) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    await previous;
    try {
      return await action();
    } on BackupException {
      rethrow;
    } on EncryptedFileStoreException {
      _fail(BackupError.storageFailure);
    } catch (_) {
      // No underlying exception, stack, SQL, file path, ID or content is logged
      // or attached to the public error.
      _fail(BackupError.databaseFailure);
    } finally {
      done.complete();
    }
  }
}

Never _fail(BackupError code) => throw BackupException(code);
void _require(bool condition) {
  if (!condition) _fail(BackupError.invalidData);
}

void _limit(int value, int maximum) {
  if (value > maximum) _fail(BackupError.tooLarge);
}
