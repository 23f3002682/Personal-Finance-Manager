import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/app/reports/report_export.dart';
import 'package:expense_manager/app/reports/reports_screen.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/data/export_writers.dart';
import 'package:expense_manager/features/reports/domain/report_table.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'reports_harness.dart';

final _table = ReportTable(
  title: 'Synthetic',
  columns: const ['Line', 'Amount (₹)'],
  rows: [
    [const TextCell('A'), MoneyCell(const Money(12345))],
  ],
);

typedef _Shared = ({String path, String name, String mime, Uint8List bytes});

void main() {
  late Directory root;
  late ReportExporter exporter;
  late List<_Shared> shared;
  late List<bool> staleGoneAtShare;
  Object? shareError;

  Directory exportDir() => Directory(p.join(root.path, 'pfm_exports'));
  Directory plusDir() => Directory(p.join(root.path, 'share_plus'));

  File put(Directory dir, String name) {
    dir.createSync(recursive: true);
    return File(p.join(dir.path, name))..writeAsStringSync('x');
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('pfm-export-test-');
    shared = [];
    staleGoneAtShare = [];
    shareError = null;
    exporter = ReportExporter(
      cacheRoot: () async => root,
      share: (file, mime) async {
        shared.add((
          path: file.path,
          name: p.basename(file.path),
          mime: mime,
          bytes: file.readAsBytesSync(),
        ));
        staleGoneAtShare
          ..add(
            !File(p.join(exportDir().path, 'pfm-export-old.csv')).existsSync(),
          )
          ..add(
            !File(p.join(plusDir().path, 'pfm-export-old.csv')).existsSync(),
          );
        final error = shareError;
        if (error != null) throw error;
      },
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  for (final format in ExportFormat.values) {
    test('${format.name}: file exists inside share, is gone after', () async {
      final name = 'pfm-export-x.${format.extension}';
      await exporter.exportAndShare(_table, format, name);
      expect(shared, hasLength(1));
      expect(shared.single.path, p.join(root.path, 'pfm_exports', name));
      expect(shared.single.bytes, writeReport(_table, format));
      expect(shared.single.mime, format.mimeType);
      expect(File(shared.single.path).existsSync(), isFalse);
    });
  }

  test('a share error reaches the caller and the file is gone', () async {
    shareError = StateError('boom');
    await expectLater(
      exporter.exportAndShare(_table, ExportFormat.csv, 'pfm-export-x.csv'),
      throwsA(same(shareError)),
    );
    expect(shared, hasLength(1));
    expect(File(shared.single.path).existsSync(), isFalse);
    expect(exportDir().listSync(), isEmpty);
  });

  test(
    'a write that fails half way leaves no file and is not shared',
    () async {
      final failing = ReportExporter(
        cacheRoot: () async => root,
        share: (file, mime) async => shared.add((
          path: file.path,
          name: p.basename(file.path),
          mime: mime,
          bytes: Uint8List(0),
        )),
        write: (file, bytes) async {
          // Storage full: some bytes landed, then the write failed.
          await file.writeAsBytes(bytes.take(3).toList(), flush: true);
          throw const FileSystemException('No space left on device');
        },
      );
      await expectLater(
        failing.exportAndShare(_table, ExportFormat.csv, 'pfm-export-x.csv'),
        throwsA(isA<FileSystemException>()),
      );
      expect(shared, isEmpty);
      expect(exportDir().listSync(), isEmpty);
    },
  );

  group('ReportsScreen export button', () {
    late ReportsHarness h;
    late int shareCalls;
    late Completer<void> gate;

    setUp(() async {
      h = await ReportsHarness.create();
      shareCalls = 0;
      gate = Completer<void>();
    });
    tearDown(() => h.dispose());

    testWidgets('a second tap while exporting starts nothing', (tester) async {
      final slow = ReportExporter(
        cacheRoot: () async => root,
        share: (file, mime) async {
          shareCalls++;
          await gate.future;
        },
      );
      await h.pump(
        tester,
        const ReportsScreen(),
        overrides: [reportExporterProvider.overrideWithValue(slow)],
      );
      Future<void> pumpReal() async {
        for (var i = 0; i < 25 && shareCalls == 0; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
      }

      await tester.tap(find.byTooltip('Export report'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Export'));
      await tester.pumpAndSettle();
      await pumpReal();
      expect(shareCalls, 1);

      final button = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.ios_share),
      );
      expect(button.onPressed, isNull);
      await tester.tap(find.byTooltip('Export report'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Export'), findsNothing);
      expect(shareCalls, 1);

      gate.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      final after = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.ios_share),
      );
      expect(after.onPressed, isNotNull);
    });
  });

  for (final (name, format) in [
    ('x.csv', ExportFormat.csv),
    ('pfm-export-a/b.csv', ExportFormat.csv),
    (r'pfm-export-a\b.csv', ExportFormat.csv),
    ('pfm-export-..x.csv', ExportFormat.csv),
    ('pfm-export-a.xlsx', ExportFormat.csv),
  ]) {
    test('invalid name $name is refused before anything happens', () async {
      put(exportDir(), 'pfm-export-old.csv');
      await expectLater(
        exporter.exportAndShare(_table, format, name),
        throwsArgumentError,
      );
      expect(shared, isEmpty);
      // Not even the clean-up ran.
      expect(exportDir().listSync().map((e) => p.basename(e.path)), [
        'pfm-export-old.csv',
      ]);
    });
  }

  test(
    'stale exports are removed before sharing; other files survive',
    () async {
      put(exportDir(), 'pfm-export-old.csv');
      put(plusDir(), 'pfm-export-old.csv');
      put(plusDir(), 'other.pdf');
      put(exportDir(), 'keep.txt');
      await exporter.exportAndShare(
        _table,
        ExportFormat.csv,
        'pfm-export-x.csv',
      );
      expect(staleGoneAtShare, [true, true]);
      expect(File(p.join(plusDir().path, 'other.pdf')).existsSync(), isTrue);
      expect(File(p.join(exportDir().path, 'keep.txt')).existsSync(), isTrue);
    },
  );

  test(
    'share_plus copy of this export is left alone by exportAndShare',
    () async {
      final copy = File(p.join(plusDir().path, 'pfm-export-x.csv'));
      ReportExporter withCopy() => ReportExporter(
        cacheRoot: () async => root,
        share: (file, mime) async {
          plusDir().createSync(recursive: true);
          copy.writeAsStringSync('copy');
        },
      );
      await withCopy().exportAndShare(
        _table,
        ExportFormat.csv,
        'pfm-export-x.csv',
      );
      expect(copy.existsSync(), isTrue);
      await exporter.cleanUp();
      expect(copy.existsSync(), isFalse);
    },
  );

  group('cleanUp', () {
    test('missing folders: completes', () async {
      await exporter.cleanUp();
    });

    test('cacheRoot throwing: completes normally', () async {
      final broken = ReportExporter(
        cacheRoot: () async => throw StateError('no plugin'),
        share: (_, _) async {},
      );
      await broken.cleanUp();
    });

    test(
      'a sub-folder named like an export is untouched; twice is fine',
      () async {
        final dir = Directory(p.join(exportDir().path, 'pfm-export-dir'))
          ..createSync(recursive: true);
        File(p.join(dir.path, 'pfm-export-inner.csv')).writeAsStringSync('x');
        put(exportDir(), 'pfm-export-old.csv');
        await exporter.cleanUp();
        await exporter.cleanUp();
        expect(dir.existsSync(), isTrue);
        expect(
          File(p.join(dir.path, 'pfm-export-inner.csv')).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(exportDir().path, 'pfm-export-old.csv')).existsSync(),
          isFalse,
        );
        expect(exportDir().existsSync(), isTrue);
      },
    );
  });
}
