import 'dart:async';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/files/encrypted_file_store.dart';

/// Encrypted receipts attached to ledger entries. Own one service per database/store.
/// File-before-DB writes can leave an encrypted orphan after a process crash,
/// but never commit a link to a file that has not been written successfully.
final class AttachmentService {
  AttachmentService({
    required this.database,
    required this.files,
    required this.clock,
    required this.ids,
  });

  final AppDatabase database;
  final EncryptedFileStore files;
  final Clock clock;
  final IdGenerator ids;
  Future<void> _pending = Future<void>.value();

  Future<Attachment> attach({
    required Uint8List bytes,
    required String displayName,
    required String mediaType,
    required String ledgerEntryId,
  }) {
    if (bytes.length > EncryptedFileStore.maxPlaintextBytes) {
      return Future.error(
        const EncryptedFileStoreException(EncryptedFileStoreError.tooLarge),
      );
    }
    final snapshot = Uint8List.fromList(bytes);
    return _run(() async {
      if (displayName.trim().isEmpty || mediaType.trim().isEmpty) {
        throw ArgumentError('Attachment name and media type are required.');
      }
      // Do not allow platform paths to leak into portable attachment metadata.
      final safeName = displayName.replaceAll('\\', '/').split('/').last.trim();
      if (safeName.isEmpty) throw ArgumentError('A file name is required.');
      final digest = crypto.sha256.convert(snapshot).toString();
      String? newFile;
      try {
        return await database.transaction(() async {
          final existing = await (database.select(
            database.attachments,
          )..where((t) => t.sha256.equals(digest))).getSingleOrNull();
          late final Attachment attachment;
          if (existing != null) {
            // Verify an existing deduped file is still available and authentic.
            final stored = await files.read(existing.fileId);
            if (stored.length != existing.sizeBytes ||
                crypto.sha256.convert(stored).toString() != existing.sha256) {
              throw StateError(
                'Attachment metadata does not match authenticated content.',
              );
            }
            attachment = existing;
          } else {
            newFile = await files.store(snapshot);
            attachment = Attachment(
              id: ids.newId(),
              fileId: newFile!,
              sha256: digest,
              displayName: safeName,
              mediaType: mediaType.trim(),
              sizeBytes: snapshot.length,
              createdAt: clock.nowUtc().toIso8601String(),
            );
            await database
                .into(database.attachments)
                .insert(
                  AttachmentsCompanion.insert(
                    id: attachment.id,
                    fileId: attachment.fileId,
                    sha256: attachment.sha256,
                    displayName: attachment.displayName,
                    mediaType: attachment.mediaType,
                    sizeBytes: attachment.sizeBytes,
                    createdAt: attachment.createdAt,
                  ),
                );
          }
          // Reattaching the same bytes to the same target is idempotent.
          final links = database.select(database.attachmentLinks)
            ..where((t) => t.attachmentId.equals(attachment.id));
          links.where((t) => t.ledgerEntryId.equals(ledgerEntryId));
          if (await links.getSingleOrNull() == null) {
            await database
                .into(database.attachmentLinks)
                .insert(
                  AttachmentLinksCompanion.insert(
                    id: ids.newId(),
                    attachmentId: attachment.id,
                    ledgerEntryId: ledgerEntryId,
                  ),
                );
          }
          return attachment;
        });
      } catch (_) {
        if (newFile != null) {
          // A cleanup failure leaves only encrypted orphan bytes; preserve the
          // original failure, and allow explicit garbage collection later.
          try {
            await files.delete(newFile!);
          } catch (_) {
            /* retry via collectOrphans */
          }
        }
        rethrow;
      }
    });
  }

  Future<List<Attachment>> forEntry(String entryId) async {
    final query = database.select(database.attachments).join([
      innerJoin(
        database.attachmentLinks,
        database.attachmentLinks.attachmentId.equalsExp(
          database.attachments.id,
        ),
      ),
    ])..where(database.attachmentLinks.ledgerEntryId.equals(entryId));
    return (await query.get())
        .map((r) => r.readTable(database.attachments))
        .toList();
  }

  Future<Uint8List> read(String attachmentId) => _run(() async {
    final row = await (database.select(
      database.attachments,
    )..where((t) => t.id.equals(attachmentId))).getSingle();
    final bytes = await files.read(row.fileId);
    if (crypto.sha256.convert(bytes).toString() != row.sha256 ||
        bytes.length != row.sizeBytes) {
      throw StateError(
        'Attachment metadata does not match authenticated content.',
      );
    }
    return bytes;
  });

  /// Removing a link never removes a receipt still linked elsewhere.
  /// Unused records/files are removed explicitly by collectOrphans().
  Future<void> removeLink(String linkId) => _run(() async {
    await (database.delete(
      database.attachmentLinks,
    )..where((t) => t.id.equals(linkId))).go();
  });

  Future<void> removeFromEntry({
    required String attachmentId,
    required String entryId,
  }) => _run(() async {
    await (database.delete(database.attachmentLinks)..where(
          (t) =>
              t.attachmentId.equals(attachmentId) &
              t.ledgerEntryId.equals(entryId),
        ))
        .go();
  });

  Future<EncryptedFileUsage> storageUsage() => files.storageUsage();

  /// Run only with the app's single attachment owner. Metadata is removed
  /// first; failures/crashes can leave encrypted files but not dangling links.
  Future<int> collectOrphans() => _run(() async {
    final all = await database.select(database.attachments).get();
    final links = await database.select(database.attachmentLinks).get();
    final referenced = links.map((r) => r.attachmentId).toSet();
    final unused = all.where((r) => !referenced.contains(r.id)).toList();
    await database.transaction(() async {
      for (final row in unused) {
        await (database.delete(
          database.attachments,
        )..where((t) => t.id.equals(row.id))).go();
      }
    });
    final retained = all
        .where((r) => referenced.contains(r.id))
        .map((r) => r.fileId)
        .toSet();
    var removed = 0;
    for (final file in await files.list()) {
      if (!retained.contains(file.id) && await files.delete(file.id)) removed++;
    }
    return removed;
  });

  Future<T> _run<T>(Future<T> Function() action) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      await previous;
      return await action();
    } finally {
      done.complete();
    }
  }
}
