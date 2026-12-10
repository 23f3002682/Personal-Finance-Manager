import 'package:expense_manager/app/investments/investments_providers.dart';
import 'package:expense_manager/app/reports/report_export.dart';
import 'package:expense_manager/app/reports/report_export_tables.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/data/csv_writer.dart';
import 'package:expense_manager/features/reports/data/export_writers.dart';
import 'package:expense_manager/features/reports/domain/cash_flow.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_table.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports_harness.dart';

const _income = 'Income';
const _expenditure = 'Expenditure';
const _saved = 'Saved';

TextCell _t(String s) => TextCell(s);
MoneyCell _m(int paise) => MoneyCell(Money(paise));

void main() {
  late ReportsHarness h;
  late ReportServices services;
  late InvestmentServices investments;
  late ReportLookups lookups;
  final november = ReportPeriod.month(YearMonth(2026, 11));
  final today = LocalDate(2026, 11, 17);

  setUp(() async {
    h = await ReportsHarness.create();
    investments = InvestmentServices(
      h.base.services,
      ids: SequentialIdGenerator(prefix: 'tbl'),
      feeds: (_) => const [],
    );
    services = ReportServices(h.base.services, investments);
    lookups = await loadReportLookups(h.base.services, investments);
  });
  tearDown(() => h.dispose());

  // Names are read after the test has created its accounts.
  Future<ReportTable> load(ExportReport report, {ReportPeriod? period}) async {
    lookups = await loadReportLookups(h.base.services, investments);
    return loadExportTable(
      services,
      lookups,
      report,
      period: period ?? november,
      today: today,
    );
  }

  group('exportFileName', () {
    final fy = ReportPeriod.financialYear(
      FinancialYear(startYear: 2025, startMonth: 4),
    );

    test('Income & Expenditure, Nov 2026, CSV', () {
      expect(
        exportFileName(
          ExportReport.incomeExpenditure,
          ExportFormat.csv,
          period: november,
          statementDate: LocalDate(2026, 11, 17),
        ),
        'pfm-export-income-expenditure-2026-11-01_2026-11-30.csv',
      );
    });

    test('balance sheet uses its one date', () {
      expect(
        exportFileName(
          ExportReport.balanceSheet,
          ExportFormat.xlsx,
          period: november,
          statementDate: LocalDate(2026, 11, 17),
        ),
        'pfm-export-balance-sheet-2026-11-17.xlsx',
      );
    });

    test('cash flow, FY 2025-26', () {
      expect(
        exportFileName(
          ExportReport.cashFlow,
          ExportFormat.csv,
          period: fy,
          statementDate: LocalDate(2026, 3, 31),
        ),
        'pfm-export-cash-flow-2025-04-01_2026-03-31.csv',
      );
    });

    test('spending, XLSX', () {
      expect(
        exportFileName(
          ExportReport.spendingByCategory,
          ExportFormat.xlsx,
          period: november,
          statementDate: LocalDate(2026, 11, 17),
        ),
        'pfm-export-spending-by-category-2026-11-01_2026-11-30.xlsx',
      );
    });
  });

  group('Income & Expenditure', () {
    test('one income and one expense', () async {
      final bank = await h.bank();
      await h.entry(
        bank.id,
        kind: TransactionKind.income,
        paise: 50000,
        categoryId: 'salary',
      );
      await h.entry(
        bank.id,
        kind: TransactionKind.expense,
        paise: 10000,
        categoryId: 'food',
      );
      final table = await load(ExportReport.incomeExpenditure);
      expect(table.title, 'Income & Expenditure');
      expect(table.columns, ['Section', 'Line', 'Amount (₹)']);
      expect(table.notes, ['Period: 2026-11 (2026-11-01 to 2026-11-30)']);
      expect(table.rows, [
        [_t(_income), _t(lookups.category('salary')), _m(50000)],
        [_t(_income), _t('Total income'), _m(50000)],
        [_t(_expenditure), _t(lookups.category('food')), _m(10000)],
        [_t(_expenditure), _t('Total expenditure'), _m(10000)],
        [_t('Reimbursements'), _t('Reimbursements received'), _m(0)],
        [_t(_saved), _t(_saved), _m(40000)],
        [_t(_saved), _t('Savings rate (%)'), const PercentCell(8000)],
      ]);
      expect(lookups.category('salary'), isNot('Unknown'));
    });

    test('a month with no income has no savings rate', () async {
      final table = await load(ExportReport.incomeExpenditure);
      expect(table.rows.last, [
        _t(_saved),
        _t('Savings rate (%)'),
        _t('Not available'),
      ]);
    });

    test('flags come first, the period note after them', () async {
      final bank = await h.bank();
      await h.base.services.personal.addManual(
        accountId: bank.id,
        date: LocalDate(2026, 11, 5),
        amount: const Money(200),
        direction: EntryDirection.debit,
        kind: TransactionKind.unclassified,
      );
      final dirty = await load(ExportReport.incomeExpenditure);
      expect(dirty.notes.first, 'Provisional: 1 entries need a category.');
      expect(dirty.notes.last, startsWith('Period: '));

      final clean = await load(
        ExportReport.incomeExpenditure,
        period: ReportPeriod.month(YearMonth(2026, 10)),
      );
      expect(clean.notes.first, startsWith('Period: '));
    });
  });

  group('Balance sheet', () {
    test('assets, liabilities, totals and net worth', () async {
      final bank = await h.bank();
      await h.entry(
        bank.id,
        kind: TransactionKind.income,
        paise: 50000,
        categoryId: 'salary',
      );
      final card = await h.base.services.personal.createAccount(
        name: 'Synthetic card',
        type: AccountType.creditCard,
        openingDate: LocalDate(2026, 11, 1),
      );
      await h.entry(
        card.id,
        kind: TransactionKind.expense,
        paise: 9000,
        categoryId: 'food',
      );
      final table = await load(ExportReport.balanceSheet);
      expect(table.title, 'Balance sheet');
      expect(table.notes, ['Date: 2026-11-17']);
      expect(table.rows, [
        [_t('Assets'), _t('Synthetic bank'), _m(50000)],
        [_t('Assets'), _t('Total assets'), _m(50000)],
        // Positive owed amounts, so the rows sum to the total (EXP-1).
        [_t('Liabilities'), _t('Synthetic card'), _m(9000)],
        [_t('Liabilities'), _t('Total liabilities'), _m(9000)],
        [_t('Net worth'), _t('Net worth'), _m(41000)],
      ]);
    });

    test('a holding with no price is labelled unknown', () async {
      final fund = await h.base.fund();
      await h.base.holdTenUnits(fund);
      final table = await load(ExportReport.balanceSheet);
      final label = lookups.instrumentCategory('equity_mf');
      expect(
        table.rows.map((r) => r.length == 3 ? r[1] : null),
        contains(_t('$label (some values unknown)')),
      );
    });

    test('the as-of note appears only when the dates differ', () async {
      final fund = await h.base.fund();
      await h.base.holdTenUnits(fund);
      await h.base.storePrice(fund, LocalDate(2026, 11, 16), '110');
      final stale = await load(ExportReport.balanceSheet);
      expect(stale.notes, contains('Investment values as of 2026-11-16.'));

      await h.base.storePrice(fund, LocalDate(2026, 11, 17), '111');
      final fresh = await load(ExportReport.balanceSheet);
      expect(
        fresh.notes.where((n) => n.startsWith('Investment values')),
        isEmpty,
      );
    });
  });

  group('Cash flow', () {
    test('14 rows and no Unexplained row on a normal month', () async {
      final bank = await h.bank();
      await h.entry(
        bank.id,
        kind: TransactionKind.income,
        paise: 50000,
        categoryId: 'salary',
      );
      final table = await load(ExportReport.cashFlow);
      expect(table.title, 'Cash flow');
      expect(table.columns, ['Line', 'Amount (₹)']);
      expect(table.rows, hasLength(14));
      expect(table.rows.first, [_t('Opening cash'), _m(0)]);
      expect(table.rows.last, [_t('Closing cash'), _m(50000)]);
      expect(
        table.rows.map((r) => r.first),
        isNot(contains(_t('Unexplained'))),
      );
    });

    test('a non-zero Unexplained adds a final row', () {
      final flow = CashFlow(
        period: november,
        income: Money.zero,
        expenses: Money.zero,
        refunds: Money.zero,
        reimbursements: Money.zero,
        cardSettlements: Money.zero,
        investing: Money.zero,
        financing: Money.zero,
        transfersInTransit: Money.zero,
        adjustments: Money.zero,
        unclassified: Money.zero,
        openingAdded: Money.zero,
        opening: Money.zero,
        closing: const Money(700),
        flags: ReportFlags.none,
      );
      final table = cashFlowTable(flow);
      expect(table.rows, hasLength(15));
      expect(table.rows.last, [_t('Unexplained'), _m(700)]);
    });
  });

  group('Spending by category', () {
    test('rows, child roll-up and the Total row', () async {
      final bank = await h.bank();
      await h.entry(
        bank.id,
        kind: TransactionKind.expense,
        paise: 30000,
        categoryId: 'food',
      );
      await h.entry(
        bank.id,
        kind: TransactionKind.expense,
        paise: 20000,
        categoryId: 'restaurants',
      );
      await h.entry(
        bank.id,
        kind: TransactionKind.expense,
        paise: 10000,
        categoryId: 'travel',
      );
      final table = await load(ExportReport.spendingByCategory);
      expect(table.title, 'Spending by category');
      expect(table.columns, [
        'Category',
        'Own (₹)',
        'Sub-categories (₹)',
        'Total (₹)',
      ]);
      expect(table.notes.last, startsWith('Purchases view:'));
      expect(table.rows, [
        [_t(lookups.category('food')), _m(30000), _m(20000), _m(50000)],
        [_t(lookups.category('travel')), _m(10000), _m(0), _m(10000)],
        [_t('Total'), const BlankCell(), const BlankCell(), _m(60000)],
      ]);
    });
  });

  test(
    'a hostile account name stays raw in the table, neutralised in CSV',
    () async {
      const name = '=HYPERLINK("http://x","y")';
      final bank = await h.bank(name: name);
      await h.entry(
        bank.id,
        kind: TransactionKind.income,
        paise: 1000,
        categoryId: 'salary',
      );
      final table = await load(ExportReport.balanceSheet);
      expect(table.rows.first[1], _t(name));
      final csv = String.fromCharCodes(writeCsv(table));
      expect(csv, contains("'=HYPERLINK("));
    },
  );
}
