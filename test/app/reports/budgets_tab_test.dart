import 'package:expense_manager/app/reports/budgets_tab.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/data/budget_repository.dart';
import 'package:expense_manager/features/budgets/domain/budget.dart';
import 'package:expense_manager/features/budgets/domain/budget_status.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports_harness.dart';

void main() {
  group('helpers', () {
    test('budgetProgress', () {
      expect(budgetProgress(null), isNull);
      expect(budgetProgress(0), 0.0);
      expect(budgetProgress(8000), 0.8);
      expect(budgetProgress(12500), 1.0);
      expect(budgetProgress(-300), 0.0);
    });

    test('budgetBadge', () {
      expect(budgetBadge(BudgetStatus.warning), '80%+ used');
      expect(budgetBadge(BudgetStatus.over), 'Over budget');
      expect(budgetBadge(BudgetStatus.ok), isNull);
      expect(budgetBadge(BudgetStatus.none), isNull);
    });

    test('budgetErrorMessage is fixed copy', () {
      expect(
        budgetErrorMessage(
          const BudgetException(BudgetProblem.categoryNotFound),
        ),
        'That category no longer exists.',
      );
      expect(
        budgetErrorMessage(
          const BudgetException(BudgetProblem.notTopLevelExpense),
        ),
        'Budgets are only for top-level expense categories.',
      );
      expect(
        budgetErrorMessage(
          const BudgetException(BudgetProblem.archivedCategory),
        ),
        'That category is archived.',
      );
      expect(
        budgetErrorMessage(const BudgetException(BudgetProblem.negativeAmount)),
        'Amounts cannot be negative.',
      );
      expect(budgetErrorMessage(StateError('x')), 'Could not save the budget.');
    });

    test('parseBudgetAmount accepts 0 or more only', () {
      expect(parseBudgetAmount('1,500.00'), const Money(150000));
      expect(parseBudgetAmount('0'), Money.zero);
      expect(parseBudgetAmount('-5'), isNull);
      expect(parseBudgetAmount('abc'), isNull);
      expect(parseBudgetAmount(''), isNull);
    });
  });

  group('screen', () {
    late ReportsHarness h;
    late BudgetRepository repo;
    final november = YearMonth(2026, 11);
    final period = ReportPeriod.month(november);

    setUp(() async {
      h = await ReportsHarness.create();
      repo = BudgetRepository(h.base.db);
    });
    tearDown(() => h.dispose());

    Future<void> show(
      WidgetTester tester, {
      ReportPeriod? at,
      Size size = phoneSize,
    }) => h.pump(
      tester,
      Scaffold(body: BudgetsTab(period: at ?? period)),
      size: size,
    );

    Future<void> spend(String bankId, String category, int paise) => h.entry(
      bankId,
      kind: TransactionKind.expense,
      paise: paise,
      categoryId: category,
    );

    for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
      group(name, () {
        testWidgets('year period shows only the monthly note', (tester) async {
          await show(tester, at: ReportPeriod.calendarYear(2026), size: size);
          expect(
            find.text('Budgets are monthly. Choose Month above.'),
            findsOneWidget,
          );
          expect(find.text('Edit template'), findsNothing);
        });

        testWidgets('financial year shows only the monthly note', (
          tester,
        ) async {
          await show(
            tester,
            at: ReportPeriod.financialYear(
              FinancialYear(startYear: 2026, startMonth: 4),
            ),
            size: size,
          );
          expect(
            find.text('Budgets are monthly. Choose Month above.'),
            findsOneWidget,
          );
        });

        testWidgets('opening a month without rows never writes', (
          tester,
        ) async {
          await repo.setTemplate('food', const Money(1500000));
          await show(tester, size: size);
          expect(find.text('No budget for 2026-11 yet.'), findsOneWidget);
          expect(find.text('Create from template'), findsOneWidget);
          expect(await repo.month(november), isEmpty);
        });

        testWidgets('empty template: message and the card stays', (
          tester,
        ) async {
          await show(tester, size: size);
          await tester.tap(find.text('Create from template'));
          await tester.pumpAndSettle();
          expect(
            find.text(
              'The template is empty. Set amounts with Edit template first.',
            ),
            findsOneWidget,
          );
          expect(find.text('No budget for 2026-11 yet.'), findsOneWidget);
          expect(await repo.month(november), isEmpty);
        });

        testWidgets('template with two rows creates two lines', (tester) async {
          await repo.setTemplate('food', const Money(1500000));
          await repo.setTemplate('transport', const Money(500000));
          await show(tester, size: size);
          await tester.tap(find.text('Create from template'));
          await tester.pumpAndSettle();
          expect(find.text('Added 2 budget lines.'), findsOneWidget);
          expect(find.text('No budget for 2026-11 yet.'), findsNothing);
          expect(find.text('Create from template'), findsNothing);
          expect(find.text('Food & dining'), findsOneWidget);
          expect(find.text('Transport'), findsOneWidget);
          expect(await repo.month(november), hasLength(2));
        });

        testWidgets('statuses, badges, bars and not-budgeted lines', (
          tester,
        ) async {
          final bank = await h.bank();
          await repo.setPlanned(november, 'food', const Money(100000));
          await repo.setPlanned(november, 'transport', const Money(100000));
          await repo.setPlanned(november, 'groceries', Money.zero);
          await repo.setPlanned(november, 'health', const Money(100000));
          await spend(bank.id, 'food', 85000);
          await spend(bank.id, 'transport', 100000);
          await spend(bank.id, 'groceries', 1000);
          await spend(bank.id, 'health', 1000);
          await h.base.services.personal.addManual(
            accountId: bank.id,
            date: LocalDate(2026, 11, 6),
            amount: const Money(2500),
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            categoryId: 'travel',
          );
          await show(tester, size: size);

          expect(find.text('80%+ used'), findsOneWidget);
          expect(find.text('Over budget'), findsNWidgets(2));
          expect(find.text('₹850.00 of ₹1,000.00 · 85.00%'), findsOneWidget);
          expect(find.text('₹1,000.00 of ₹1,000.00 · 100.00%'), findsOneWidget);
          expect(find.text('₹10.00 of ₹0.00'), findsOneWidget);
          expect(find.text('No amount planned'), findsOneWidget);
          // food, transport and health have a bar; groceries has none.
          expect(find.byType(LinearProgressIndicator), findsNWidgets(3));
          expect(find.text('Planned'), findsOneWidget);
          expect(find.text('Spent'), findsOneWidget);
          expect(find.text('Not budgeted'), findsOneWidget);
          expect(find.text('Travel'), findsOneWidget);
          expect(find.text('-₹25.00'), findsNWidgets(2));
          expect(find.text('Total not budgeted'), findsOneWidget);
        });

        testWidgets('plan dialog saving 0 keeps the row at ₹0.00', (
          tester,
        ) async {
          await repo.setPlanned(november, 'food', const Money(100000));
          await show(tester, size: size);
          await tester.tap(find.text('Food & dining'));
          await tester.pumpAndSettle();
          expect(
            find.text('Plan for Food & dining in 2026-11'),
            findsOneWidget,
          );
          await tester.enterText(find.byType(TextField), '0');
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(await repo.month(november), [
            Budget(month: november, categoryId: 'food', planned: Money.zero),
          ]);
          expect(find.text('₹0.00 of ₹0.00'), findsOneWidget);
        });

        testWidgets('plan dialog rejects invalid text and saves nothing', (
          tester,
        ) async {
          await repo.setPlanned(november, 'food', const Money(100000));
          await show(tester, size: size);
          await tester.tap(find.text('Food & dining'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), '-5');
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(
            find.text('Enter 0 or more, like 1500 or 1,500.00.'),
            findsOneWidget,
          );
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(
            (await repo.month(november)).single.planned,
            const Money(100000),
          );
        });

        testWidgets('failed lookups show a message, not a spinner (UI-2)', (
          tester,
        ) async {
          await h.pump(
            tester,
            Scaffold(body: BudgetsTab(period: period)),
            size: size,
            overrides: [
              reportLookupsProvider.overrideWith(
                (ref) async => throw StateError('synthetic'),
              ),
            ],
          );
          expect(find.text('Could not load this report.'), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
        });

        testWidgets('an overflow shows the totals-too-large copy (UI-2)', (
          tester,
        ) async {
          await h.pump(
            tester,
            Scaffold(body: BudgetsTab(period: period)),
            size: size,
            overrides: [
              budgetMonthProvider.overrideWith(
                (ref, month) async =>
                    throw const ReportException(ReportErrorCode.overflow),
              ),
            ],
          );
          expect(find.text('Totals are too large to show.'), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
        });

        testWidgets('another failure shows the generic copy (UI-2)', (
          tester,
        ) async {
          await h.pump(
            tester,
            Scaffold(body: BudgetsTab(period: period)),
            size: size,
            overrides: [
              budgetMonthProvider.overrideWith(
                (ref, month) async => throw StateError('synthetic'),
              ),
            ],
          );
          expect(find.text('Could not load this report.'), findsOneWidget);
        });
      });
    }
  });
}
