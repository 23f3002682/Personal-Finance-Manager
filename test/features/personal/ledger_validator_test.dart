import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/ledger_validator.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late PersonalRepository repo;
  late CategoryRepository categories;
  late LedgerValidator validator;
  final now = DateTime.utc(2025, 3, 15, 10);
  final opening = LocalDate(2025, 1, 1);
  final day = LocalDate(2025, 2, 10);

  late Account bank;
  late Account cash;
  late Account wallet;
  late Account card;
  late Account loan;
  late Category food;
  late Category salary;

  LedgerTransaction tx({
    String id = 'tx-new',
    String? accountId,
    LocalDate? date,
    Money? amount,
    EntryDirection direction = EntryDirection.debit,
    TransactionKind kind = TransactionKind.expense,
    String? categoryId,
    String? originalTransactionId,
    String source = 'manual',
    String? ruleId,
    String? incomeSourceId,
  }) => LedgerTransaction(
    id: id,
    accountId: accountId ?? bank.id,
    date: date ?? day,
    amount: amount ?? const Money(5000),
    direction: direction,
    kind: kind,
    categoryId: categoryId,
    originalTransactionId: originalTransactionId,
    source: source,
    ruleId: ruleId,
    incomeSourceId: incomeSourceId,
    createdAt: now,
    updatedAt: now,
  );

  Matcher stateMessage(String text) =>
      isA<StateError>().having((e) => e.message, 'message', text);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedClock(now);
    final ids = SequentialIdGenerator();
    repo = PersonalRepository(database: db, clock: clock, ids: ids);
    categories = CategoryRepository(database: db, clock: clock, ids: ids);
    validator = LedgerValidator(db);

    bank = await repo.createAccount(
      name: 'Main Bank',
      type: AccountType.bank,
      openingDate: opening,
    );
    cash = await repo.createAccount(
      name: 'Wallet Cash',
      type: AccountType.cash,
      openingDate: opening,
    );
    wallet = await repo.createAccount(
      name: 'UPI Lite',
      type: AccountType.wallet,
      openingDate: opening,
    );
    card = await repo.createAccount(
      name: 'Credit Card',
      type: AccountType.creditCard,
      openingDate: opening,
    );
    loan = await repo.createAccount(
      name: 'Home Loan',
      type: AccountType.loan,
      openingDate: opening,
    );
    food = await categories.createCategory('Food', type: CategoryType.expense);
    salary = await categories.createCategory(
      'Salary',
      type: CategoryType.income,
    );
  });

  group('LedgerValidator.validate', () {
    test('rejects missing or archived account and pre-opening dates', () async {
      await expectLater(
        validator.validate(tx(accountId: 'missing')),
        throwsStateError,
      );

      await repo.editAccount(
        id: bank.id,
        name: bank.name,
        openingDate: bank.openingDate,
        openingBalance: bank.openingBalance,
        archived: true,
      );
      await expectLater(validator.validate(tx()), throwsStateError);

      await expectLater(
        validator.validate(tx(accountId: cash.id, date: opening.addDays(-1))),
        throwsArgumentError,
      );
      await validator.validate(tx(accountId: cash.id, date: opening));
    });

    test('enforces investment account and category restrictions', () async {
      for (final acc in [bank, cash, wallet]) {
        await validator.validate(
          tx(
            accountId: acc.id,
            direction: EntryDirection.debit,
            kind: TransactionKind.investment,
          ),
        );
        await validator.validate(
          tx(
            accountId: acc.id,
            direction: EntryDirection.credit,
            kind: TransactionKind.investment,
          ),
        );
      }

      await expectLater(
        validator.validate(
          tx(accountId: card.id, kind: TransactionKind.investment),
        ),
        throwsArgumentError,
      );
      await expectLater(
        validator.validate(
          tx(accountId: loan.id, kind: TransactionKind.investment),
        ),
        throwsArgumentError,
      );
      await expectLater(
        validator.validate(
          tx(kind: TransactionKind.investment, categoryId: food.id),
        ),
        throwsArgumentError,
      );
    });

    test(
      'enforces category existence, active status, and matching type',
      () async {
        await expectLater(
          validator.validate(tx(categoryId: 'missing')),
          throwsStateError,
        );

        await expectLater(
          validator.validate(
            tx(kind: TransactionKind.expense, categoryId: salary.id),
          ),
          throwsArgumentError,
        );
        await expectLater(
          validator.validate(
            tx(
              direction: EntryDirection.credit,
              kind: TransactionKind.income,
              categoryId: food.id,
            ),
          ),
          throwsArgumentError,
        );

        await categories.editCategory(
          id: food.id,
          name: food.name,
          archived: true,
          parentId: food.parentId,
        );
        await expectLater(
          validator.validate(tx(categoryId: food.id)),
          throwsStateError,
        );
      },
    );

    test(
      'enforces return linking rules, dates, and refund total cap',
      () async {
        final original = await repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(10000),
          direction: EntryDirection.debit,
          kind: TransactionKind.expense,
          categoryId: food.id,
        );
        final income = await repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(10000),
          direction: EntryDirection.credit,
          kind: TransactionKind.income,
          categoryId: salary.id,
        );

        await expectLater(
          validator.validate(
            tx(
              id: original.id,
              direction: EntryDirection.credit,
              kind: TransactionKind.refund,
              originalTransactionId: original.id,
            ),
          ),
          throwsArgumentError,
        );
        await expectLater(
          validator.validate(
            tx(
              kind: TransactionKind.expense,
              originalTransactionId: original.id,
            ),
          ),
          throwsArgumentError,
        );
        await expectLater(
          validator.validate(
            tx(
              direction: EntryDirection.credit,
              kind: TransactionKind.refund,
              originalTransactionId: 'missing',
            ),
          ),
          throwsStateError,
        );
        await expectLater(
          validator.validate(
            tx(
              direction: EntryDirection.credit,
              kind: TransactionKind.refund,
              originalTransactionId: income.id,
            ),
          ),
          throwsArgumentError,
        );
        await expectLater(
          validator.validate(
            tx(
              date: day.addDays(-1),
              direction: EntryDirection.credit,
              kind: TransactionKind.refund,
              originalTransactionId: original.id,
            ),
          ),
          throwsArgumentError,
        );

        final r1 = await repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(6000),
          direction: EntryDirection.credit,
          kind: TransactionKind.refund,
          originalTransactionId: original.id,
        );
        // Re-validating existing refund up to 10000 excludes r1.id itself.
        await validator.validate(
          tx(
            id: r1.id,
            amount: const Money(10000),
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            originalTransactionId: original.id,
          ),
        );
        // A second refund exceeding remaining 4000 is rejected.
        await expectLater(
          validator.validate(
            tx(
              id: 'tx-refund-2',
              amount: const Money(4001),
              direction: EntryDirection.credit,
              kind: TransactionKind.refund,
              originalTransactionId: original.id,
            ),
          ),
          throwsArgumentError,
        );
        // Exact remaining capacity passes, and reimbursements are uncapped.
        await validator.validate(
          tx(
            id: 'tx-refund-2',
            amount: const Money(4000),
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            originalTransactionId: original.id,
          ),
        );
        await validator.validate(
          tx(
            id: 'tx-reimb',
            amount: const Money(12000),
            direction: EntryDirection.credit,
            kind: TransactionKind.reimbursement,
            originalTransactionId: original.id,
          ),
        );
      },
    );
  });

  group('LedgerValidator.validate provenance', () {
    LedgerTransaction income({
      String id = 'tx-new',
      String? incomeSourceId,
      String source = 'manual',
    }) => tx(
      id: id,
      direction: EntryDirection.credit,
      kind: TransactionKind.income,
      categoryId: salary.id,
      source: source,
      incomeSourceId: incomeSourceId,
    );

    setUp(() async {
      await db.customStatement(
        "INSERT INTO income_sources (id, name, type) VALUES ('pay', 'Employer', 'salary')",
      );
      await db.customStatement(
        "INSERT INTO income_sources (id, name, type, archived) VALUES ('old', 'Old employer', 'salary', 1)",
      );
      await db.customStatement(
        'INSERT INTO rules (id, name, source, conditions_json, actions_json, condition_key, created_at, updated_at) '
        "VALUES ('rule', 'Rule', 'manual', '{}', '{}', 'key', '2025-01-01T00:00:00.000Z', '2025-01-01T00:00:00.000Z')",
      );
    });

    test('an income source must exist and belong to an income entry', () async {
      await validator.validate(income(incomeSourceId: 'pay'));
      await expectLater(
        validator.validate(income(incomeSourceId: 'missing')),
        throwsA(stateMessage('Income source not found.')),
      );
      await expectLater(
        validator.validate(tx(incomeSourceId: 'pay')),
        throwsArgumentError,
      );
      await expectLater(
        validator.validate(
          tx(
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            incomeSourceId: 'pay',
          ),
        ),
        throwsArgumentError,
      );
    });

    test(
      'an archived source is refused only for new or changed assignments',
      () async {
        await expectLater(
          validator.validate(income(incomeSourceId: 'old')),
          throwsA(stateMessage('Income source is archived.')),
        );
        final existing = await repo.addManual(
          accountId: bank.id,
          date: day,
          amount: const Money(10000),
          direction: EntryDirection.credit,
          kind: TransactionKind.income,
          categoryId: salary.id,
          incomeSourceId: 'pay',
        );
        await db.customStatement(
          "UPDATE income_sources SET archived = 1 WHERE id = 'pay'",
        );
        // Same assignment as stored: other fields may still change.
        await validator.validate(
          income(id: existing.id, incomeSourceId: 'pay'),
        );
        // Changing to another archived source is a new assignment.
        await expectLater(
          validator.validate(income(id: existing.id, incomeSourceId: 'old')),
          throwsA(stateMessage('Income source is archived.')),
        );
        // Clearing the source is always allowed.
        await validator.validate(income(id: existing.id));
      },
    );

    test('a rule must exist and only imported entries may carry one', () async {
      await validator.validate(tx(source: 'import', ruleId: 'rule'));
      await expectLater(
        validator.validate(tx(source: 'import', ruleId: 'missing')),
        throwsA(stateMessage('Rule not found.')),
      );
      await expectLater(
        validator.validate(tx(ruleId: 'rule')),
        throwsArgumentError,
      );
      await expectLater(
        validator.validate(tx(source: 'derived', ruleId: 'rule')),
        throwsArgumentError,
      );
    });
  });

  group('LedgerValidator.checkMovementAccounts & helpers', () {
    test('checks transfer rules across every account type pair', () {
      const nonCard = [
        AccountType.bank,
        AccountType.cash,
        AccountType.wallet,
        AccountType.loan,
      ];
      for (final from in nonCard) {
        for (final to in nonCard) {
          LedgerValidator.checkMovementAccounts(
            from,
            to,
            TransactionKind.transfer,
          );
        }
        expect(
          () => LedgerValidator.checkMovementAccounts(
            from,
            AccountType.creditCard,
            TransactionKind.transfer,
          ),
          throwsArgumentError,
        );
        expect(
          () => LedgerValidator.checkMovementAccounts(
            AccountType.creditCard,
            from,
            TransactionKind.transfer,
          ),
          throwsArgumentError,
        );
      }
      expect(
        () => LedgerValidator.checkMovementAccounts(
          AccountType.creditCard,
          AccountType.creditCard,
          TransactionKind.transfer,
        ),
        throwsArgumentError,
      );
    });

    test('checks cardPayment rules across every account type pair', () {
      const cashLike = [AccountType.bank, AccountType.cash, AccountType.wallet];
      for (final from in cashLike) {
        LedgerValidator.checkMovementAccounts(
          from,
          AccountType.creditCard,
          TransactionKind.cardPayment,
        );
      }
      for (final badFrom in [AccountType.creditCard, AccountType.loan]) {
        expect(
          () => LedgerValidator.checkMovementAccounts(
            badFrom,
            AccountType.creditCard,
            TransactionKind.cardPayment,
          ),
          throwsArgumentError,
        );
      }
      for (final badTo in [
        AccountType.bank,
        AccountType.cash,
        AccountType.wallet,
        AccountType.loan,
      ]) {
        expect(
          () => LedgerValidator.checkMovementAccounts(
            AccountType.bank,
            badTo,
            TransactionKind.cardPayment,
          ),
          throwsArgumentError,
        );
      }
    });

    test('rejects non-movement transaction kinds', () {
      for (final kind in [
        TransactionKind.expense,
        TransactionKind.income,
        TransactionKind.refund,
        TransactionKind.reimbursement,
        TransactionKind.investment,
        TransactionKind.unclassified,
      ]) {
        expect(
          () => LedgerValidator.checkMovementAccounts(
            AccountType.bank,
            AccountType.cash,
            kind,
          ),
          throwsArgumentError,
        );
      }
    });

    test('normalizeMerchant trims whitespace and collapses blanks to null', () {
      expect(normalizeMerchant(null), isNull);
      expect(normalizeMerchant('   \t\n '), isNull);
      expect(normalizeMerchant('  Corner Cafe  '), 'Corner Cafe');
    });
  });
}
