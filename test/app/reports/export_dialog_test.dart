import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/app/reports/report_export.dart';
import 'package:expense_manager/app/reports/reports_screen.dart';
import 'package:expense_manager/features/imports/data/sheet_readers.dart';
import 'package:expense_manager/features/reports/data/export_writers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'reports_harness.dart';

typedef _Shared = ({String name, String mime, Uint8List bytes});

const _warning =
    'This file is not encrypted. Anyone who can open it can read these '
    'figures. Share it only with apps and people you trust.';

void main() {
  late ReportsHarness h;
  late Directory root;
  late List<_Shared> shared;
  late bool failShare;

  setUp(() async {
    h = await ReportsHarness.create();
    root = Directory.systemTemp.createTempSync('pfm-export-ui-');
    shared = [];
    failShare = false;
  });
  tearDown(() async {
    await h.dispose();
    root.deleteSync(recursive: true);
  });

  ReportExporter exporter() => ReportExporter(
    cacheRoot: () async => root,
    share: (file, mime) async {
      shared.add((
        name: p.basename(file.path),
        mime: mime,
        bytes: file.readAsBytesSync(),
      ));
      if (failShare) throw StateError('boom /secret/path');
    },
  );

  // Real file I/O needs real time; the tester only pumps frames.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> openDialog(WidgetTester tester, Size size) async {
    await h.pump(
      tester,
      const ReportsScreen(),
      size: size,
      overrides: [reportExporterProvider.overrideWithValue(exporter())],
    );
    await tester.tap(find.byTooltip('Export report'));
    await tester.pumpAndSettle();
  }

  for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
    group(name, () {
      testWidgets('the dialog warns and offers four reports and two formats', (
        tester,
      ) async {
        await openDialog(tester, size);
        expect(find.text('Export report'), findsWidgets);
        expect(find.text(_warning), findsOneWidget);
        expect(find.byIcon(Icons.lock_open), findsOneWidget);
        expect(find.byType(ChoiceChip), findsNWidgets(4));
        for (final r in ExportReport.values) {
          expect(find.widgetWithText(ChoiceChip, r.label), findsOneWidget);
        }
        expect(find.text('CSV'), findsOneWidget);
        expect(find.text('XLSX'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('Cancel never shares', (tester) async {
        await openDialog(tester, size);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text(_warning), findsNothing);
        expect(shared, isEmpty);
      });

      testWidgets('defaults share Income & Expenditure as CSV', (tester) async {
        await openDialog(tester, size);
        await tester.tap(find.widgetWithText(FilledButton, 'Export'));
        await settle(tester, () => shared.isNotEmpty);
        expect(shared, hasLength(1));
        final one = shared.single;
        expect(
          one.name,
          'pfm-export-income-expenditure-2026-11-01_2026-11-30.csv',
        );
        expect(one.mime, 'text/csv');
        expect(one.bytes.take(3), [0xEF, 0xBB, 0xBF]);
        expect(
          String.fromCharCodes(one.bytes.skip(3)),
          startsWith('Income & Expenditure'),
        );
        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('Cash flow as XLSX', (tester) async {
        await openDialog(tester, size);
        await tester.tap(find.widgetWithText(ChoiceChip, 'Cash flow'));
        await tester.tap(find.text('XLSX'));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Export'));
        await settle(tester, () => shared.isNotEmpty);
        expect(shared, hasLength(1));
        final one = shared.single;
        expect(one.name, 'pfm-export-cash-flow-2026-11-01_2026-11-30.xlsx');
        expect(one.mime, ExportFormat.xlsx.mimeType);
        final cells = readXlsx(one.bytes).rows.expand((r) => r);
        expect(cells, contains('Closing cash'));
      });

      testWidgets('a failing share shows fixed copy and leaves no file', (
        tester,
      ) async {
        failShare = true;
        await openDialog(tester, size);
        await tester.tap(find.widgetWithText(FilledButton, 'Export'));
        await settle(tester, () => shared.isNotEmpty);
        await settle(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
        expect(find.text('Could not export this report.'), findsOneWidget);
        expect(find.textContaining('secret'), findsNothing);
        final left = Directory(p.join(root.path, 'pfm_exports'));
        expect(left.existsSync() ? left.listSync() : const [], isEmpty);
      });
    });
  }
}
