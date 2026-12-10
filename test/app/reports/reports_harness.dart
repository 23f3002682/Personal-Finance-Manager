import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../investments/investments_harness.dart';

export '../investments/investments_harness.dart' show InvestmentsHarness;

const Size phoneSize = Size(390, 844);
const Size tabletSize = Size(1280, 800);

/// The investments harness (real services, fixed clock 2026-11-17) plus
/// small ledger helpers for the report tests.
final class ReportsHarness {
  ReportsHarness._(this.base);

  final InvestmentsHarness base;

  static Future<ReportsHarness> create() async =>
      ReportsHarness._(await InvestmentsHarness.create());

  Future<void> dispose() => base.dispose();

  /// A bank account opened on 2026-11-01.
  Future<Account> bank({String name = 'Synthetic bank'}) =>
      base.services.personal.createAccount(
        name: name,
        type: AccountType.bank,
        openingDate: LocalDate(2026, 11, 1),
      );

  /// A manual income or expense of [paise] on [date] in [accountId].
  Future<void> entry(
    String accountId, {
    required TransactionKind kind,
    required int paise,
    LocalDate? date,
    String? categoryId,
  }) async {
    await base.services.personal.addManual(
      accountId: accountId,
      date: date ?? LocalDate(2026, 11, 5),
      amount: Money(paise),
      direction: kind == TransactionKind.income
          ? EntryDirection.credit
          : EntryDirection.debit,
      kind: kind,
      categoryId: categoryId,
    );
  }

  /// Shows [home] at [size] with the real services and [overrides].
  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    Size size = phoneSize,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...(base.app(const SizedBox()) as ProviderScope).overrides,
          ...overrides,
        ],
        child: MaterialApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
  }
}
