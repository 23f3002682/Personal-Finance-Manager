import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  test('stale boundary: 11-10 is 5 business days, 11-09 is 6', () {
    expect(businessDaysAfter(LocalDate(2026, 11, 10), investmentsToday), 5);
    expect(businessDaysAfter(LocalDate(2026, 11, 9), investmentsToday), 6);
  });

  testWidgets('empty state', (tester) async {
    await h.pumpScreen(tester);

    expect(find.text('No holdings yet.'), findsOneWidget);
    expect(find.text('Portfolio on 2026-11-17'), findsOneWidget);
    expect(find.text('Total ₹0.00'), findsOneWidget);
  });

  testWidgets('a price on the 5th business day is not stale', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 10), '120');

    await h.pumpScreen(tester);

    expect(find.text('Synthetic fund'), findsOneWidget);
    expect(find.text('₹1,200.00 · as of 2026-11-10 · NAV'), findsOneWidget);
    expect(find.text('Stale'), findsNothing);
    expect(find.text('Includes stale values'), findsNothing);
    expect(find.text('Total ₹1,200.00'), findsOneWidget);
    expect(find.text('Equity mutual funds: ₹1,200.00'), findsOneWidget);
  });

  testWidgets('a price on the 6th business day is stale', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 9), '120');

    await h.pumpScreen(tester);

    expect(find.text('₹1,200.00 · as of 2026-11-09 · NAV'), findsOneWidget);
    expect(find.widgetWithText(Chip, 'Stale'), findsOneWidget);
    expect(find.text('Includes stale values'), findsOneWidget);
  });

  testWidgets('an unknown value is never shown as zero', (tester) async {
    final fund = await h.fund();
    // A buy with units and amount but no price, and nothing in `prices`.
    await h.holdTenUnits(fund);

    await h.pumpScreen(tester);

    expect(find.text('Value unknown'), findsOneWidget);
    expect(
      find.text('Known total ₹0.00 · 1 with unknown value'),
      findsOneWidget,
    );
    expect(find.text('Equity mutual funds: unknown'), findsOneWidget);
    expect(find.textContaining('as of'), findsNothing);
    expect(find.textContaining('· NAV'), findsNothing);
  });

  testWidgets('a fixed deposit is an estimate', (tester) async {
    final deposit = await h.investments.createInstrument(
      categoryId: 'fd',
      name: 'Synthetic FD',
      valuationMethod: ValuationMethod.fdAccrual,
    );
    final holding = await h.investments.createHolding(
      instrumentId: deposit.id,
      openedOn: LocalDate(2026, 11, 2),
      rateBp: 725,
      compounding: Compounding.quarterly,
      payout: FdPayout.cumulative,
      maturityDate: LocalDate(2027, 11, 2),
    );
    await h.investments.addTransaction(
      holdingId: holding.id,
      date: LocalDate(2026, 11, 2),
      type: InvestmentTxnType.buy,
      amount: const Money(100000),
    );

    await h.pumpScreen(tester);

    expect(find.widgetWithText(Chip, 'Estimate'), findsOneWidget);
    expect(find.text('Includes estimates'), findsOneWidget);
    expect(find.textContaining('accrual estimate'), findsOneWidget);
  });

  testWidgets('the account reference is shown masked only', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund, accountRef: '12345678');
    await h.storePrice(fund, LocalDate(2026, 11, 10), '120');

    await h.pumpScreen(tester);

    expect(find.textContaining('••••5678'), findsOneWidget);
    expect(find.textContaining('12345678'), findsNothing);
  });

  testWidgets('category lines are ordered by name', (tester) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund);
    await h.storePrice(fund, LocalDate(2026, 11, 10), '120');
    final loan = await h.investments.createInstrument(
      categoryId: 'loans_given',
      name: 'Synthetic loan',
      valuationMethod: ValuationMethod.principal,
    );
    final loanHolding = await h.investments.createHolding(
      instrumentId: loan.id,
      openedOn: LocalDate(2026, 11, 2),
    );
    await h.investments.addTransaction(
      holdingId: loanHolding.id,
      date: LocalDate(2026, 11, 2),
      type: InvestmentTxnType.buy,
      amount: const Money(500000),
    );

    await h.pumpScreen(tester);

    final equity = tester.getTopLeft(
      find.text('Equity mutual funds: ₹1,200.00'),
    );
    final loans = tester.getTopLeft(find.text('Loans given: ₹5,000.00'));
    expect(equity.dy, lessThan(loans.dy));
    expect(find.text('Total ₹6,200.00'), findsOneWidget);
  });

  testWidgets('a closed holding shows its closing date', (tester) async {
    final fund = await h.fund();
    final holding = await h.holdTenUnits(fund);
    await h.investments.updateHolding(
      Holding(
        id: holding.id,
        instrumentId: holding.instrumentId,
        accountRef: holding.accountRef,
        openedOn: holding.openedOn,
        closedOn: LocalDate(2026, 11, 5),
      ),
    );

    await h.pumpScreen(tester);

    expect(find.text('Closed 2026-11-05'), findsOneWidget);
    expect(find.text('Not held'), findsOneWidget);
  });

  for (final size in [const Size(360, 800), const Size(1280, 800)]) {
    testWidgets('renders with data at ${size.width.toInt()}x800', (
      tester,
    ) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund, accountRef: '12345678');
      await h.storePrice(fund, LocalDate(2026, 11, 9), '120');

      await h.pumpScreen(tester, size: size);
      expect(tester.takeException(), isNull);

      await openTab(tester, 'Prices');
      expect(tester.takeException(), isNull);
    });
  }
}
