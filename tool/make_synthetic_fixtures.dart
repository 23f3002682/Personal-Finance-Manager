// Writes the synthetic (invented-data) PDF fixtures used by tests.
//
//   dart run tool/make_synthetic_fixtures.dart
//   python tools/make_encrypted_fixture.py     # then creates the encrypted copy
//
// Generated files are committed so tests do not depend on this script.
import 'dart:io';

import '../test/helpers/synthetic_pdf.dart';

Future<void> main() async {
  final dir = Directory('test/fixtures/synthetic')..createSync(recursive: true);
  final bytes = await buildSyntheticBankStatement(kSyntheticRows);
  File('${dir.path}/bank_basic.pdf').writeAsBytesSync(bytes);
  stdout.writeln('Wrote ${dir.path}/bank_basic.pdf (${bytes.length} bytes)');
}
