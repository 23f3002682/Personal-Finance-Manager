import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  Finder field(String label) => find.widgetWithText(TextFormField, label);

  Future<void> openForm(WidgetTester tester) async {
    await tapIt(tester, find.text('Add transaction'));
  }

  Future<void> save(WidgetTester tester) => tapIt(tester, find.text('Save'));

  Future<void> fill(
    WidgetTester tester, {
    String? date,
    String? units,
    String? price,
    String? amount,
    String? note,
  }) async {
    for (final (label, text) in [
      ('Date', date),
      ('Units', units),
      ('Price per unit', price),
      ('Amount', amount),
      ('Note', note),
    ]) {
      if (text != null) await tester.enterText(field(label), text);
    }
  }

  group('nav holding', () {
    testWidgets('a sip is stored and shown', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await openForm(tester);
      await pick<InvestmentTxnType>(tester, 'Type', 'sip');
      await fill(
        tester,
        units: '2.5',
        price: '120',
        amount: '300',
        note: '  monthly  ',
      );
      await save(tester);

      final stored = await h.investments.transactions(holding.id);
      expect(stored, hasLength(2));
      final sip = stored.last;
      expect(sip.type, InvestmentTxnType.sip);
      expect(sip.date, investmentsToday);
      expect(sip.units, Units.tryParse('2.5'));
      expect(sip.price, UnitPrice.tryParse('120'));
      expect(sip.amount, const Money(30000));
      expect(sip.note, 'monthly');
      expect(
        find.text('2026-11-17 · sip · 2.5 units · @ ₹120.00 · ₹300.00'),
        findsOneWidget,
      );
      expect(find.text('monthly'), findsOneWidget);
      expect(find.text('Units held: 12.5'), findsOneWidget);
    });

    testWidgets('selling more than held is refused', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await openForm(tester);
      await pick<InvestmentTxnType>(tester, 'Type', 'sell');
      await fill(tester, units: '11', amount: '1000');
      await save(tester);

      expect(
        find.text('Units would go negative on 2026-11-17.'),
        findsOneWidget,
      );
      expect(await h.investments.transactions(holding.id), hasLength(1));
    });

    testWidgets('a date before the holding opened is refused', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await openForm(tester);
      await fill(tester, date: '2026-11-01', units: '1', amount: '100');
      await save(tester);

      expect(
        find.text('Date is before the holding was opened.'),
        findsOneWidget,
      );
      expect(await h.investments.transactions(holding.id), hasLength(1));
    });

    testWidgets('units with seven decimals are refused in the form', (
      tester,
    ) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await openForm(tester);
      await fill(tester, units: '1.1234567', amount: '100');
      await save(tester);

      expect(find.text('Up to 6 decimals'), findsOneWidget);
      expect(await h.investments.transactions(holding.id), hasLength(1));
    });

    testWidgets('a bad price, amount and date are refused in the form', (
      tester,
    ) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await openForm(tester);
      await fill(tester, date: '17/11/2026', price: '1.1234567', amount: 'abc');
      await save(tester);

      expect(find.text('Use YYYY-MM-DD'), findsOneWidget);
      expect(find.text('Up to 6 decimals'), findsOneWidget);
      expect(find.text('Not an amount'), findsOneWidget);
    });

    testWidgets('cancel stores nothing', (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund');

      await openForm(tester);
      await fill(tester, units: '1', amount: '100');
      await tapIt(tester, find.text('Cancel'));

      expect(await h.investments.transactions(holding.id), hasLength(1));
    });

    testWidgets('the dialog renders at 360x800', (tester) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund);
      await h.openDetail(tester, 'Synthetic fund', size: const Size(360, 800));

      await openForm(tester);

      expect(field('Units'), findsOneWidget);
      expect(field('Price per unit'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('manual holding', () {
    testWidgets('no units or price fields; an amount-only buy is stored', (
      tester,
    ) async {
      final holding = await h.ppfHolding();
      await h.openDetail(tester, 'Synthetic PPF');

      await openForm(tester);
      expect(field('Units'), findsNothing);
      expect(field('Price per unit'), findsNothing);
      await fill(tester, amount: '10000');
      await save(tester);

      final stored = await h.investments.transactions(holding.id);
      expect(stored, hasLength(2));
      expect(stored.last.units, isNull);
      expect(stored.last.price, isNull);
      expect(stored.last.amount, const Money(1000000));
      expect(find.text('2026-11-17 · buy · ₹10,000.00'), findsOneWidget);
    });

    testWidgets('switch_in is refused by the repository', (tester) async {
      final holding = await h.ppfHolding();
      await h.openDetail(tester, 'Synthetic PPF');

      await openForm(tester);
      await pick<InvestmentTxnType>(tester, 'Type', 'switch_in');
      await fill(tester, amount: '100');
      await save(tester);

      expect(
        find.textContaining('Not allowed for this holding ('),
        findsOneWidget,
      );
      expect(await h.investments.transactions(holding.id), hasLength(1));
    });
  });
}
