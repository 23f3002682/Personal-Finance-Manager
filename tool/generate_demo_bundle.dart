// Writes the Demo Kit (D-063 a). Run explicitly; it is not under test/, so
// check.ps1 never runs it:
//
//   flutter test tool/generate_demo_bundle.dart --dart-define=DEMO_OUT=<empty folder outside the repo>
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'demo_bundle/demo_bundle.dart';

void main() {
  test('writes the Demo Kit', () async {
    const out = String.fromEnvironment('DEMO_OUT');
    if (out.isEmpty) {
      fail('Pass --dart-define=DEMO_OUT=<empty folder outside the project>.');
    }
    final bundle = await writeDemoBundle(Directory(out));
    for (final f in [bundle.backup, bundle.csv, bundle.pdf, bundle.readme]) {
      stdout.writeln('Wrote ${f.uri.pathSegments.last}');
    }
    stdout.writeln('Statement month: ${bundle.statementMonth.toIso()}');
    for (final e in bundle.rowCounts.entries) {
      stdout.writeln('rows ${e.key}: ${e.value}');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
