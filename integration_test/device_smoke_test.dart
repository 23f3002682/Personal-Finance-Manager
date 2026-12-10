// On-device smoke test (TASK-013): PDFium, encrypted SQLite, Keystore/Keychain.
// Device tests install com.sahdev.pfm.dev (D-024), so they cannot reach the real app's data.
// ALWAYS run with --no-uninstall:
//   flutter test integration_test/device_smoke_test.dart -d <device> --no-uninstall
// Without it, `flutter test` uninstalls the app afterwards, which deletes the
// dev database and its keys. Make a fresh .embk backup first anyway.
import 'dart:convert';
import 'dart:io';

import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/database/database_opener.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../test/helpers/synthetic_pdf.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await pdfrxFlutterInitialize();
  });

  test('PDF text extracts on device', () async {
    final bytes = await buildSyntheticBankStatement(kSyntheticRows);
    final doc = await const PdfTextExtractor().extract(
      bytes,
      sourceName: 'synthetic.pdf',
    );

    expect(doc.pages, hasLength(1));
    expect(doc.hasTextLayer, isTrue);

    final texts = doc.allLines.map((l) => l.text).toList();
    expect(texts.first, contains('SAMPLE BANK LIMITED'));
    final headerLine = doc.allLines.firstWhere(
      (l) => l.text.contains('Description'),
    );
    expect(headerLine.text, 'Date Description Ref No Debit Credit Balance');

    // Header words are ordered left to right at the expected x positions.
    final xs = headerLine.words.map((w) => w.left).toList();
    expect(xs, orderedEquals([...xs]..sort()));
    final debitWord = headerLine.words.firstWhere((w) => w.text == 'Debit');
    expect((debitWord.left - SyntheticColumns.debit).abs(), lessThan(3));

    // A data row keeps its column cells apart.
    final groceryLine = doc.allLines.firstWhere(
      (l) => l.text.contains('GROCERY MART'),
    );
    expect(groceryLine.text, contains('02/04/2025'));
    expect(groceryLine.text, contains('1,250.50'));
    expect(groceryLine.text, contains('8,749.50'));
  });

  test('database file is encrypted and needs its key', () async {
    final dir = await Directory.systemTemp.createTemp('pfm_smoke_');
    AppDatabase? openDb;
    addTearDown(() async {
      await openDb?.close();
      openDb = null;
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final keys = InMemoryKeyStore();
    final file = File(p.join(dir.path, 'smoke.db'));

    final db = await AppDatabaseOpener.open(file: file, keyStore: keys);
    openDb = db;
    final schemaRow = await db
        .customSelect('SELECT count(*) AS n FROM sqlite_master')
        .getSingle();
    expect(schemaRow.read<int>('n'), greaterThan(0));
    await db.close();
    openDb = null;

    final bytes = await file.readAsBytes();
    expect(bytes.length, greaterThanOrEqualTo(4096));
    expect(
      bytes.sublist(0, 16),
      isNot(equals(utf8.encode('SQLite format 3\u0000'))),
    );
    final decoded = latin1.decode(bytes);
    expect(decoded, isNot(contains('CREATE TABLE')));
    expect(decoded, isNot(contains('sqlite_master')));

    final reopened = await AppDatabaseOpener.open(file: file, keyStore: keys);
    openDb = reopened;
    final ping = await reopened.customSelect('SELECT 1 AS ok').getSingle();
    expect(ping.read<int>('ok'), 1);
    await reopened.close();
    openDb = null;

    final other = InMemoryKeyStore();
    await other.create(KeyNames.database);
    await expectLater(
      AppDatabaseOpener.open(file: file, keyStore: other),
      throwsA(isA<DatabaseOpenException>()),
    );

    final empty = InMemoryKeyStore();
    await expectLater(
      AppDatabaseOpener.open(file: file, keyStore: empty),
      throwsA(isA<DatabaseOpenException>()),
    );
    expect(await empty.read(KeyNames.database), isNull);
  });

  test('Keystore-backed SecureKeyStore round-trips a key', () async {
    final store = SecureKeyStore();
    const probe = 'device_smoke_probe_v1';
    await store.delete(probe);
    addTearDown(() => store.delete(probe));

    final created = await store.create(probe);
    expect(created, hasLength(32));
    expect(await store.read(probe), equals(created));

    await expectLater(store.create(probe), throwsStateError);

    await store.delete(probe);
    expect(await store.read(probe), isNull);
  });
}
