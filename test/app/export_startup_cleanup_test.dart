import 'dart:io';

import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/expense_app.dart';
import 'package:expense_manager/app/incoming_files.dart';
import 'package:expense_manager/app/reports/report_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'reports/reports_harness.dart';

void main() {
  late ReportsHarness h;
  late Directory root;

  setUp(() async {
    h = await ReportsHarness.create();
    root = Directory.systemTemp.createTempSync('pfm-export-start-');
  });
  tearDown(() async {
    await h.dispose();
    root.deleteSync(recursive: true);
  });

  testWidgets('starting the app deletes stale exports in both folders', (
    tester,
  ) async {
    final stale = [
      File(p.join(root.path, 'pfm_exports', 'pfm-export-old.csv')),
      File(p.join(root.path, 'share_plus', 'pfm-export-old.csv')),
    ];
    final keep = File(p.join(root.path, 'share_plus', 'other.pdf'));
    await tester.runAsync(() async {
      for (final f in [...stale, keep]) {
        await f.create(recursive: true);
      }
    });
    tester.view.physicalSize = phoneSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...(h.base.app(const SizedBox()) as ProviderScope).overrides,
          incomingFilesProvider.overrideWithValue(const NoIncomingFiles()),
          reportExporterProvider.overrideWithValue(
            ReportExporter(cacheRoot: () async => root, share: (_, _) async {}),
          ),
        ],
        child: const ExpenseApp(),
      ),
    );
    await tester.pumpAndSettle();
    // The clean-up does real file I/O started in the test's fake-async zone:
    // give it real time, and frames to run its continuations.
    for (var i = 0; i < 50 && stale.any((f) => f.existsSync()); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(stale.map((f) => f.existsSync()), [false, false]);
    expect(keep.existsSync(), isTrue);
  });
}
