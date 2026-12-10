// Generates the committed synthetic encrypted fixture database used by
// test/database/cipher_config_test.dart to guard against SQLite3MultipleCiphers
// default-cipher or parameter changes across package upgrades (D-037).
//
//   dart run tool/make_cipher_fixture.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/core/database/cipher_config.dart';
import 'package:sqlite3/sqlite3.dart';

// Test-only synthetic key (bytes 0..31); never use as a real database key.
final String _syntheticTestKey = base64Encode(
  Uint8List.fromList(List<int>.generate(32, (i) => i)),
);

void main() {
  final file = File('test/fixtures/synthetic/cipher_v1.sqlite3mc');
  if (file.existsSync()) {
    file.deleteSync();
  }
  file.parent.createSync(recursive: true);

  final db = sqlite3.open(file.path);
  try {
    applyLedgerCipher(db, _syntheticTestKey);
    db.execute('CREATE TABLE probe (id INTEGER PRIMARY KEY, v TEXT NOT NULL)');
    db.execute("INSERT INTO probe (v) VALUES ('cipher-fixture-v1')");
  } finally {
    db.close();
  }

  stdout.writeln('Wrote ${file.path} (${file.lengthSync()} bytes)');
}
