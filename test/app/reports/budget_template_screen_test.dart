import 'package:expense_manager/app/reports/budget_template_screen.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/budgets/data/budget_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reports_harness.dart';

void main() {
  late ReportsHarness h;
  late BudgetRepository repo;

  setUp(() async {
    h = await ReportsHarness.create();
    repo = BudgetRepository(h.base.db);
  });
  tearDown(() => h.dispose());

  /// Opens the editor from a button so a pop result can be read.
  Future<List<bool?>> open(
    WidgetTester tester, {
    Size size = const Size(390, 3000),
  }) async {
    final results = <bool?>[];
    await h.pump(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => results.add(
              await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => const BudgetTemplateScreen()),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
      size: size,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return results;
  }

  Finder field(String label) => find.widgetWithText(TextFormField, label);

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save template'));
    await tester.pumpAndSettle();
  }

  Future<Map<String, Money>> templates() async => {
    for (final t in await repo.templates()) t.categoryId: t.amount,
  };

  for (final (name, size) in [
    ('phone', const Size(390, 3000)),
    ('tablet', const Size(1280, 3000)),
  ]) {
    group(name, () {
      testWidgets('shows caption and prefilled amounts, no child categories', (
        tester,
      ) async {
        await repo.setTemplate('food', const Money(1500000));
        await open(tester, size: size);
        expect(find.text('Budget template'), findsOneWidget);
        expect(
          find.text(
            'Used by "Create from template" for new months. Changing it does '
            'not change months that already have budgets.',
          ),
          findsOneWidget,
        );
        final food = tester.widget<TextFormField>(field('Food & dining'));
        expect(food.controller!.text, '₹15,000.00');
        expect(field('Food delivery'), findsNothing);
        expect(field('Income'), findsNothing);
      });

      testWidgets('invalid and negative text save nothing', (tester) async {
        await open(tester, size: size);
        await tester.enterText(field('Food & dining'), 'abc');
        await tester.enterText(field('Transport'), '-5');
        await tester.enterText(field('Groceries'), '100');
        await save(tester);
        expect(
          find.text('Enter 0 or more, like 1500 or 1,500.00.'),
          findsNWidgets(2),
        );
        expect(await templates(), isEmpty);
      });
    });
  }

  testWidgets('saves new amounts and pops true', (tester) async {
    final results = await open(tester);
    await tester.enterText(field('Food & dining'), '1,500');
    await save(tester);
    expect(await templates(), {'food': const Money(150000)});
    expect(results, [true]);
  });

  testWidgets('clearing an existing amount removes the template row', (
    tester,
  ) async {
    await repo.setTemplate('food', const Money(150000));
    await repo.setTemplate('transport', const Money(50000));
    final results = await open(tester);
    await tester.enterText(field('Food & dining'), '');
    await save(tester);
    expect(await templates(), {'transport': const Money(50000)});
    expect(results, [true]);
  });

  testWidgets('unchanged fields produce no write and pop false', (
    tester,
  ) async {
    await repo.setTemplate('food', const Money(150000));
    final results = await open(tester);
    await save(tester);
    expect(await templates(), {'food': const Money(150000)});
    expect(results, [false]);
  });

  testWidgets('a failure in the middle rolls every change back', (
    tester,
  ) async {
    await repo.setTemplate('food', const Money(100000));
    await repo.setTemplate('transport', const Money(50000));
    final results = await open(tester);
    await h.base.services.categories.editCategory(
      id: 'transport',
      name: 'Transport',
      archived: true,
      parentId: null,
    );
    await tester.enterText(field('Food & dining'), '2,000');
    await tester.enterText(field('Transport'), '900');
    await save(tester);
    // food (written first, id order) is rolled back with transport's failure.
    expect(await templates(), {
      'food': const Money(100000),
      'transport': const Money(50000),
    });
    expect(find.text('That category is archived.'), findsOneWidget);
    expect(find.text('Save template'), findsOneWidget);
    expect(results, isEmpty);
  });
}
