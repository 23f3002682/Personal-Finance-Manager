import 'package:expense_manager/app/investments/investment_labels.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/holding_position.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/xirr.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  Future<void> tapTooltip(WidgetTester tester, String tooltip) =>
      tapIt(tester, find.byTooltip(tooltip));

  Future<void> confirm(WidgetTester tester, String button) =>
      tapIt(tester, find.widgetWithText(FilledButton, button));

  Future<String> xirrOf(String holdingId) async {
    final txns = await h.investments.transactions(holdingId);
    return xirrLine(
      xirr(
        flows: cashFlows(txns),
        finalValue: const Money(120000),
        asOf: investmentsToday,
      ),
    );
  }

  group('value and return', () {
    testWidgets('a nav holding bought over a year ago', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(
        fund,
        boughtOn: LocalDate(2025, 11, 3),
      );
      await h.storePrice(fund, LocalDate(2026, 11, 16), '120');
      final expected = await xirrOf(holding.id);

      await h.openDetail(tester, 'Synthetic fund');

      expect(find.text('₹1,200.00 · as of 2026-11-16 · NAV'), findsOneWidget);
      expect(find.text('Units held: 10'), findsOneWidget);
      expect(find.text('Invested ₹1,000.00'), findsOneWidget);
      expect(find.text('Gain ₹200.00 (20.00%)'), findsOneWidget);
      expect(find.text(expected), findsOneWidget);
      expect(expected, isNot(contains('annualised')));
      expect(find.text('Category: Equity mutual funds'), findsOneWidget);
      expect(find.text('Opened 2025-11-03'), findsOneWidget);
    });

    testWidgets('bought under a year ago marks the rate annualised', (
      tester,
    ) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(
        fund,
        boughtOn: LocalDate(2026, 6, 1),
      );
      await h.storePrice(fund, LocalDate(2026, 11, 16), '120');
      final expected = await xirrOf(holding.id);

      await h.openDetail(tester, 'Synthetic fund');

      expect(expected, endsWith('(annualised; held under a year)'));
      expect(find.text(expected), findsOneWidget);
    });

    testWidgets('an opening without an amount: cost unknown', (tester) async {
      final fund = await h.fund();
      final holding = await h.investments.createHolding(
        instrumentId: fund.id,
        accountRef: '',
        openedOn: LocalDate(2026, 6, 1),
      );
      await h.investments.addTransaction(
        holdingId: holding.id,
        date: LocalDate(2026, 6, 1),
        type: InvestmentTxnType.opening,
        units: Units.tryParse('5'),
      );
      await h.storePrice(fund, LocalDate(2026, 11, 16), '120');

      await h.openDetail(tester, 'Synthetic fund');

      expect(find.text('₹600.00 · as of 2026-11-16 · NAV'), findsOneWidget);
      expect(
        find.text('Invested: not available (cost unknown)'),
        findsOneWidget,
      );
      expect(find.textContaining('Gain'), findsNothing);
      expect(find.text('XIRR not available (cost unknown)'), findsOneWidget);
      expect(
        find.text('2026-06-01 · opening · 5 units · cost unknown'),
        findsOneWidget,
      );
    });

    testWidgets('an unknown value is never shown as zero', (tester) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund);

      await h.openDetail(tester, 'Synthetic fund');

      expect(find.text('Value unknown'), findsOneWidget);
      expect(find.textContaining('Gain'), findsNothing);
      expect(find.text('XIRR not available (value unknown)'), findsOneWidget);
      expect(find.text('Invested ₹1,000.00'), findsOneWidget);
      expect(find.textContaining('₹0.00'), findsNothing);
    });

    testWidgets('an fd_accrual holding shows terms and badges', (tester) async {
      final fd = await h.instrumentOf(
        'fd',
        ValuationMethod.fdAccrual,
        name: 'Synthetic FD',
      );
      final holding = await h.investments.createHolding(
        instrumentId: fd.id,
        accountRef: '',
        openedOn: LocalDate(2025, 11, 1),
        rateBp: 725,
        compounding: Compounding.quarterly,
        payout: FdPayout.cumulative,
        maturityDate: LocalDate(2026, 11, 1),
      );
      await h.investments.addTransaction(
        holdingId: holding.id,
        date: LocalDate(2025, 11, 1),
        type: InvestmentTxnType.buy,
        amount: const Money(10000000),
      );

      await h.openDetail(tester, 'Synthetic FD');

      expect(find.text('Rate 7.25% · quarterly · cumulative'), findsOneWidget);
      expect(find.text('Maturity 2026-11-01'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'Estimate'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'Maturity passed'), findsOneWidget);
      expect(find.textContaining('Units held'), findsNothing);
    });

    testWidgets('the account reference is only shown masked', (tester) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund, accountRef: '12345678');

      await h.openDetail(tester, 'Synthetic fund');

      expect(find.text('Account: ••••5678'), findsOneWidget);
      expect(find.textContaining('12345678'), findsNothing);
    });

    testWidgets('no account line without a reference', (tester) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund);

      await h.openDetail(tester, 'Synthetic fund');

      expect(find.textContaining('Account:'), findsNothing);
    });
  });

  group('valuations', () {
    testWidgets('add one, refuse a second on the same date, delete one', (
      tester,
    ) async {
      final holding = await h.ppfHolding();
      await h.openDetail(tester, 'Synthetic PPF');

      expect(find.text('No valuations yet.'), findsOneWidget);
      Future<void> addValuation(String value) async {
        await tapIt(tester, find.text('Add valuation'));
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Value'),
          value,
        );
        await tapIt(tester, find.text('Save'));
      }

      await addValuation('52000');
      expect(find.text('2026-11-17 · ₹52,000.00'), findsOneWidget);
      expect(await h.investments.valuations(holding.id), hasLength(1));

      await addValuation('53000');
      expect(
        find.text('There is already a valuation on that date.'),
        findsOneWidget,
      );
      expect(await h.investments.valuations(holding.id), hasLength(1));

      await tapTooltip(tester, 'Delete valuation');
      expect(find.text('Delete this valuation?'), findsOneWidget);
      await confirm(tester, 'Delete');
      expect(await h.investments.valuations(holding.id), isEmpty);
      expect(find.text('No valuations yet.'), findsOneWidget);
    });

    testWidgets('a blank value is refused in the form', (tester) async {
      final holding = await h.ppfHolding();
      await h.openDetail(tester, 'Synthetic PPF');

      await tapIt(tester, find.text('Add valuation'));
      await tapIt(tester, find.text('Save'));

      expect(find.text('Not an amount'), findsOneWidget);
      expect(await h.investments.valuations(holding.id), isEmpty);
    });

    testWidgets('cancel keeps a valuation', (tester) async {
      final holding = await h.ppfHolding();
      await h.investments.addValuation(
        holdingId: holding.id,
        date: LocalDate(2026, 11, 1),
        value: const Money(5100000),
        note: 'bank passbook',
      );
      await h.openDetail(tester, 'Synthetic PPF');

      expect(find.text('2026-11-01 · ₹51,000.00'), findsOneWidget);
      expect(find.text('bank passbook'), findsOneWidget);
      await tapTooltip(tester, 'Delete valuation');
      await tapIt(tester, find.text('Cancel'));
      expect(await h.investments.valuations(holding.id), hasLength(1));
    });

    testWidgets('a nav holding has no valuations section', (tester) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      expect(find.text('Valuations'), findsNothing);
      expect(find.text('Add valuation'), findsNothing);
    });
  });

  group('delete transaction', () {
    testWidgets('deleted after Delete, kept after Cancel', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await tapTooltip(tester, 'Delete transaction');
      expect(find.text('Delete this transaction?'), findsOneWidget);
      await tapIt(tester, find.text('Cancel'));
      expect(await h.investments.transactions(holding.id), hasLength(1));

      await tapTooltip(tester, 'Delete transaction');
      await confirm(tester, 'Delete');
      expect(await h.investments.transactions(holding.id), isEmpty);
      expect(find.text('No transactions yet.'), findsOneWidget);
    });

    testWidgets('an imported row has no delete button', (tester) async {
      final fund = await h.fund();
      final holding = await h.investments.createHolding(
        instrumentId: fund.id,
        accountRef: '',
        openedOn: LocalDate(2026, 6, 1),
      );
      // Synthetic rows: a committed batch and one `cas` buy.
      const stamp = '2026-07-01T00:00:00.000Z';
      await h.db.customStatement(
        'INSERT INTO cas_batches (id, file_hash, cas_type, period_start, '
        'period_end, status, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
        ['b1', 'a' * 64, 'rta', '2026-06-01', '2026-06-30', 'committed', stamp],
      );
      await h.db.customStatement(
        'INSERT INTO investment_txns (id, holding_id, date, type, '
        'units_micro, amount_paise, source, cas_batch_id, created_at, '
        'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          't1', holding.id, '2026-06-02', 'buy', 5000000, 50000, 'cas', 'b1',
          stamp, stamp, //
        ],
      );

      await h.openDetail(tester, 'Synthetic fund');

      expect(
        find.text('2026-06-02 · buy · 5 units · ₹500.00 · imported'),
        findsOneWidget,
      );
      expect(find.byTooltip('Delete transaction'), findsNothing);
    });
  });

  group('close and delete holding', () {
    testWidgets('close with a valid date', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await tapIt(tester, find.text('Close holding'));
      await tester.enterText(find.byType(TextField), '2026-11-17');
      await tapIt(tester, find.text('Save'));

      expect(find.textContaining('closed 2026-11-17'), findsOneWidget);
      expect(find.text('Not held'), findsOneWidget);
      expect(find.text('Close holding'), findsNothing);
      expect(
        (await h.investments.holding(holding.id))!.closedOn,
        LocalDate(2026, 11, 17),
      );
    });

    testWidgets('close with a bad date changes nothing', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await tapIt(tester, find.text('Close holding'));
      await tester.enterText(find.byType(TextField), '17/11/2026');
      await tapIt(tester, find.text('Save'));

      expect(find.text('Use YYYY-MM-DD.'), findsOneWidget);
      expect(find.text('Close holding'), findsOneWidget);
      expect((await h.investments.holding(holding.id))!.closedOn, isNull);
    });

    testWidgets('delete with records is refused', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await tapIt(tester, find.text('Delete holding'));
      expect(find.text('Delete this holding?'), findsOneWidget);
      await confirm(tester, 'Delete');

      expect(
        find.text('Delete its transactions and valuations first.'),
        findsOneWidget,
      );
      expect(await h.investments.holding(holding.id), isNotNull);
      expect(find.text('Delete holding'), findsOneWidget);
    });

    testWidgets('an empty holding is deleted and the list is shown', (
      tester,
    ) async {
      final fund = await h.fund();
      final holding = await h.investments.createHolding(
        instrumentId: fund.id,
        accountRef: '',
        openedOn: LocalDate(2026, 6, 1),
      );
      await h.openDetail(tester, 'Synthetic fund');

      await tapIt(tester, find.text('Delete holding'));
      await confirm(tester, 'Delete');

      expect(await h.investments.holding(holding.id), isNull);
      expect(find.text('Delete holding'), findsNothing);
      expect(find.text('No holdings yet.'), findsOneWidget);
    });

    testWidgets('cancel keeps the holding', (tester) async {
      final fund = await h.fund();
      final holding = await h.investments.createHolding(
        instrumentId: fund.id,
        accountRef: '',
        openedOn: LocalDate(2026, 6, 1),
      );
      await h.openDetail(tester, 'Synthetic fund');

      await tapIt(tester, find.text('Delete holding'));
      await tapIt(tester, find.text('Cancel'));

      expect(await h.investments.holding(holding.id), isNotNull);
      expect(find.text('Delete holding'), findsOneWidget);
    });
  });

  group('layout (D-019)', () {
    for (final size in const [Size(360, 800), Size(1280, 800)]) {
      testWidgets('detail with transactions and valuations at $size', (
        tester,
      ) async {
        final holding = await h.ppfHolding();
        await h.investments.addValuation(
          holdingId: holding.id,
          date: LocalDate(2026, 11, 1),
          value: const Money(5100000),
          note: 'bank passbook with a long note to wrap on a narrow screen',
        );
        await h.openDetail(tester, 'Synthetic PPF', size: size);

        expect(find.text('Transactions'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.dragUntilVisible(
          find.text('Delete holding'),
          find.byType(ListView),
          const Offset(0, -200),
        );
        expect(find.text('Valuations'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
