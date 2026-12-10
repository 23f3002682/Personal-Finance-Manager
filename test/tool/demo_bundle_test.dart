import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/csv_mapping.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/imports/parsing/mapped_sheet_parser.dart';
import 'package:expense_manager/features/imports/parsing/sheet_table.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../../tool/demo_bundle/demo_bundle.dart';
import '../helpers/synthetic_pdf.dart';

void main() {
  final temps = <Directory>[];
  late Directory root;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await pdfrxInitialize();
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('demo-bundle-test-');
    temps.add(root);
  });

  tearDown(() async {
    for (final d in temps) {
      if (d.existsSync()) await d.delete(recursive: true);
    }
    temps.clear();
  });

  test(
    'backup restores cleanly and the statement continues the bank balance',
    () async {
      final work = Directory(p.join(root.path, 'pfm-demo-work'));
      final bundle = await writeDemoBundle(
        Directory(p.join(root.path, 'kit')),
        workDir: work,
      );
      final counts = bundle.rowCounts;
      expect(counts['ledger_entries'], greaterThanOrEqualTo(15000));
      expect(counts['budgets'], demoMonths * 4 + 9);
      expect(counts['holdings'], 8);
      expect(counts['tags'], 7);

      final target = await _Side.create(root);
      addTearDown(target.db.close);
      await target.service.restore(
        bytes: await bundle.backup.readAsBytes(),
        passphrase: demoPassphrase,
      );
      for (final table in target.db.allTables) {
        final name = table.actualTableName;
        final n = await _count(target.db, name);
        expect(n, name == 'prices' ? 0 : counts[name], reason: name);
      }

      final from = bundle.statementMonth.firstDay;
      final balances = await ReportQueries(target.db)
          .balances(ReportPeriod.custom(from, from.addDays(4)));
      final bank = balances.firstWhere((b) => b.accountId == 'syn-bank');
      expect(bank.opening, bundle.statementOpening);
      expect(bank.closing, bundle.statementOpening);

      // Realistic balances after 5+ years (Tab S8+ walkthrough DEMO-1).
      Money closing(String id) =>
          balances.firstWhere((b) => b.accountId == id).closing;
      expect(closing('syn-bank').isPositive, isTrue, reason: 'bank');
      expect(closing('syn-cash').isNegative, isFalse, reason: 'cash');
      final card = closing('syn-card');
      expect(card.isPositive, isFalse, reason: 'card is never in credit');
      expect(card.paise, greaterThan(-10000000), reason: 'card < 1 lakh due');
      expect(closing('syn-loan').isNegative, isTrue, reason: 'loan still due');
      final year =
          await ReportService(
            queries: ReportQueries(target.db),
            imports: ImportRepository(
              target.db,
              clock: FixedClock(DateTime.utc(2026, 12, 10)),
              ids: SequentialIdGenerator(),
            ),
            clock: FixedClock(DateTime.utc(2026, 12, 10)),
          ).incomeExpenditure(
            ReportPeriod.financialYear(
              FinancialYear(startYear: 2025, startMonth: 4),
            ),
          );
      expect(year.expenditure.paise, lessThan(year.income.paise));

      final lines = (await bundle.csv.readAsString()).split('\n');
      final first = lines[1].split(',');
      expect(first.last, _text(bundle.statementOpening - const Money(125050)));
      expect(bundle.csv.path, endsWith('${bundle.statementMonth.toIso()}.csv'));
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );

  test('wrong passphrase fails and leaves the target unchanged', () async {
    final bundle = await writeDemoBundle(
      Directory(p.join(root.path, 'kit')),
      months: 2,
    );
    final target = await _Side.create(root);
    addTearDown(target.db.close);
    final before = await _count(target.db, 'ledger_entries');
    await expectLater(
      target.service.restore(
        bytes: await bundle.backup.readAsBytes(),
        passphrase: 'not the demo passphrase',
      ),
      throwsA(
        isA<BackupException>().having(
          (e) => e.code,
          'code',
          BackupError.authenticationFailed,
        ),
      ),
    );
    expect(await _count(target.db, 'ledger_entries'), before);
  }, timeout: const Timeout(Duration(minutes: 6)));

  group('demoStatementRows', () {
    test('balances and dates for opening 1,000.00', () {
      final rows = demoStatementRows(
        from: LocalDate(2026, 12, 1),
        opening: Money.fromRupees(1000),
      );
      expect(rows.map((r) => r.balance), [
        '-250.50',
        '149749.50',
        '149329.50',
        '139329.50',
        '134329.50',
        '134579.50',
      ]);
      expect(rows.map((r) => r.date), [
        '01/12/2026',
        '01/12/2026',
        '02/12/2026',
        '03/12/2026',
        '04/12/2026',
        '05/12/2026',
      ]);
      expect(rows[0].debit, '1250.50');
      expect(rows[0].credit, '');
      expect(rows[1].credit, '150000.00');
      expect(rows[1].debit, '');
      expect(rows[0].reference, 'UPIDEMO0001');
      expect(rows[5].description, 'SYNTH INTEREST CREDIT');
    });

    test('month-end boundaries incl. leap year', () {
      final plain = demoStatementRows(
        from: LocalDate(2026, 2, 26),
        opening: Money.zero,
      );
      expect(plain.last.date, '02/03/2026');
      final leap = demoStatementRows(
        from: LocalDate(2028, 2, 26),
        opening: Money.zero,
      );
      expect(leap.last.date, '01/03/2028');
    });

    test('zero and negative openings', () {
      final zero = demoStatementRows(
        from: LocalDate(2026, 12, 1),
        opening: Money.zero,
      );
      expect(zero.first.balance, '-1250.50');
      final negative = demoStatementRows(
        from: LocalDate(2026, 12, 1),
        opening: Money.fromRupees(-1000),
      );
      expect(negative.first.balance, '-2250.50');
      expect(negative.every((r) => r.balance.isNotEmpty), isTrue);
    });
  });

  test('demoStatementCsv exact text', () {
    final csv = demoStatementCsv(const [
      SyntheticRow(
        '01/12/2026',
        'A',
        reference: 'R1',
        debit: '1.00',
        balance: '9.00',
      ),
      SyntheticRow(
        '02/12/2026',
        'B',
        reference: 'R2',
        credit: '2.00',
        balance: '11.00',
      ),
    ]);
    expect(
      csv,
      'Date,Narration,Reference,Debit,Credit,Balance\n'
      '01/12/2026,A,R1,1.00,,9.00\n'
      '02/12/2026,B,R2,,2.00,11.00\n',
    );
  });

  test('output guard: non-empty folder is refused and untouched', () async {
    final out = Directory(p.join(root.path, 'full'))..createSync();
    final existing = File(p.join(out.path, 'keep.txt'))..writeAsStringSync('x');
    await expectLater(writeDemoBundle(out, months: 1), throwsArgumentError);
    expect(existing.readAsStringSync(), 'x');
    expect(out.listSync(), hasLength(1));
  });

  test('output guard: folder inside the project is refused', () async {
    final out = Directory(p.join(Directory.current.path, 'demo-guard-check'));
    await expectLater(writeDemoBundle(out, months: 1), throwsArgumentError);
    expect(out.existsSync(), isFalse);
    await expectLater(
      writeDemoBundle(Directory.current, months: 1),
      throwsArgumentError,
    );
  });

  test('output guard: an existing regular file is refused untouched', () async {
    final file = File(p.join(root.path, 'not-a-folder.txt'))
      ..writeAsStringSync('keep');
    await expectLater(
      writeDemoBundle(Directory(file.path)),
      throwsArgumentError,
    );
    expect(file.readAsStringSync(), 'keep');
    expect(FileSystemEntity.isFileSync(file.path), isTrue);
  });

  group('demo statement imports reconcile (DEM-1, DEM-2)', () {
    late DemoBundle bundle;
    late LocalDate from;
    late LocalDate to;

    setUp(() async {
      bundle = await writeDemoBundle(
        Directory(p.join(root.path, 'kit')),
        months: 1,
      );
      from = bundle.statementMonth.firstDay;
      to = from.addDays(4);
    });

    test('CSV parses 6 rows and reconciles', () async {
      final lines = (await bundle.csv.readAsString())
          .trim()
          .split('\n')
          .map((l) => l.split(','))
          .toList();
      final parsed = parseMappedSheet(
        SheetTable(lines),
        const CsvMapping(
          dateColumn: 'Date',
          narrationColumn: 'Narration',
          referenceColumn: 'Reference',
          debitColumn: 'Debit',
          creditColumn: 'Credit',
          balanceColumn: 'Balance',
        ),
        statementType: StatementType.bank,
        parserId: 'csv-mapping/v1',
      );
      final result = reconcileStatement(parsed);

      expect(parsed.rows, hasLength(6));
      expect(parsed.issues.where((i) => i.blocking), isEmpty);
      expect(parsed.metadata.openingBalance, bundle.statementOpening);
      expect(parsed.metadata.closingBalance, bundle.statementClosing);
      expect(parsed.metadata.periodStart, from);
      expect(parsed.metadata.periodEnd, to);
      expect(result.status, ReconciliationStatus.reconciled);
    });

    test('PDF parses exact rows from clean columns and reconciles', () async {
      final doc = await const PdfTextExtractor().extract(
        await bundle.pdf.readAsBytes(),
        sourceName: 'demo.pdf',
      );
      final parsed = parseWithLayout(
        doc,
        _demoPdfLayout(),
        parserId: 'pdf-layout/v1',
      );
      final result = reconcileStatement(parsed);
      final expected = demoStatementRows(
        from: from,
        opening: bundle.statementOpening,
      );

      expect(parsed.rows, hasLength(6));
      expect(
        parsed.rows.map((r) => r.narration),
        expected.map((r) => r.description),
      );
      expect(
        parsed.rows.map((r) => r.reference),
        expected.map((r) => r.reference),
      );
      // The two formerly overlong narrations (DEM-2) are pinned verbatim.
      expect(parsed.rows[0].narration, 'UPI/DR/DEMO0001/SYNTH SHOP 90001');
      expect(parsed.rows[3].narration, 'NEFT/DR/DEMO0004/SYNTH CARD PAY');
      expect(parsed.rows[3].reference, 'NEFTDEMO0004');
      expect(parsed.rows.last.runningBalance, bundle.statementClosing);
      expect(parsed.metadata.openingBalance, bundle.statementOpening);
      expect(parsed.metadata.closingBalance, bundle.statementClosing);
      expect(parsed.metadata.periodStart, from);
      expect(parsed.metadata.periodEnd, to);
      expect(parsed.issues.where((i) => i.blocking), isEmpty);
      expect(result.status, ReconciliationStatus.reconciled);
      final codes = result.issues.map((i) => i.code).toSet();
      for (final code in const [
        'missing_opening',
        'missing_closing',
        'missing_period',
        'missing_running_baseline',
      ]) {
        expect(codes, isNot(contains(code)), reason: code);
      }
    });
  });

  test('scratch folder is deleted and PDF/README are written', () async {
    final work = Directory(p.join(root.path, 'pfm-demo-scratch'));
    final bundle = await writeDemoBundle(
      Directory(p.join(root.path, 'kit')),
      months: 1,
      workDir: work,
    );
    expect(work.existsSync(), isFalse);
    final pdf = await bundle.pdf.readAsBytes();
    expect(pdf, isNotEmpty);
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    final readme = await bundle.readme.readAsString();
    expect(readme, contains(demoPassphrase));
    expect(readme, contains('REPLACES ALL DATA'));
  });
}

/// The layout a user would save for the demo PDF: the column ranges around the
/// positions in `demoStatementPdf`, plus the four printed summary labels.
PdfLayout _demoPdfLayout() => PdfLayout(
  statementType: StatementType.bank,
  columns: [
    LayoutColumn(field: LayoutField.date, left: 30, right: 95),
    LayoutColumn(field: LayoutField.narration, left: 98, right: 308),
    LayoutColumn(field: LayoutField.reference, left: 310, right: 392),
    LayoutColumn(field: LayoutField.debit, left: 396, right: 458),
    LayoutColumn(field: LayoutField.credit, left: 462, right: 526),
    LayoutColumn(field: LayoutField.balance, left: 530, right: 594),
  ],
  summaryLabels: {
    'Opening Balance': 'openingBalance',
    'Closing Balance': 'closingBalance',
    'Period From': 'periodStart',
    'Period To': 'periodEnd',
  },
);

String _text(Money m) {
  final abs = m.paise.abs();
  final s = '${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
  return m.paise < 0 ? '-$s' : s;
}

Future<int> _count(AppDatabase db, String table) async {
  final row = await db
      .customSelect('SELECT COUNT(*) AS c FROM "$table"')
      .getSingle();
  return row.read<int>('c');
}

final class _Side {
  _Side(this.db, this.service);
  final AppDatabase db;
  final BackupService service;

  static Future<_Side> create(Directory root) async {
    final db = AppDatabase(NativeDatabase.memory());
    final files = EncryptedFileStore(
      directory: Directory(p.join(root.path, 'target-files')),
      keyStore: InMemoryKeyStore(),
    );
    return _Side(db, BackupService(database: db, files: files));
  }
}
