import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

const Size _tall = Size(800, 1400);

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  Finder field(String label) => find.widgetWithText(TextFormField, label);

  Future<void> save(WidgetTester tester) => tapIt(tester, find.text('Save'));

  Future<void> openAddInstrument(WidgetTester tester) async {
    await h.pumpScreen(tester, size: _tall);
    await tapIt(tester, find.text('Add instrument'));
  }

  Future<void> openAddHolding(WidgetTester tester) async {
    await h.pumpScreen(tester, size: _tall);
    await tapIt(tester, find.text('Add holding'));
  }

  group('add instrument', () {
    testWidgets('stores a valid nav instrument and offers it for holdings', (
      tester,
    ) async {
      await openAddInstrument(tester);
      await pick<String>(tester, 'Category', 'Equity mutual funds');
      await tester.enterText(field('Name'), '  Synthetic fund  ');
      await tester.enterText(field('ISIN'), isinFund);
      await save(tester);

      final stored = await h.investments.instruments();
      expect(stored, hasLength(1));
      expect(stored.single.name, 'Synthetic fund');
      expect(stored.single.isin, isinFund);
      expect(stored.single.amfiCode, isNull);
      expect(stored.single.symbol, isNull);
      expect(stored.single.categoryId, 'equity_mf');
      expect(stored.single.valuationMethod, ValuationMethod.nav);

      await tapIt(tester, find.text('Add holding'));
      await pick<Instrument>(tester, 'Instrument', 'Synthetic fund');
      expect(find.text('Synthetic fund'), findsOneWidget);
    });

    testWidgets('a blank name is refused in the form', (tester) async {
      await openAddInstrument(tester);
      await pick<String>(tester, 'Category', 'Equity mutual funds');
      await save(tester);

      expect(find.text('Required'), findsOneWidget);
      expect(await h.investments.instruments(), isEmpty);
    });

    testWidgets('a category is required', (tester) async {
      await openAddInstrument(tester);
      await tester.enterText(field('Name'), 'Synthetic fund');
      await save(tester);

      expect(find.text('Required'), findsOneWidget);
      expect(await h.investments.instruments(), isEmpty);
    });

    testWidgets('a duplicate ISIN is refused with a message', (tester) async {
      await h.fund();
      await openAddInstrument(tester);
      await pick<String>(tester, 'Category', 'Equity mutual funds');
      await tester.enterText(field('Name'), 'Another fund');
      await tester.enterText(field('ISIN'), isinFund);
      await save(tester);

      expect(find.text('Refused: duplicateIsin.'), findsOneWidget);
      expect(await h.investments.instruments(), hasLength(1));
    });

    testWidgets('only unarchived categories are offered', (tester) async {
      final stocks = (await h.investments.categories()).firstWhere(
        (c) => c.id == 'stocks',
      );
      await h.investments.updateCategory(
        InstrumentCategory(
          id: stocks.id,
          name: stocks.name,
          assetClass: stocks.assetClass,
          archived: true,
        ),
      );
      await openAddInstrument(tester);
      await tapIt(
        tester,
        find.widgetWithText(DropdownButtonFormField<String>, 'Category'),
      );

      expect(find.text('Equity mutual funds'), findsWidgets);
      expect(find.text('Stocks'), findsNothing);
    });
  });

  group('add holding', () {
    testWidgets('without instruments the dialog says so', (tester) async {
      await openAddHolding(tester);

      expect(find.text('Add an instrument first.'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      await tapIt(tester, find.text('Close'));
      expect(find.text('Add an instrument first.'), findsNothing);
    });

    testWidgets('a nav instrument has no terms fields', (tester) async {
      await h.fund();
      await openAddHolding(tester);
      await pick<Instrument>(tester, 'Instrument', 'Synthetic fund');
      await tester.enterText(field('Account reference'), ' 12345678 ');

      expect(field('Rate %'), findsNothing);
      expect(find.text('Compounding'), findsNothing);
      await save(tester);

      final holdings = await h.investments.holdings();
      expect(holdings, hasLength(1));
      expect(holdings.single.accountRef, '12345678');
      expect(holdings.single.openedOn, investmentsToday);
      expect(holdings.single.rateBp, isNull);
      // The new holding shows on the list (masked).
      expect(find.text('Synthetic fund'), findsOneWidget);
      expect(find.textContaining('••••5678'), findsOneWidget);
    });

    testWidgets('fixed deposit terms are stored', (tester) async {
      await h.investments.createInstrument(
        categoryId: 'fd',
        name: 'Synthetic FD',
        valuationMethod: ValuationMethod.fdAccrual,
      );
      await openAddHolding(tester);
      await pick<Instrument>(tester, 'Instrument', 'Synthetic FD');
      await tester.enterText(field('Rate %'), '7.25');
      await pick<Compounding?>(tester, 'Compounding', 'quarterly');
      await pick<FdPayout?>(tester, 'Payout', 'cumulative');
      await tester.enterText(field('Maturity date'), '2027-11-17');
      await save(tester);

      final holding = (await h.investments.holdings()).single;
      expect(holding.rateBp, 725);
      expect(holding.compounding, Compounding.quarterly);
      expect(holding.payout, FdPayout.cumulative);
      expect(holding.maturityDate, LocalDate(2027, 11, 17));
    });

    testWidgets('a rate with three decimals is a field error', (tester) async {
      await h.investments.createInstrument(
        categoryId: 'fd',
        name: 'Synthetic FD',
        valuationMethod: ValuationMethod.fdAccrual,
      );
      await openAddHolding(tester);
      await pick<Instrument>(tester, 'Instrument', 'Synthetic FD');
      await tester.enterText(field('Rate %'), '7.255');
      await save(tester);

      expect(find.text('Up to 2 decimals, e.g. 7.25'), findsOneWidget);
      expect(await h.investments.holdings(), isEmpty);
    });

    testWidgets('bad dates are field errors', (tester) async {
      await h.investments.createInstrument(
        categoryId: 'fd',
        name: 'Synthetic FD',
        valuationMethod: ValuationMethod.fdAccrual,
      );
      await openAddHolding(tester);
      await pick<Instrument>(tester, 'Instrument', 'Synthetic FD');
      await tester.enterText(field('Opened on'), '17/11/2026');
      await tester.enterText(field('Maturity date'), '2027-13-01');
      await save(tester);

      expect(find.text('Use YYYY-MM-DD'), findsNWidgets(2));
      expect(await h.investments.holdings(), isEmpty);
    });

    testWidgets('a fixed deposit without terms is refused by the service', (
      tester,
    ) async {
      await h.investments.createInstrument(
        categoryId: 'fd',
        name: 'Synthetic FD',
        valuationMethod: ValuationMethod.fdAccrual,
      );
      await openAddHolding(tester);
      await pick<Instrument>(tester, 'Instrument', 'Synthetic FD');
      await save(tester);

      expect(find.textContaining('Terms not valid ('), findsOneWidget);
      expect(await h.investments.holdings(), isEmpty);
    });

    testWidgets('a loan given with no terms is stored', (tester) async {
      await h.investments.createInstrument(
        categoryId: 'loans_given',
        name: 'Synthetic loan',
        valuationMethod: ValuationMethod.principal,
      );
      await openAddHolding(tester);
      await pick<Instrument>(tester, 'Instrument', 'Synthetic loan');
      expect(field('Rate %'), findsOneWidget);
      await save(tester);

      final holding = (await h.investments.holdings()).single;
      expect(holding.hasTerms, isFalse);
      expect(holding.maturityDate, isNull);
    });

    testWidgets('archived instruments are not offered', (tester) async {
      final fund = await h.fund(name: 'Old fund');
      await h.investments.updateInstrument(
        Instrument(
          id: fund.id,
          categoryId: fund.categoryId,
          name: fund.name,
          isin: fund.isin,
          valuationMethod: fund.valuationMethod,
          archived: true,
        ),
      );
      await openAddHolding(tester);

      expect(find.text('Add an instrument first.'), findsOneWidget);
    });
  });
}
