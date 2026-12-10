// Phase 0 spike (P0-20): prove SQLite3MultipleCiphers is bundled and behaves
// as an encrypted database: correct key reads, wrong key fails, file is not
// plain SQLite on disk.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('enc_db_spike');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('the encrypted SQLite variant (cipher pragma) is available', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    final result = db.select('PRAGMA cipher;');
    expect(result, isNotEmpty, reason: 'sqlite3mc is not linked');
  });

  test('correct key reads back data; wrong key cannot read', () {
    final path = '${tempDir.path}/spike.db';
    const key = 'correct horse battery staple';

    final writer = sqlite3.open(path);
    writer.execute("PRAGMA key = '$key';");
    writer.execute('CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT);');
    writer.execute("INSERT INTO t (v) VALUES ('secret-value');");
    writer.close();

    // File must not start with the plain SQLite header.
    final raf = File(path).openSync();
    final header = raf.readSync(16);
    raf.closeSync();
    final plainHeader = Uint8List.fromList('SQLite format 3\u0000'.codeUnits);
    expect(header, isNot(equals(plainHeader)));

    final good = sqlite3.open(path);
    good.execute("PRAGMA key = '$key';");
    expect(good.select('SELECT v FROM t').single['v'], 'secret-value');
    good.close();

    final bad = sqlite3.open(path);
    bad.execute("PRAGMA key = 'wrong key';");
    expect(
      () => bad.select('SELECT v FROM t'),
      throwsA(isA<SqliteException>()),
    );
    bad.close();

    final none = sqlite3.open(path);
    expect(
      () => none.select('SELECT v FROM t'),
      throwsA(isA<SqliteException>()),
    );
    none.close();
  });
}
