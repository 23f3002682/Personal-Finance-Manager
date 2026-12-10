import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/data/source_sniffer.dart';
import 'package:expense_manager/features/imports/data/xlsx_reader.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

const _zipMagic = [0x50, 0x4B, 0x03, 0x04];

/// A stored (uncompressed) ZIP with one non-workbook entry whose total size
/// is exactly [total] bytes.
Uint8List _storedZipOfSize(int total) {
  Uint8List build(int payload) {
    final archive = Archive()
      ..addFile(
        ArchiveFile.bytes('notes.bin', Uint8List(payload))
          ..compression = CompressionType.none,
      );
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  final probe = build(1000).length;
  final bytes = build(1000 + (total - probe));
  expect(bytes.length, total, reason: 'stored ZIP size is linear in payload');
  return bytes;
}

void main() {
  const message = 'This file is a ZIP archive but not an Excel workbook.';

  test('a ZIP over the XLSX limit is called xlsx without being decoded', () {
    // Not a valid ZIP beyond the magic: decoding it would throw the
    // "not an Excel workbook" error instead.
    final bytes = Uint8List(maxXlsxFileBytes + 1)..setAll(0, _zipMagic);
    expect(sniffSource(bytes), SourceKind.xlsx);
  });

  test('intake refuses the oversized ZIP with the too-large message', () async {
    final h = await ImportRepoHarness.create();
    addTearDown(h.db.close);
    final bank = await h.createBankAccount();
    final service = ImportService(
      h.db,
      clock: h.clock,
      ids: h.ids,
      secrets: InMemorySecretStore(),
    );
    final bytes = Uint8List(maxXlsxFileBytes + 1)..setAll(0, _zipMagic);

    final result = await service.intake(
      accountId: bank.id,
      bytes: bytes,
      sourceName: 'big.xlsx',
    );

    expect(result, isA<IntakeUnsupported>());
    expect(
      (result as IntakeUnsupported).message,
      'The file is too large to import.',
    );
  });

  test('a non-workbook ZIP of exactly the limit is still decoded and refused '
      'as before', () {
    final bytes = _storedZipOfSize(maxXlsxFileBytes);
    expect(
      () => sniffSource(bytes),
      throwsA(
        isA<StatementExtractionException>().having(
          (e) => e.message,
          'message',
          message,
        ),
      ),
    );
  });

  test('a small valid XLSX is unchanged', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string('xl/workbook.xml', '<workbook/>'));
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
    expect(sniffSource(bytes), SourceKind.xlsx);
  });
}
