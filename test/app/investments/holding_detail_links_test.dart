import 'package:expense_manager/app/investments/holding_detail_screen.dart';
import 'package:expense_manager/app/investments/links_providers.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investments_harness.dart';

void main() {
  late InvestmentsHarness h;

  setUp(() async => h = await InvestmentsHarness.create());
  tearDown(() async => h.dispose());

  Future<void> confirm(WidgetTester tester, String button) =>
      tapIt(tester, find.widgetWithText(FilledButton, button));

  testWidgets('linked vs unlinked manual transactions and linked CAS row', (
    tester,
  ) async {
    final fund = await h.fund();
    final holding = await h.holdTenUnits(
      fund,
      boughtOn: LocalDate(2026, 11, 2),
    );
    final unlinkedTxn = (await h.investments.transactions(holding.id)).single;
    final linkedManual = await h.investments.addTransaction(
      holdingId: holding.id,
      date: LocalDate(2026, 11, 4),
      type: InvestmentTxnType.charge,
      amount: const Money(1000),
      note: 'stamp duty',
    );
    const stamp = '2026-11-05T00:00:00.000Z';
    await h.db.customStatement(
      'INSERT INTO cas_batches (id, file_hash, cas_type, period_start, '
      'period_end, status, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      ['b1', 'a' * 64, 'rta', '2026-11-01', '2026-11-30', 'committed', stamp],
    );
    await h.db.customStatement(
      'INSERT INTO investment_txns (id, holding_id, date, type, '
      'units_micro, amount_paise, source, cas_batch_id, created_at, '
      'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        't-cas-1', holding.id, '2026-11-05', 'buy', 5000000, 50000, 'cas', 'b1',
        stamp, stamp, //
      ],
    );

    final bank = await h.bankAccount();
    final chargeEntry = await h.investmentEntry(
      bank,
      LocalDate(2026, 11, 4),
      const Money(1000),
    );
    final casEntry = await h.investmentEntry(
      bank,
      LocalDate(2026, 11, 5),
      const Money(50000),
    );
    await h.investments.linkLedgerEntry(chargeEntry.id, [linkedManual.id]);
    await h.investments.linkLedgerEntry(casEntry.id, ['t-cas-1']);

    await h.openDetail(tester, 'Synthetic fund', size: const Size(390, 844));

    expect(find.byKey(ValueKey('linked-${unlinkedTxn.id}')), findsNothing);
    expect(find.byKey(ValueKey('linked-${linkedManual.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('linked-t-cas-1')), findsOneWidget);
    expect(find.text('stamp duty'), findsOneWidget);
    expect(find.byTooltip('Delete transaction'), findsOneWidget);
    expect(find.byTooltip('Unlink from bank entry'), findsNWidgets(2));
  });

  testWidgets(
    'unlink flow: Cancel keeps link; Unlink clears whole group and preserves entry',
    (tester) async {
      final fund = await h.fund();
      final holding = await h.holdTenUnits(
        fund,
        boughtOn: LocalDate(2026, 11, 2),
      );
      final charge = await h.investments.addTransaction(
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
      await h.investments.linkLedgerEntry(entry.id, [
        for (final t in txns) t.id,
      ]);

      await h.openDetail(tester, 'Synthetic fund', size: const Size(390, 844));

      expect(find.byKey(ValueKey('linked-${txns.first.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('linked-${charge.id}')), findsOneWidget);
      expect(find.byTooltip('Delete transaction'), findsNothing);

      await tapIt(tester, find.byTooltip('Unlink from bank entry').first);
      expect(
        find.text(
          'Unlink from the bank entry? Every transaction linked to that '
          'bank entry is unlinked. The bank entry itself is not changed.',
        ),
        findsOneWidget,
      );
      await tapIt(tester, find.widgetWithText(TextButton, 'Cancel'));
      expect(
        (await h.investments.transactions(holding.id))
            .every((t) => t.ledgerEntryId == entry.id),
        isTrue,
      );

      await tapIt(tester, find.byTooltip('Unlink from bank entry').first);
      await confirm(tester, 'Unlink');

      expect(find.text('Unlinked.'), findsOneWidget);
      expect(find.byKey(ValueKey('linked-${txns.first.id}')), findsNothing);
      expect(find.byKey(ValueKey('linked-${charge.id}')), findsNothing);
      expect(find.byTooltip('Unlink from bank entry'), findsNothing);
      expect(find.byTooltip('Delete transaction'), findsNWidgets(2));

      final reloaded = await h.investments.transactions(holding.id);
      expect(reloaded.every((t) => t.ledgerEntryId == null), isTrue);
      final storedEntry = await h.services.personal.entry(entry.id);
      expect(storedEntry.kind, TransactionKind.investment);
    },
  );

  group('layout (D-019)', () {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      testWidgets(
        'holding detail with linked transaction renders cleanly at $size',
        (tester) async {
          final fund = await h.fund();
          final holding = await h.holdTenUnits(
            fund,
            boughtOn: LocalDate(2026, 11, 2),
          );
          final txn = (await h.investments.transactions(holding.id)).single;
          final bank = await h.bankAccount();
          final entry = await h.investmentEntry(
            bank,
            LocalDate(2026, 11, 3),
            const Money(100000),
          );
          await h.investments.linkLedgerEntry(entry.id, [txn.id]);

          await h.openDetail(tester, 'Synthetic fund', size: size);

          expect(find.byKey(ValueKey('linked-${txn.id}')), findsOneWidget);
          expect(find.byTooltip('Unlink from bank entry'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  testWidgets('deleting a transaction reloads the links view (LNK-UI-2)', (
    tester,
  ) async {
    final fund = await h.fund();
    await h.holdTenUnits(fund, boughtOn: LocalDate(2026, 11, 2));
    await h.openDetail(tester, 'Synthetic fund', size: const Size(390, 844));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HoldingDetailScreen)),
    );
    final sub = container.listen(investmentLinksProvider, (_, _) {});
    addTearDown(sub.close);
    final before = (await tester.runAsync(
      () => container.read(investmentLinksProvider.future),
    ))!;

    await tapIt(tester, find.byTooltip('Delete transaction'));
    await confirm(tester, 'Delete');

    final after = (await tester.runAsync(
      () => container.read(investmentLinksProvider.future),
    ))!;
    expect(identical(after, before), isFalse);
  });
}
