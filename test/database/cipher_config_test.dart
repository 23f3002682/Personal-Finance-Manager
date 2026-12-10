import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/core/database/cipher_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;

  // Test-only synthetic keys; never real database keys.
  final syntheticKey = base64Encode(
    Uint8List.fromList(List<int>.generate(32, (i) => i)),
  );
  final wrongKey = base64Encode(
    Uint8List.fromList(List<int>.generate(32, (i) => 255 - i)),
  );

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cipher_config_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test("today's library default is the pinned cipher", () {
    expect(LedgerCipher.name, 'chacha20');
    final db = sqlite3.openInMemory();
    addTearDown(db.close);

    final result = db.select('PRAGMA cipher');
    expect(result, isNotEmpty);
    expect(result.rows.first.first, LedgerCipher.name);
  });

  test('the committed fixture opens with the pinned settings', () {
    final copy = File('test/fixtures/synthetic/cipher_v1.sqlite3mc')
        .copySync('${tempDir.path}/fixture_copy.sqlite3mc');
    final db = sqlite3.open(copy.path);
    addTearDown(db.close);

    applyLedgerCipher(db, syntheticKey);
    final rows = db.select('SELECT v FROM probe');
    expect(rows.rows.single.single, 'cipher-fixture-v1');
  });

  test('the fixture rejects a wrong key', () {
    final copy = File('test/fixtures/synthetic/cipher_v1.sqlite3mc')
        .copySync('${tempDir.path}/fixture_wrong_key.sqlite3mc');
    final db = sqlite3.open(copy.path);
    addTearDown(db.close);

    applyLedgerCipher(db, wrongKey);
    expect(
      () => db.select('SELECT v FROM probe'),
      throwsA(isA<SqliteException>()),
    );
  });

  test('a new database reports the pinned settings', () {
    final path = '${tempDir.path}/new_pinned.sqlite3mc';

    final writer = sqlite3.open(path);
    try {
      applyLedgerCipher(writer, syntheticKey);
      writer.execute('CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)');
      writer.execute("INSERT INTO t (v) VALUES ('pinned-value')");
    } finally {
      writer.close();
    }

    final header = File(path).readAsBytesSync().take(16).toList();
    expect(header, isNot(equals(utf8.encode('SQLite format 3\u0000'))));

    final reader = sqlite3.open(path);
    addTearDown(reader.close);
    applyLedgerCipher(reader, syntheticKey);
    expect(reader.select('SELECT v FROM t').rows.single.single, 'pinned-value');
    expect(
      reader.select('PRAGMA cipher').rows.single.single,
      LedgerCipher.name,
    );
  });
}
