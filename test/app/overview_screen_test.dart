import 'package:expense_manager/app/app_services.dart';
import 'package:expense_manager/app/expense_app.dart';
import 'package:expense_manager/app/incoming_files.dart';
import 'package:expense_manager/app/phase_d/phase_d_screen.dart';
import 'package:expense_manager/app/reports/reports_screen.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'reports/reports_harness.dart';

void main() {
  late ReportsHarness h;

  setUp(() async => h = await ReportsHarness.create());
  tearDown(() => h.dispose());

  Future<void> pumpOverview(
    WidgetTester tester, {
    Size size = phoneSize,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...(h.base.app(const SizedBox()) as ProviderScope).overrides,
          incomingFilesProvider.overrideWithValue(const NoIncomingFiles()),
          ...overrides,
        ],
        child: const ExpenseApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<Account> openingBank(int paise) =>
      h.base.services.personal.createAccount(
        name: 'Synthetic bank',
        type: AccountType.bank,
        openingDate: LocalDate(2026, 11, 1),
        openingBalance: Money(paise),
      );

  /// The text of the card headed [label].
  Finder cardValue(String label, String value) => find.descendant(
    of: find.widgetWithText(Card, label),
    matching: find.text(value),
  );

  void expectEmptyMonth() {
    expect(cardValue('Income', '₹0.00'), findsOneWidget);
    expect(cardValue('Expenditure', '₹0.00'), findsOneWidget);
    expect(cardValue('Saved', '₹0.00'), findsOneWidget);
    expect(cardValue('Savings rate', 'Not available'), findsOneWidget);
  }

  for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
    testWidgets('$name: empty ledger shows opening balances and zero month', (
      tester,
    ) async {
      await openingBank(100000);
      await pumpOverview(tester, size: size);

      expect(find.text('Net worth'), findsOneWidget);
      expect(find.text('₹1,000.00'), findsWidgets);
      expect(
        find.text('Today · assets ₹1,000.00 · liabilities ₹0.00'),
        findsOneWidget,
      );
      expectEmptyMonth();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('income and expense fill the month cards; the month selector '
      'changes them', (tester) async {
    final bank = await openingBank(0);
    await h.entry(bank.id, kind: TransactionKind.income, paise: 50000);
    await h.entry(
      bank.id,
      kind: TransactionKind.expense,
      paise: 10000,
      categoryId: 'food',
    );
    await pumpOverview(tester);

    expect(cardValue('Income', '₹500.00'), findsOneWidget);
    expect(cardValue('Expenditure', '₹100.00'), findsOneWidget);
    expect(cardValue('Saved', '₹400.00'), findsOneWidget);
    expect(cardValue('Savings rate', '80.00%'), findsOneWidget);

    await tester.tap(find.byTooltip('Previous month'));
    await tester.pumpAndSettle();
    expect(find.text('2026-10'), findsOneWidget);
    expectEmptyMonth();
  });

  testWidgets('account type is a readable label and categories are listed '
      'largest first (Tab S8+ walkthrough UI-1/UI-2)', (tester) async {
    final bank = await openingBank(0);
    await h.entry(
      bank.id,
      kind: TransactionKind.expense,
      paise: 10000,
      categoryId: 'food',
    );
    await h.entry(
      bank.id,
      kind: TransactionKind.expense,
      paise: 30000,
      categoryId: 'housing',
    );
    await pumpOverview(tester, size: tabletSize);

    expect(find.textContaining('Bank · '), findsOneWidget);
    expect(find.textContaining('bank · '), findsNothing);
    await tester.scrollUntilVisible(find.text('Food & dining'), 200);
    final housing = tester.getTopLeft(find.text('Housing')).dy;
    final food = tester.getTopLeft(find.text('Food & dining')).dy;
    expect(housing, lessThan(food));
  });

  testWidgets('no as-of caption without investments', (tester) async {
    await openingBank(100000);
    await pumpOverview(tester);
    expect(find.textContaining('Investment values as of'), findsNothing);
  });

  testWidgets('a stale price shows the as-of caption (UI-5)', (tester) async {
    final fund = await h.base.fund();
    await h.base.holdTenUnits(fund);
    await h.base.storePrice(fund, LocalDate(2026, 11, 16), '110');
    await pumpOverview(tester);
    expect(find.text('Investment values as of 2026-11-16.'), findsOneWidget);
  });

  testWidgets('adding a transaction refreshes the hero in place', (
    tester,
  ) async {
    final bank = await openingBank(0);
    await pumpOverview(tester);
    expectEmptyMonth();

    await h.entry(bank.id, kind: TransactionKind.income, paise: 50000);
    ProviderScope.containerOf(tester.element(find.byType(OverviewScreen)))
        .invalidate(snapshotProvider);
    await tester.pumpAndSettle();

    expect(cardValue('Income', '₹500.00'), findsOneWidget);
    expect(cardValue('Savings rate', '100.00%'), findsOneWidget);
  });

  testWidgets('a failing hero shows one message and the rest still renders', (
    tester,
  ) async {
    await openingBank(100000);
    await pumpOverview(
      tester,
      overrides: [
        overviewFiguresProvider.overrideWith(
          (ref, month) => throw StateError('synthetic'),
        ),
      ],
    );

    expect(find.text('Could not load net worth.'), findsOneWidget);
    expect(find.text('Account balances at month end'), findsOneWidget);
    expect(find.text('Synthetic bank'), findsOneWidget);
    expect(find.text('Cash outlay'), findsOneWidget);
  });

  testWidgets('the Budgets quick link opens Reports on the Budgets tab', (
    tester,
  ) async {
    await pumpOverview(tester);
    await tester.tap(find.widgetWithText(ActionChip, 'Budgets'));
    await tester.pumpAndSettle();

    expect(find.byType(ReportsScreen), findsOneWidget);
    expect(find.text('No budget for 2026-11 yet.'), findsOneWidget);
  });

  testWidgets('the Rules & recurring quick link opens the rules screen', (
    tester,
  ) async {
    await pumpOverview(tester);
    await tester.tap(find.widgetWithText(ActionChip, 'Rules & recurring'));
    await tester.pumpAndSettle();

    expect(find.byType(PhaseDScreen), findsOneWidget);
  });
}
