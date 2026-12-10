// Offline Demo Kit generator (D-063 a): a synthetic encrypted backup plus a
// matching sample bank statement. Invented data only; nothing goes into lib/.
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:expense_manager/features/reports/data/report_queries.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:path/path.dart' as p;

import '../../test/helpers/synthetic_history.dart';
import '../../test/helpers/synthetic_pdf.dart';

/// Demo-only passphrase for the synthetic Demo Kit backup (D-063). Never use it for real data.
const String demoPassphrase = 'demo-pfm-2026!';

/// File name of the generated encrypted backup (the app's picker accepts `.embk`).
const String demoBackupName = 'demo_5yr_portfolio.embk';

/// Months of seeded history: 2021-04 … 2026-11.
const int demoMonths = 68;

/// The first month of the seeded history.
final YearMonth _firstMonth = YearMonth(2021, 4);

/// What [writeDemoBundle] produced.
final class DemoBundle {
  /// Creates the result.
  const DemoBundle({
    required this.rowCounts,
    required this.statementMonth,
    required this.statementOpening,
    required this.statementClosing,
    required this.backup,
    required this.csv,
    required this.pdf,
    required this.readme,
  });

  /// Row count per table, as seeded.
  final Map<String, int> rowCounts;

  /// First month after the seeded history; the sample statement covers it.
  final YearMonth statementMonth;

  /// `syn-bank` balance immediately before the statement.
  final Money statementOpening;

  /// `syn-bank` balance after the last statement row.
  final Money statementClosing;

  /// The encrypted backup.
  final File backup;

  /// The sample statement as CSV.
  final File csv;

  /// The sample statement as PDF.
  final File pdf;

  /// The README text file.
  final File readme;
}

/// Writes the Demo Kit into [out] (must be missing or empty, and outside the
/// project). [workDir] is a test seam: a scratch folder that is deleted at the
/// end; it must be inside the system temp folder.
Future<DemoBundle> writeDemoBundle(
  Directory out, {
  int months = demoMonths,
  Directory? workDir,
}) async {
  _checkOutput(out);
  if (workDir != null && !p.isWithin(Directory.systemTemp.path, workDir.path)) {
    throw ArgumentError('Work folder must be inside the system temp folder.');
  }
  final work = workDir ?? await Directory.systemTemp.createTemp('pfm-demo-');
  final db = AppDatabase(NativeDatabase.memory());
  try {
    await work.create(recursive: true);
    final rowCounts = await seedSyntheticHistory(
      db,
      months: months,
      realistic: true,
    );

    final statementMonth = _firstMonth.addMonths(months);
    final from = statementMonth.firstDay;
    final to = from.addDays(4);
    final balances = await ReportQueries(db)
        .balances(ReportPeriod.custom(from, to));
    final opening = balances
        .firstWhere((b) => b.accountId == 'syn-bank')
        .opening;

    final files = EncryptedFileStore(
      directory: Directory(p.join(work.path, 'files')),
      keyStore: InMemoryKeyStore(),
    );
    await files.initialize();
    final bytes = await BackupService(
      database: db,
      files: files,
    ).export(passphrase: demoPassphrase);

    await out.create(recursive: true);
    final month = statementMonth.toIso();
    final backup = File(p.join(out.path, demoBackupName));
    await backup.writeAsBytes(bytes, flush: true);

    final rows = demoStatementRows(from: from, opening: opening);
    final csv = File(p.join(out.path, 'sample_bank_statement_$month.csv'));
    await csv.writeAsString(demoStatementCsv(rows), flush: true);
    final pdf = File(p.join(out.path, 'sample_bank_statement_$month.pdf'));
    final closing = demoStatementClosing(opening);
    await pdf.writeAsBytes(
      await demoStatementPdf(
        rows: rows,
        from: from,
        to: to,
        opening: opening,
        closing: closing,
      ),
      flush: true,
    );

    final readme = File(p.join(out.path, 'DEMO_README.txt'));
    await readme.writeAsString(
      demoReadme(
        firstMonth: _firstMonth,
        lastMonth: statementMonth.previous,
        from: from,
        to: to,
      ),
      flush: true,
    );
    return DemoBundle(
      rowCounts: rowCounts,
      statementMonth: statementMonth,
      statementOpening: opening,
      statementClosing: closing,
      backup: backup,
      csv: csv,
      pdf: pdf,
      readme: readme,
    );
  } finally {
    await db.close();
    if (work.existsSync()) await work.delete(recursive: true);
  }
}

void _checkOutput(Directory out) {
  final path = p.absolute(out.path);
  final cwd = p.absolute(Directory.current.path);
  final inside = p.equals(cwd, path) || p.isWithin(cwd, path);
  // Only a missing path or an empty real folder is usable: an existing file or
  // link must be refused before anything is written (DEM-3).
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  final usable =
      type == FileSystemEntityType.notFound ||
      (type == FileSystemEntityType.directory && out.listSync().isEmpty);
  if (inside || !usable) {
    throw ArgumentError('Output folder must be empty and outside the project.');
  }
}

/// (day offset, narration, reference, debit paise, credit paise). Narrations
/// stay short enough to sit inside the PDF Description column (DEM-2), and
/// rows 1, 2 and 6 match the demo's rules or salary schedule, so importing
/// shows automatic classification (Tab S8+ walkthrough DEMO-2).
const List<(int, String, String, int, int)> _demoSpecs = [
  (0, 'UPI/DR/DEMO0001/SYNTH SHOP 90001', 'UPIDEMO0001', 125050, 0),
  (0, 'NEFT/CR/SYNTH SALARY', 'NEFTDEMO0002', 0, 15000000),
  (1, 'UPI/DR/DEMO0003/SYNTHETIC CAFE', 'UPIDEMO0003', 42000, 0),
  (2, 'NEFT/DR/DEMO0004/SYNTH CARD PAY', 'NEFTDEMO0004', 1000000, 0),
  (3, 'ATM WDL SYNTHETIC ATM', 'ATMDEMO0005', 500000, 0),
  (4, 'SYNTH INTEREST CREDIT', 'INTDEMO0006', 0, 25000),
];

/// The balance after the last statement row, starting from [opening] (pure).
Money demoStatementClosing(Money opening) {
  var balance = opening;
  for (final (_, _, _, debit, credit) in _demoSpecs) {
    balance = balance - Money(debit) + Money(credit);
  }
  return balance;
}

/// The six sample statement rows, continuing from [opening] (pure).
List<SyntheticRow> demoStatementRows({
  required LocalDate from,
  required Money opening,
}) {
  var balance = opening;
  final rows = <SyntheticRow>[];
  for (final (offset, narration, reference, debit, credit) in _demoSpecs) {
    balance = balance - Money(debit) + Money(credit);
    final date = from.addDays(offset);
    rows.add(
      SyntheticRow(
        _slashDate(date),
        narration,
        reference: reference,
        debit: debit == 0 ? '' : _decimal(debit),
        credit: credit == 0 ? '' : _decimal(credit),
        balance: _decimal(balance.paise),
      ),
    );
  }
  return rows;
}

/// Left x of the date and description columns, and the x of the reference
/// column, on the A4 (595 pt) demo statement page.
const double _dateX = 36;
const double _descriptionX = 100;
const double _referenceX = 312;

/// Right edges of the right-aligned amount columns (keeps `-27000000.00` and
/// the like on the page and clear of the neighbouring column).
const double _debitRight = 450;
const double _creditRight = 520;
const double _balanceRight = 585;

/// The demo statement PDF: bank title, printed summary lines (period, opening
/// and closing balance) and the table, so the PDF importer can reconcile it
/// (DEM-1). Column positions leave clear gaps between neighbours (DEM-2).
Future<Uint8List> demoStatementPdf({
  required List<SyntheticRow> rows,
  required LocalDate from,
  required LocalDate to,
  required Money opening,
  required Money closing,
}) {
  final items = <PdfText>[
    const PdfText('SAMPLE BANK LIMITED', 40, 30, size: 12),
    const PdfText('Account Statement XXXXXX1234', 40, 50),
    PdfText('Period From: ${_slashDate(from)}', 40, 66),
    PdfText('Period To: ${_slashDate(to)}', 40, 80),
    PdfText('Opening Balance: ${_decimal(opening.paise)}', 40, 94),
    PdfText('Closing Balance: ${_decimal(closing.paise)}', 40, 108),
    const PdfText('Date', _dateX, 132),
    const PdfText('Description', _descriptionX, 132),
    const PdfText('Ref No', _referenceX, 132),
    const PdfText('Debit', _debitRight, 132, alignRight: true),
    const PdfText('Credit', _creditRight, 132, alignRight: true),
    const PdfText('Balance', _balanceRight, 132, alignRight: true),
  ];
  var y = 152.0;
  for (final row in rows) {
    items
      ..add(PdfText(row.date, _dateX, y))
      ..add(PdfText(row.description, _descriptionX, y));
    if (row.reference.isNotEmpty) {
      items.add(PdfText(row.reference, _referenceX, y));
    }
    if (row.debit.isNotEmpty) {
      items.add(PdfText(row.debit, _debitRight, y, alignRight: true));
    }
    if (row.credit.isNotEmpty) {
      items.add(PdfText(row.credit, _creditRight, y, alignRight: true));
    }
    if (row.balance.isNotEmpty) {
      items.add(PdfText(row.balance, _balanceRight, y, alignRight: true));
    }
    y += 16;
  }
  return buildSyntheticPdf([items]);
}

String _slashDate(LocalDate d) =>
    '${_two(d.day)}/${_two(d.month)}/${d.year.toString().padLeft(4, '0')}';

/// The statement as CSV text: header plus one line per row (pure).
String demoStatementCsv(List<SyntheticRow> rows) {
  final buffer = StringBuffer(
    'Date,Narration,Reference,Debit,Credit,Balance\n',
  );
  for (final r in rows) {
    buffer.write(
      '${r.date},${r.description},${r.reference},${r.debit},${r.credit},'
      '${r.balance}\n',
    );
  }
  return buffer.toString();
}

/// The README written next to the Demo Kit files.
String demoReadme({
  required YearMonth firstMonth,
  required YearMonth lastMonth,
  required LocalDate from,
  required LocalDate to,
}) =>
    '''
PFM DEMO KIT
============

Everything in this folder is invented, synthetic data. It contains no real
person, account, card, ISIN or statement.

Backup file: $demoBackupName
Passphrase:  $demoPassphrase
(The passphrase is for demo data only. Never reuse it for a real backup.)

WARNING: restoring a backup REPLACES ALL DATA in the app. Restore it only into
the "PFM (dev)" app (com.sahdev.pfm.dev) or a fresh demo install. NEVER
restore it into the real app that holds your real data.

Steps
1. Copy $demoBackupName to the device.
2. Open the app: Settings -> Restore backup, pick the file, enter the passphrase.
3. Overview and Reports now show ${firstMonth.toIso()} ... ${lastMonth.toIso()}.

Sample bank statement
- sample_bank_statement_*.csv and sample_bank_statement_*.pdf cover
  ${from.toIso()} ... ${to.toIso()} for the account "Primary Savings (Demo)".
- It continues from that account's balance in the backup, so importing it
  reconciles.
- Import EITHER the CSV OR the PDF. Importing both shows the duplicate checks.
- The PDF needs the PDF layout step to map its columns. Also add the summary
  labels there: Opening Balance, Closing Balance, Period From (period start)
  and Period To (period end).

Prices
Prices are not stored in backups. Holdings are valued from transaction prices
and manual valuations; "Refresh prices" will not find these invented codes.
''';

String _two(int n) => n.toString().padLeft(2, '0');

/// Plain decimal from paise ("1250.50", "-250.50"), without using `double`.
String _decimal(int paise) {
  final abs = paise.abs();
  final text = '${abs ~/ 100}.${_two(abs % 100)}';
  return paise < 0 ? '-$text' : text;
}
