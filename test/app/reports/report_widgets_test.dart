import 'package:expense_manager/app/reports/report_widgets.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('clean flags have no lines', () {
    expect(flagLines(ReportFlags.none), isEmpty);
  });

  test('all seven flags give seven lines in order', () {
    final lines = flagLines(
      ReportFlags(
        unclassifiedCount: 3,
        incompleteStatementMonths: 2,
        missingStatementMonths: 1,
        unknownValues: true,
        staleValues: true,
        estimatedValues: true,
        inTransit: true,
      ),
    );
    expect(lines, [
      'Provisional: 3 entries need a category.',
      '2 statement month(s) accepted as incomplete.',
      '1 statement month(s) missing.',
      'Some holding values are unknown; totals show the known part.',
      'Some prices are out of date.',
      'Some values are estimates.',
      'Some money is in transit between accounts.',
    ]);
  });

  testWidgets('banner renders nothing when clean', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: ReportFlagsBanner(ReportFlags.none))),
    );
    expect(find.byType(Card), findsNothing);
    expect(find.byIcon(Icons.info_outline), findsNothing);
  });

  testWidgets('banner shows each line', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReportFlagsBanner(
            ReportFlags(staleValues: true, inTransit: true),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    expect(find.text('Some prices are out of date.'), findsOneWidget);
    expect(
      find.text('Some money is in transit between accounts.'),
      findsOneWidget,
    );
  });

  testWidgets('MoneyRow and TextRow show label and value', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MoneyRow(label: 'Saved', amount: Money(-5000)),
              TextRow(label: 'Savings rate', value: 'Not available'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('-₹50.00'), findsOneWidget);
    expect(find.text('Not available'), findsOneWidget);
  });
}
