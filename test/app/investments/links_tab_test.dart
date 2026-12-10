import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  Future<void> confirmDialog(WidgetTester tester, String button) =>
      tapIt(tester, find.widgetWithText(FilledButton, button));

  Future<void> cancelDialog(WidgetTester tester) =>
      tapIt(tester, find.widgetWithText(TextButton, 'Cancel'));

  testWidgets(
    'tab bar shows Holdings, Prices and Links at 390x844 without overflow',
    (tester) async {
      await h.pumpScreen(tester, size: const Size(390, 844));

      expect(find.widgetWithText(Tab, 'Holdings'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'Prices'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'Links'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty database shows empty copy and no expansion tile', (
    tester,
  ) async {
    await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

    expect(
      find.text(
        'Nothing is linked until you confirm. To unlink, open the holding.',
      ),
      findsOneWidget,
    );
    expect(find.text('Suggested links'), findsOneWidget);
    expect(find.text('No suggested links.'), findsOneWidget);
    expect(find.text('Bank entries not linked'), findsOneWidget);
    expect(find.text('None.'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opening Links tab never auto-links and logs no link', (
    tester,
  ) async {
    final fund = await h.fund();
    final holding = await h.holdTenUnits(
      fund,
      boughtOn: LocalDate(2026, 11, 2),
    );
    final bank = await h.bankAccount();
    await h.investmentEntry(bank, LocalDate(2026, 11, 3), const Money(100000));

    await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

    expect(find.text('Synthetic fund'), findsOneWidget);
    expect(find.text('2026-11-02 · ₹1,000.00 paid'), findsOneWidget);
    expect(
      find.text('2026-11-03 · ₹1,000.00 paid · Synthetic bank'),
      findsNWidgets(2),
    );
    expect(find.widgetWithText(Chip, 'Suggested'), findsOneWidget);

    final txns = await h.investments.transactions(holding.id);
    expect(txns.single.ledgerEntryId, isNull);
    final linkLogs = await (h.db.select(
      h.db.changeLogs,
    )..where((t) => t.action.equals('link'))).get();
    expect(linkLogs, isEmpty);
  });

  testWidgets(
    'confirm flow: Cancel leaves unlinked; Link links and updates lists',
    (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(
        fund,
        boughtOn: LocalDate(2026, 11, 2),
        accountRef: '12345678',
      );
      final bank = await h.bankAccount();
      final entry = await h.investmentEntry(
        bank,
        LocalDate(2026, 11, 3),
        const Money(100000),
      );
      final txn = (await h.investments.transactions(holding.id)).single;

      await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

      expect(find.text('Synthetic fund · ••••5678'), findsOneWidget);
      expect(find.textContaining('12345678'), findsNothing);

      final linkButton = find.byKey(ValueKey('link-${txn.id}-${entry.id}'));
      await tapIt(tester, linkButton);
      expect(find.text('Link these?'), findsOneWidget);
      expect(
        find.text('Bank entry: 2026-11-03 · ₹1,000.00 paid · Synthetic bank'),
        findsOneWidget,
      );
      expect(
        find.text('This bank entry will be marked as an investment.'),
        findsNothing,
      );

      await cancelDialog(tester);
      expect(
        (await h.investments.transactions(holding.id)).single.ledgerEntryId,
        isNull,
      );
      expect(find.text('No suggested links.'), findsNothing);

      await tapIt(tester, linkButton);
      await confirmDialog(tester, 'Link');

      expect(find.text('Linked.'), findsOneWidget);
      expect(find.text('No suggested links.'), findsOneWidget);
      expect(find.text('None.'), findsOneWidget);
      expect(
        (await h.investments.transactions(holding.id)).single.ledgerEntryId,
        entry.id,
      );
    },
  );

  testWidgets('group of two transactions links both to the entry', (
    tester,
  ) async {
    final fund = await h.fund();
    final holding = await h.holdTenUnits(
      fund,
      boughtOn: LocalDate(2026, 11, 2),
    );
    await h.investments.addTransaction(
      holdingId: holding.id,
      date: LocalDate(2026, 11, 2),
      type: InvestmentTxnType.charge,
      amount: const Money(1000),
    );
    final bank = await h.bankAccount();
    final entry = await h.investmentEntry(
      bank,
      LocalDate(2026, 11, 2),
      const Money(101000),
    );
    final txns = await h.investments.transactions(holding.id);
    expect(txns, hasLength(2));

    await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

    await tapIt(
      tester,
      find.byKey(ValueKey('link-${txns.first.id}-${entry.id}')),
    );
    await confirmDialog(tester, 'Link');

    expect(find.text('Linked.'), findsOneWidget);
    final reloaded = await h.investments.transactions(holding.id);
    expect(reloaded.every((t) => t.ledgerEntryId == entry.id), isTrue);
  });

  testWidgets(
    'ambiguous entries show no Suggested chip and link chosen entry',
    (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(
        fund,
        boughtOn: LocalDate(2026, 11, 2),
      );
      final bank = await h.bankAccount();
      final first = await h.investmentEntry(
        bank,
        LocalDate(2026, 11, 3),
        const Money(100000),
        narration: 'FIRST ENTRY',
      );
      final second = await h.investmentEntry(
        bank,
        LocalDate(2026, 11, 3),
        const Money(100000),
        narration: 'SECOND ENTRY',
      );
      final txn = (await h.investments.transactions(holding.id)).single;

      await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

      expect(find.widgetWithText(Chip, 'Suggested'), findsNothing);
      expect(find.text('FIRST ENTRY'), findsNWidgets(2));
      expect(find.text('SECOND ENTRY'), findsNWidgets(2));

      await tapIt(tester, find.byKey(ValueKey('link-${txn.id}-${second.id}')));
      await confirmDialog(tester, 'Link');

      expect(
        (await h.investments.transactions(holding.id)).single.ledgerEntryId,
        second.id,
      );
      expect(await h.investments.linkedTransactions(first.id), isEmpty);
    },
  );

  testWidgets(
    'imported unclassified candidate shows classification note and sets investment',
    (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(
        fund,
        boughtOn: LocalDate(2026, 11, 2),
      );
      final bank = await h.bankAccount();
      final entryId = await h.importUnclassified(
        bank,
        LocalDate(2026, 11, 3),
        const Money(100000),
      );
      final txn = (await h.investments.transactions(holding.id)).single;

      await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

      await tapIt(tester, find.byKey(ValueKey('link-${txn.id}-$entryId')));
      expect(
        find.text('This bank entry will be marked as an investment.'),
        findsOneWidget,
      );
      await confirmDialog(tester, 'Link');

      expect(find.text('Linked.'), findsOneWidget);
      final updatedEntry = await h.services.personal.entry(entryId);
      expect(updatedEntry.kind, TransactionKind.investment);
      expect(
        (await h.investments.transactions(holding.id)).single.ledgerEntryId,
        entryId,
      );
    },
  );

  testWidgets('stale suggestion shows error message and refreshes list', (
    tester,
  ) async {
    final fund = await h.fund();
    final holding = await h.holdTenUnits(
      fund,
      boughtOn: LocalDate(2026, 11, 2),
    );
    final bank = await h.bankAccount();
    final entry = await h.investmentEntry(
      bank,
      LocalDate(2026, 11, 3),
      const Money(100000),
    );
    final txn = (await h.investments.transactions(holding.id)).single;

    await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

    await h.investments.linkLedgerEntry(entry.id, [txn.id]);

    await tapIt(tester, find.byKey(ValueKey('link-${txn.id}-${entry.id}')));
    await confirmDialog(tester, 'Link');

    expect(
      find.text(
        'This bank entry is linked to an investment transaction, so it cannot be changed here.',
      ),
      findsOneWidget,
    );
    expect(find.text('No suggested links.'), findsOneWidget);
    expect(find.text('None.'), findsOneWidget);
  });

  testWidgets(
    'out-of-window group appears under collapsed tile and entry under unlinked',
    (tester) async {
      final fund = await h.fund();
      await h.holdTenUnits(fund, boughtOn: LocalDate(2026, 11, 2));
      final bank = await h.bankAccount();
      await h.investmentEntry(
        bank,
        LocalDate(2026, 11, 10),
        const Money(100000),
        narration: 'LATE SIP',
      );

      await h.pumpScreen(tester, size: const Size(390, 844), tab: 'Links');

      expect(find.text('No suggested links.'), findsOneWidget);
      expect(
        find.text('2026-11-10 · ₹1,000.00 paid · Synthetic bank'),
        findsOneWidget,
      );
      expect(find.text('LATE SIP'), findsOneWidget);

      final tile = find.text('No bank entry within 7 days (1)');
      expect(tile, findsOneWidget);
      expect(
        find.text('2026-11-02 · buy · 10 units · ₹1,000.00'),
        findsNothing,
      );

      await tapIt(tester, tile);
      expect(find.text('Synthetic fund'), findsOneWidget);
      expect(
        find.text('2026-11-02 · buy · 10 units · ₹1,000.00'),
        findsOneWidget,
      );
    },
  );

  group('layout (D-019)', () {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      testWidgets('populated Links tab renders cleanly at $size', (
        tester,
      ) async {
        final fund = await h.fund(name: 'Synthetic Equity Growth Fund');
        await h.holdTenUnits(fund, boughtOn: LocalDate(2026, 11, 2));
        final other = await h.fund(
          name: 'Synthetic Unmatched Fund',
          isin: isinFund2,
        );
        await h.holdTenUnits(other, boughtOn: LocalDate(2026, 10, 1));
        final bank = await h.bankAccount(name: 'Synthetic Primary Bank');
        await h.investmentEntry(
          bank,
          LocalDate(2026, 11, 3),
          const Money(100000),
          narration: 'LONG NACH SYNTHETIC REFERENCE FOR LAYOUT WRAPPING CHECK',
        );
        await h.investmentEntry(
          bank,
          LocalDate(2026, 10, 20),
          const Money(250000),
          narration: 'UNLINKED BANK ENTRY',
        );

        await h.pumpScreen(tester, size: size, tab: 'Links');

        expect(find.text('Suggested links'), findsOneWidget);
        expect(find.text('Bank entries not linked'), findsOneWidget);
        final unmatchedTile = find.text('No bank entry within 7 days (1)');
        if (unmatchedTile.evaluate().isEmpty) {
          await tester.dragUntilVisible(
            unmatchedTile,
            find.byType(ListView).last,
            const Offset(0, -200),
          );
        }
        expect(unmatchedTile, findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
