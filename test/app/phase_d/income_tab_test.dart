import 'package:expense_manager/features/income/domain/income_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phase_d_harness.dart';

void main() {
  late PhaseDHarness h;

  setUp(() async => h = await PhaseDHarness.create());
  tearDown(() async => h.dispose());

  testWidgets('adds an income source with a type', (tester) async {
    await h.pumpScreen(tester, tab: 'Income');

    await tapIt(tester, find.text('Add income source'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Tenant');
    await pick<IncomeSourceType>(tester, 'Type', 'Rent');
    await tapIt(tester, find.text('Save'));

    final sources = await h.sources.list();
    expect(sources.single.name, 'Tenant');
    expect(sources.single.type, IncomeSourceType.rent);
    expect(find.text('Tenant'), findsOneWidget);
    expect(find.text('Rent'), findsOneWidget);
  });

  testWidgets('renames, archives (greyed) and unarchives', (tester) async {
    final source = await h.sources.create(
      name: 'Acme',
      type: IncomeSourceType.salary,
    );
    await h.pumpScreen(tester, tab: 'Income');

    await tapIt(tester, find.byTooltip('Rename'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Acme Ltd');
    await tapIt(tester, find.text('Save'));
    expect((await h.sources.byId(source.id))!.name, 'Acme Ltd');

    await tapIt(tester, find.text('Archive'));
    expect((await h.sources.byId(source.id))!.archived, isTrue);
    expect(find.text('Salary · archived'), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'Acme Ltd'))
          .enabled,
      isFalse,
    );

    await tapIt(tester, find.text('Unarchive'));
    expect((await h.sources.byId(source.id))!.archived, isFalse);
    expect(find.text('Salary'), findsOneWidget);
  });

  testWidgets('a duplicate name shows the service message', (tester) async {
    await h.sources.create(name: 'Acme', type: IncomeSourceType.salary);
    await h.pumpScreen(tester, tab: 'Income');

    await tapIt(tester, find.text('Add income source'));
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Acme');
    await tapIt(tester, find.text('Save'));

    expect(
      find.text('An income source with this name already exists.'),
      findsOneWidget,
    );
    expect(await h.sources.list(), hasLength(1));
  });
}
