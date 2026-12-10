import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import '../core/files/encrypted_file_store.dart';
import '../features/backup/backup_service.dart';

class PickedDocument {
  PickedDocument({
    required this.name,
    required this.bytes,
    required this.mediaType,
  });
  final String name;
  final Uint8List bytes;
  final String mediaType;
}

/// Small platform seam for widget tests; no cloud/file server is involved.
class AppFiles {
  Future<PickedDocument?> pickReceipt({bool camera = false}) async {
    if (camera) {
      final image = await ImagePicker().pickImage(source: ImageSource.camera);
      if (image == null) return null;
      return PickedDocument(
        name: image.name,
        bytes: await _bounded(
          image.openRead(),
          EncryptedFileStore.maxPlaintextBytes,
        ),
        mediaType: _mediaType(image.name),
      );
    }
    return _pick([
      'jpg',
      'jpeg',
      'png',
      'webp',
      'pdf',
    ], EncryptedFileStore.maxPlaintextBytes);
  }

  Future<PickedDocument?> pickBackup() =>
      _pick(['embk'], BackupService.maxBackupBytes);

  Future<PickedDocument?> pickStatement() => _pick(const [
    'csv',
    'xlsx',
    'xls',
    'tsv',
    'txt',
    'pdf',
  ], 30 * 1024 * 1024);

  Future<bool> saveBackup(Uint8List bytes) async {
    final path = await FilePicker.saveFile(
      dialogTitle: 'Save encrypted backup',
      fileName: 'personal-finance-manager.embk',
      type: FileType.custom,
      allowedExtensions: ['embk'],
      bytes: bytes,
    );
    if (path == null) return false;

    return true;
  }

  Future<PickedDocument?> _pick(List<String> extensions, int maximum) async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (file == null) return null;
    final length = file.lengthSync() ?? await file.length();
    if (length != null && length > maximum) {
      throw StateError('Selected file is too large.');
    }
    final stream = file.readAsByteStream();
    return PickedDocument(
      name: file.name,
      bytes: await _bounded(stream, maximum),
      mediaType: _mediaType(file.name),
    );
  }

  Future<Uint8List> _bounded(Stream<List<int>> stream, int maximum) async {
    final result = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (chunk.length > maximum - result.length) {
        throw StateError('Selected file is too large.');
      }
      result.add(chunk);
    }
    return result.takeBytes();
  }

  String _mediaType(String name) =>
      switch (name.split('.').last.toLowerCase()) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        'webp' => 'image/webp',
        'pdf' => 'application/pdf',
        _ => 'application/octet-stream',
      };
}
