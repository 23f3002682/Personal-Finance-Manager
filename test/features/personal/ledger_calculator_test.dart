import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

const _minimum = -9223372036854775808;
const _maximum = 9223372036854775807;
const _calculator = LedgerCalculator();
final _auditTime = DateTime.utc(2026, 1, 1);

void main() {
  group('Plain Dart model contract', () {
    test('account and category expose named fields and defaults', () {
      final account = Account(
        id: 'bank',
        name: 'Savings',
        type: AccountType.bank,
        openingDate: LocalDate(2026, 1, 1),
      );
      expect(account.id, 'bank');
      expect(account.name, 'Savings');
      expect(account.type, AccountType.bank);
      expect(account.openingDate, LocalDate(2026, 1, 1));
      expect(account.openingBalance, Money.zero);
      expect(account.archived, isFalse);
      final category = Category(id: 'food', name: 'Food');
      expect(category.id, 'food');
      expect(category.name, 'Food');
      expect(category.archived, isFalse);
      expect(Category(id: 'old', name: 'Old', archived: true).archived, isTrue);
      expect(
        _account(openingBalance: const Money(_minimum)).openingBalance,
        const Money(_minimum),
      );
    });

    test('ledger metadata defaults and explicit UTC audit timestamps', () {
      final localTime = DateTime(2026, 9, 1, 12);
      final transaction = LedgerTransaction(
        id: 'row',
        accountId: 'bank',
        date: LocalDate(2026, 9, 1),
        amount: const Money(1),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        createdAt: localTime,
        updatedAt: localTime,
      );
      expect(transaction.id, 'row');
      expect(transaction.accountId, 'bank');
      expect(transaction.amount, const Money(1));
      expect(transaction.direction, EntryDirection.debit);
      expect(transaction.kind, TransactionKind.expense);
      expect(transaction.narration, '');
      expect(transaction.source, 'manual');
      expect(transaction.categoryId, isNull);
      expect(transaction.linkGroupId, isNull);
      expect(transaction.originalTransactionId, isNull);
      expect(transaction.importBatchId, isNull);
      expect(transaction.createdAt, localTime.toUtc());
      expect(transaction.updatedAt.isUtc, isTrue);

      final linked = _entry(
        kind: TransactionKind.refund,
        direction: EntryDirection.credit,
        categoryId: 'food',
        linkGroupId: 'link',
        originalTransactionId: 'original',
        importBatchId: 'batch',
        narration: 'Refund evidence',
        source: 'import',
      );
      expect(linked.categoryId, 'food');
      expect(linked.linkGroupId, 'link');
      expect(linked.originalTransactionId, 'original');
      expect(linked.importBatchId, 'batch');
      expect(linked.narration, 'Refund evidence');
      expect(linked.source, 'import');
      expect(linked.createdAt, _auditTime);
      expect(linked.updatedAt, _auditTime);
    });

    test('rejects blank IDs, names and provided optional identifiers', () {
      for (final invalid in ['', ' \t\n']) {
        expect(() => _account(id: invalid), throwsArgumentError);
        expect(() => _account(name: invalid), throwsArgumentError);
        expect(() => Category(id: invalid, name: 'Food'), throwsArgumentError);
        expect(() => Category(id: 'food', name: invalid), throwsArgumentError);
        expect(() => _entry(id: invalid), throwsArgumentError);
        expect(() => _entry(accountId: invalid), throwsArgumentError);
        expect(() => _entry(categoryId: invalid), throwsArgumentError);
        expect(() => _entry(linkGroupId: invalid), throwsArgumentError);
        expect(
          () => _entry(originalTransactionId: invalid),
          throwsArgumentError,
        );
        expect(() => _entry(importBatchId: invalid), throwsArgumentError);
        expect(() => _entry(source: invalid), throwsArgumentError);
        expect(() => ReportCategory(categoryId: invalid), throwsArgumentError);
      }
    });

    test('requires positive amounts', () {
      for (final amount in [
        Money.zero,
        const Money(-1),
        const Money(_minimum),
      ]) {
        expect(() => _entry(amount: amount), throwsArgumentError);
      }
      expect(
        _entry(amount: const Money(_maximum)).amount,
        const Money(_maximum),
      );
    });

    test('validates every kind/direction combination at runtime', () {
      for (final kind in TransactionKind.values) {
        for (final direction in EntryDirection.values) {
          final allowed = switch (kind) {
            TransactionKind.expense => direction == EntryDirection.debit,
            TransactionKind.income ||
            TransactionKind.refund ||
            TransactionKind.reimbursement => direction == EntryDirection.credit,
            _ => true,
          };
          if (allowed) {
            expect(
              _entry(kind: kind, direction: direction).direction,
              direction,
            );
          } else {
            expect(
              () => _entry(kind: kind, direction: direction),
              throwsArgumentError,
              reason: '${kind.name}/${direction.name}',
            );
          }
        }
      }
    });
  });

  group('Investment kind, loan accounts and entry detail fields', () {
    test('investment accepts debit and credit', () {
      for (final direction in EntryDirection.values) {
        expect(
          _entry(
            kind: TransactionKind.investment,
            direction: direction,
          ).direction,
          direction,
        );
      }
    });

    test('merchant, note and reviewed default and validate', () {
      final plain = _entry();
      expect(plain.merchant, isNull);
      expect(plain.note, '');
      expect(plain.reviewed, isFalse);
      expect(_entry(merchant: 'Swiggy').merchant, 'Swiggy');
      for (final blank in ['', '  ', ' \t\n']) {
        expect(() => _entry(merchant: blank), throwsArgumentError);
      }
    });

    test('investments change the bank balance but never count as spend', () {
      final accounts = [_account(openingBalance: Money.fromRupees(1000))];
      final transactions = [
        _entry(
          id: 'buy',
          amount: Money.fromRupees(300),
          kind: TransactionKind.investment,
        ),
        _entry(
          id: 'sell',
          amount: Money.fromRupees(100),
          kind: TransactionKind.investment,
          direction: EntryDirection.credit,
        ),
      ];
      expect(
        _calculator
            .accountBalances(
              accounts: accounts,
              transactions: transactions,
            )['bank']!
            .closingBalance,
        Money.fromRupees(800),
      );
      for (final view in LedgerView.values) {
        final report = _calculator.report(
          accounts: accounts,
          transactions: transactions,
          view: view,
        );
        expect(report.total, Money.zero, reason: view.name);
        expect(report.byCategory, isEmpty, reason: view.name);
      }
    });

    test('an expense on a loan counts in both views', () {
      final accounts = [_account(id: 'loan', type: AccountType.loan)];
      final transactions = [
        _entry(accountId: 'loan', amount: const Money(250)),
      ];
      for (final view in LedgerView.values) {
        expect(
          _calculator
              .report(
                accounts: accounts,
                transactions: transactions,
                view: view,
              )
              .total,
          const Money(250),
          reason: view.name,
        );
      }
    });

    test('a bank to loan transfer counts in neither view', () {
      final accounts = [
        _account(),
        _account(id: 'loan', type: AccountType.loan),
      ];
      final transactions = [
        _entry(
          id: 'emi-debit',
          amount: const Money(1000),
          kind: TransactionKind.transfer,
          linkGroupId: 'emi',
        ),
        _entry(
          id: 'emi-credit',
          accountId: 'loan',
          amount: const Money(1000),
          kind: TransactionKind.transfer,
          direction: EntryDirection.credit,
          linkGroupId: 'emi',
        ),
      ];
      for (final view in LedgerView.values) {
        final report = _calculator.report(
          accounts: accounts,
          transactions: transactions,
          view: view,
        );
        expect(report.total, Money.zero, reason: view.name);
        expect(report.byCategory, isEmpty, reason: view.name);
      }
    });

    test('loan balance: opening -1,00,000.00 plus 10,000.00 repayment', () {
      final balances = _calculator.accountBalances(
        accounts: [
          _account(),
          _account(
            id: 'loan',
            type: AccountType.loan,
            openingBalance: Money.fromRupees(-100000),
          ),
        ],
        transactions: [
          _entry(
            id: 'emi-debit',
            amount: Money.fromRupees(10000),
            kind: TransactionKind.transfer,
            linkGroupId: 'emi',
          ),
          _entry(
            id: 'emi-credit',
            accountId: 'loan',
            amount: Money.fromRupees(10000),
            kind: TransactionKind.transfer,
            direction: EntryDirection.credit,
            linkGroupId: 'emi',
          ),
        ],
      );
      expect(balances['loan']!.closingBalance, Money.fromRupees(-90000));
      expect(balances['bank']!.closingBalance, Money.fromRupees(-10000));
    });
  });

  group('September purchase / October bill worked example', () {
    final accounts = [
      _account(openingBalance: Money.fromRupees(10000)),
      _account(id: 'card', type: AccountType.creditCard),
    ];
    final transactions = [
      _entry(
        id: 'card-credit',
        accountId: 'card',
        date: LocalDate(2026, 10, 5),
        amount: Money.fromRupees(5000),
        direction: EntryDirection.credit,
        kind: TransactionKind.cardPayment,
        linkGroupId: 'bill',
      ),
      _entry(
        id: 'purchase',
        accountId: 'card',
        date: LocalDate(2026, 9, 20),
        amount: Money.fromRupees(5000),
        categoryId: 'shopping',
      ),
      _entry(
        id: 'bank-debit',
        date: LocalDate(2026, 10, 5),
        amount: Money.fromRupees(5000),
        kind: TransactionKind.cardPayment,
        categoryId: 'ignored-bill-category',
        linkGroupId: 'bill',
      ),
    ];

    test('cash outlay counts only the cash debit, as Credit-card payments', () {
      final report = _calculator.report(
        accounts: accounts,
        transactions: transactions,
      );
      expect(report.view, LedgerView.cashOutlay);
      expect(report.total, Money.fromRupees(5000));
      expect(report.byMonth.keys, [YearMonth(2026, 9), YearMonth(2026, 10)]);
      expect(report.byMonth[YearMonth(2026, 9)]!.total, Money.zero);
      expect(
        report.byMonth[YearMonth(2026, 10)]!.total,
        Money.fromRupees(5000),
      );
      expect(report.byYear[2026]!.total, Money.fromRupees(5000));
      expect(report.byCategory, {
        ReportCategory.creditCardPayments: Money.fromRupees(5000),
      });
      expect(ReportCategory.creditCardPayments.label, 'Credit-card payments');
      expect(ReportCategory.uncategorized.label, 'Uncategorized');
      expect(
        ReportCategory(categoryId: 'Credit-card payments'),
        isNot(ReportCategory.creditCardPayments),
      );
    });

    test('purchases counts September, excluding both bill-payment legs', () {
      final report = _calculator.report(
        accounts: accounts,
        transactions: transactions,
        view: LedgerView.purchases,
      );
      expect(report.total, Money.fromRupees(5000));
      expect(report.byMonth[YearMonth(2026, 9)]!.total, Money.fromRupees(5000));
      expect(report.byMonth[YearMonth(2026, 10)]!.total, Money.zero);
      expect(report.byCategory, {
        ReportCategory(categoryId: 'shopping'): Money.fromRupees(5000),
      });
      expect(report.isProvisional, isFalse);
    });

    test('balances carry September debt into October and clear on payment', () {
      final september = _calculator.accountBalances(
        accounts: accounts,
        transactions: transactions,
        to: LocalDate(2026, 9, 30),
      );
      expect(september['bank']!.closingBalance, Money.fromRupees(10000));
      expect(september['card']!.closingBalance, Money.fromRupees(-5000));
      final october = _calculator.accountBalances(
        accounts: accounts,
        transactions: transactions,
        from: LocalDate(2026, 10, 1),
        to: LocalDate(2026, 10, 31),
      );
      expect(october['bank']!.openingBalance, Money.fromRupees(10000));
      expect(october['bank']!.closingBalance, Money.fromRupees(5000));
      expect(october['bank']!.netChange, Money.fromRupees(-5000));
      expect(october['card']!.openingBalance, Money.fromRupees(-5000));
      expect(october['card']!.closingBalance, Money.zero);
      expect(october['card']!.netChange, Money.fromRupees(5000));
    });
  });

  group('Qualifying spend and summaries', () {
    final accounts = [
      _account(),
      _account(id: 'cash', type: AccountType.cash),
      _account(id: 'wallet', type: AccountType.wallet),
      _account(id: 'card', type: AccountType.creditCard),
    ];

    test(
      'cash-like expenses qualify, refunds net both, reimbursements cash only',
      () {
        final transactions = [
          for (final (index, id) in ['bank', 'cash', 'wallet', 'card'].indexed)
            _entry(
              id: 'expense-$id',
              accountId: id,
              amount: Money((index + 1) * 1000),
              categoryId: 'food',
            ),
          _entry(
            id: 'bank-refund',
            amount: const Money(200),
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
            categoryId: 'food',
            originalTransactionId: 'expense-bank',
          ),
          _entry(
            id: 'card-refund',
            accountId: 'card',
            amount: const Money(300),
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
            categoryId: 'food',
            originalTransactionId: 'expense-card',
          ),
          _entry(
            id: 'cash-reimbursement',
            accountId: 'cash',
            amount: const Money(400),
            kind: TransactionKind.reimbursement,
            direction: EntryDirection.credit,
            categoryId: 'food',
          ),
          _entry(
            id: 'card-reimbursement',
            accountId: 'card',
            amount: const Money(500),
            kind: TransactionKind.reimbursement,
            direction: EntryDirection.credit,
            categoryId: 'food',
          ),
        ];
        for (final view in LedgerView.values) {
          final report = _calculator.report(
            accounts: accounts,
            transactions: transactions,
            view: view,
          );
          final expected = Money(view == LedgerView.cashOutlay ? 5400 : 9500);
          expect(report.total, expected);
          expect(report.byCategory, {
            ReportCategory(categoryId: 'food'): expected,
          });
          expect(report.byMonth[YearMonth(2026, 1)]!.total, expected);
          expect(report.byYear[2026]!.total, expected);
        }
      },
    );

    test(
      'income, either adjustment direction and transfers are never spending',
      () {
        final transactions = [
          _entry(
            id: 'income',
            kind: TransactionKind.income,
            direction: EntryDirection.credit,
            amount: const Money(1000),
          ),
          _entry(
            id: 'adjust-credit',
            kind: TransactionKind.adjustment,
            direction: EntryDirection.credit,
            amount: const Money(300),
          ),
          _entry(
            id: 'adjust-debit',
            kind: TransactionKind.adjustment,
            amount: const Money(100),
          ),
          _entry(
            id: 'transfer-debit',
            kind: TransactionKind.transfer,
            amount: const Money(200),
            linkGroupId: 'own-transfer',
          ),
          _entry(
            id: 'transfer-credit',
            accountId: 'wallet',
            kind: TransactionKind.transfer,
            direction: EntryDirection.credit,
            amount: const Money(200),
            linkGroupId: 'own-transfer',
          ),
        ];
        for (final view in LedgerView.values) {
          final report = _calculator.report(
            accounts: accounts,
            transactions: transactions,
            view: view,
          );
          expect(report.total, Money.zero);
          expect(report.byCategory, isEmpty);
          expect(report.isProvisional, isFalse);
        }
        final balances = _calculator.accountBalances(
          accounts: accounts,
          transactions: transactions,
        );
        expect(balances['bank']!.closingBalance, const Money(1000));
        expect(balances['wallet']!.closingBalance, const Money(200));
      },
    );

    test(
      'linked credits use their own date and can produce negative periods',
      () {
        final transactions = [
          _entry(
            id: 'original',
            date: LocalDate(2025, 12, 31),
            amount: const Money(500),
            categoryId: 'food',
          ),
          _entry(
            id: 'refund',
            date: LocalDate(2026, 1, 1),
            amount: const Money(200),
            categoryId: 'food',
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
            originalTransactionId: 'original',
          ),
        ];
        final report = _calculator.report(
          accounts: [_account(openingDate: LocalDate(2025, 1, 1))],
          transactions: transactions,
        );
        expect(report.total, const Money(300));
        expect(report.byYear.keys, [2025, 2026]);
        expect(report.byYear[2025]!.total, const Money(500));
        expect(report.byYear[2026]!.total, const Money(-200));
        expect(report.byMonth[YearMonth(2026, 1)]!.byCategory, {
          ReportCategory(categoryId: 'food'): const Money(-200),
        });
      },
    );

    test(
      'inclusive bounds filter category, month and year totals consistently',
      () {
        final from = LocalDate(2026, 1, 2);
        final to = LocalDate(2026, 1, 3);
        final report = _calculator.report(
          accounts: accounts,
          transactions: [
            for (var day = 1; day <= 4; day++)
              _entry(
                id: 'day-$day',
                date: LocalDate(2026, 1, day),
                amount: Money(day),
                categoryId: day == 2 ? 'food' : null,
              ),
          ],
          from: from,
          to: to,
        );
        expect(report.from, from);
        expect(report.to, to);
        expect(report.total, const Money(5));
        expect(report.byCategory, {
          ReportCategory(categoryId: 'food'): const Money(2),
          ReportCategory.uncategorized: const Money(3),
        });
        expect(report.byMonth[YearMonth(2026, 1)]!.total, const Money(5));
        expect(report.byYear[2026]!.total, const Money(5));
      },
    );

    test(
      'unclassified debit/credit rows flag both views without guessed spend',
      () {
        final transactions = [
          _entry(
            id: 'unknown-bank',
            kind: TransactionKind.unclassified,
            amount: const Money(100),
          ),
          _entry(
            id: 'unknown-card',
            accountId: 'card',
            kind: TransactionKind.unclassified,
            direction: EntryDirection.credit,
            amount: const Money(200),
          ),
          _entry(
            id: 'later',
            date: LocalDate(2026, 2, 1),
            kind: TransactionKind.unclassified,
          ),
        ];
        for (final view in LedgerView.values) {
          final report = _calculator.report(
            accounts: accounts,
            transactions: transactions,
            view: view,
            to: LocalDate(2026, 1, 31),
          );
          expect(report.total, Money.zero);
          expect(report.unclassifiedCount, 2);
          expect(report.isProvisional, isTrue);
          expect(report.byMonth[YearMonth(2026, 1)]!.unclassifiedCount, 2);
          expect(report.byYear[2026]!.isProvisional, isTrue);
          expect(report.byCategory, isEmpty);
          expect(report.byMonth.containsKey(YearMonth(2026, 2)), isFalse);
          final empty = _calculator.report(
            accounts: accounts,
            transactions: transactions,
            view: view,
            from: LocalDate(2026, 3, 1),
          );
          expect(empty.unclassifiedCount, 0);
          expect(empty.isProvisional, isFalse);
        }
        final balances = _calculator.accountBalances(
          accounts: accounts,
          transactions: transactions,
          to: LocalDate(2026, 1, 31),
        );
        expect(balances['bank']!.closingBalance, const Money(-100));
        expect(balances['card']!.closingBalance, const Money(200));
      },
    );
  });

  group('Opening balances and range semantics', () {
    test(
      'includes archived accounts and signed opening balances without spend',
      () {
        final accounts = [
          _account(openingBalance: const Money(12345), archived: true),
          _account(
            id: 'card',
            type: AccountType.creditCard,
            openingBalance: const Money(-5000),
          ),
          _account(
            id: 'future',
            openingBalance: const Money(900),
            openingDate: LocalDate(2026, 3, 1),
          ),
        ];
        final balances = _calculator.accountBalances(
          accounts: accounts,
          transactions: [],
          to: LocalDate(2026, 2, 28),
        );
        expect(balances['bank']!.accountId, 'bank');
        expect(balances['bank']!.openingBalance, const Money(12345));
        expect(balances['bank']!.closingBalance, const Money(12345));
        expect(balances['card']!.closingBalance, const Money(-5000));
        expect(balances['future']!.openingBalance, Money.zero);
        expect(balances['future']!.closingBalance, Money.zero);
        expect(
          _calculator.report(accounts: accounts, transactions: []).total,
          Money.zero,
        );
      },
    );

    test(
      'opening seed applies once, including when the account opens in range',
      () {
        final account = _account(
          openingBalance: const Money(1000),
          openingDate: LocalDate(2026, 2, 2),
        );
        final transactions = [
          _entry(date: LocalDate(2026, 2, 2), amount: const Money(100)),
        ];
        final sameDay = _calculator.accountBalances(
          accounts: [account],
          transactions: transactions,
          from: LocalDate(2026, 2, 2),
          to: LocalDate(2026, 2, 2),
        )['bank']!;
        expect(sameDay.openingBalance, const Money(1000));
        expect(sameDay.closingBalance, const Money(900));
        final spanning = _calculator.accountBalances(
          accounts: [account],
          transactions: transactions,
          from: LocalDate(2026, 2, 1),
          to: LocalDate(2026, 2, 3),
        )['bank']!;
        expect(spanning.openingBalance, Money.zero);
        expect(spanning.closingBalance, const Money(900));
        final later = _calculator.accountBalances(
          accounts: [account],
          transactions: transactions,
          from: LocalDate(2026, 2, 3),
        )['bank']!;
        expect(later.openingBalance, const Money(900));
        expect(later.closingBalance, const Money(900));
      },
    );

    test('works at years 1 and 9999 without advancing past the end date', () {
      for (final date in [LocalDate(1, 1, 1), LocalDate(9999, 12, 31)]) {
        final accounts = [_account(openingDate: date)];
        final transactions = [_entry(date: date, amount: const Money(1))];
        expect(
          _calculator
              .report(
                accounts: accounts,
                transactions: transactions,
                from: date,
                to: date,
              )
              .total,
          const Money(1),
        );
        expect(
          _calculator
              .accountBalances(
                accounts: accounts,
                transactions: transactions,
                from: date,
                to: date,
              )['bank']!
              .closingBalance,
          const Money(-1),
        );
      }
    });
  });

  group('Fail-safe validation and immutability', () {
    test(
      'unknown accounts fail even when the row is outside the date range',
      () {
        final transactions = [_entry(accountId: 'missing')];
        expect(
          () => _calculator.report(
            accounts: [_account()],
            transactions: transactions,
            from: LocalDate(2026, 2, 1),
          ),
          throwsArgumentError,
        );
        expect(
          () => _calculator.accountBalances(
            accounts: [_account()],
            transactions: transactions,
            to: LocalDate(2025, 12, 31),
          ),
          throwsArgumentError,
        );
      },
    );

    test('reversed ranges fail', () {
      final from = LocalDate(2026, 2, 1);
      final to = LocalDate(2026, 1, 1);
      expect(
        () => _calculator.report(
          accounts: [],
          transactions: [],
          from: from,
          to: to,
        ),
        throwsArgumentError,
      );
      expect(
        () => _calculator.accountBalances(
          accounts: [],
          transactions: [],
          from: from,
          to: to,
        ),
        throwsArgumentError,
      );
    });

    test(
      'duplicate IDs and pre-opening transactions fail both calculators',
      () {
        final cases = [
          ([_account(), _account()], <LedgerTransaction>[]),
          ([_account()], [_entry(), _entry()]),
          ([_account(openingDate: LocalDate(2026, 2, 1))], [_entry()]),
        ];
        for (final (accounts, transactions) in cases) {
          expect(
            () => _calculator.report(
              accounts: accounts,
              transactions: transactions,
            ),
            throwsArgumentError,
          );
          expect(
            () => _calculator.accountBalances(
              accounts: accounts,
              transactions: transactions,
            ),
            throwsArgumentError,
          );
        }
      },
    );

    test('card payments require cash-like debit or card credit', () {
      for (final type in AccountType.values) {
        final validDirection = type == AccountType.creditCard
            ? EntryDirection.credit
            : EntryDirection.debit;
        final invalidDirection = validDirection == EntryDirection.credit
            ? EntryDirection.debit
            : EntryDirection.credit;
        final accounts = [_account(type: type)];
        final valid = [
          _entry(kind: TransactionKind.cardPayment, direction: validDirection),
        ];
        expect(
          _calculator.report(accounts: accounts, transactions: valid).total,
          type == AccountType.creditCard ? Money.zero : const Money(100),
        );
        final invalid = [
          _entry(
            kind: TransactionKind.cardPayment,
            direction: invalidDirection,
          ),
        ];
        expect(
          () => _calculator.report(accounts: accounts, transactions: invalid),
          throwsArgumentError,
        );
        expect(
          () => _calculator.accountBalances(
            accounts: accounts,
            transactions: invalid,
          ),
          throwsArgumentError,
        );
      }
    });

    test('empty results are zero and returned maps cannot be mutated', () {
      final report = _calculator.report(accounts: [], transactions: []);
      expect(report.total, Money.zero);
      expect(report.isProvisional, isFalse);
      expect(report.byCategory, isEmpty);
      expect(report.byMonth, isEmpty);
      expect(report.byYear, isEmpty);
      expect(
        _calculator.accountBalances(accounts: [], transactions: []),
        isEmpty,
      );
      final accounts = [_account()];
      final transactions = [_entry()];
      final populated = _calculator.report(
        accounts: accounts,
        transactions: transactions,
      );
      final balances = _calculator.accountBalances(
        accounts: accounts,
        transactions: transactions,
      );
      expect(() => populated.byMonth.clear(), throwsUnsupportedError);
      expect(() => populated.byYear.clear(), throwsUnsupportedError);
      expect(() => populated.byCategory.clear(), throwsUnsupportedError);
      expect(
        () => populated.byMonth.values.single.byCategory.clear(),
        throwsUnsupportedError,
      );
      expect(() => balances.clear(), throwsUnsupportedError);
      expect(accounts, hasLength(1));
      expect(transactions, hasLength(1));
      accounts.clear();
      transactions.clear();
      expect(populated.total, const Money(100));
      expect(balances['bank']!.closingBalance, const Money(-100));
    });
  });

  group('Exact sums and overflow', () {
    test('many paise contributions sum exactly in every summary', () {
      final report = _calculator.report(
        accounts: [_account()],
        transactions: [
          for (var i = 0; i < 10000; i++)
            _entry(id: 'paise-$i', amount: const Money(1)),
        ],
      );
      expect(report.total, const Money(10000));
      expect(report.byCategory.values.single, const Money(10000));
      expect(report.byMonth.values.single.total, const Money(10000));
      expect(report.byYear.values.single.total, const Money(10000));
    });

    test('report cancellation is exact and independent of input order', () {
      final transactions = [
        _entry(id: 'large', amount: const Money(_maximum)),
        _entry(id: 'extra', amount: const Money(1)),
        _entry(
          id: 'refund',
          amount: const Money(1),
          kind: TransactionKind.refund,
          direction: EntryDirection.credit,
        ),
      ];
      for (final rows in [
        transactions,
        transactions.reversed,
        [transactions[1], transactions[0], transactions[2]],
      ]) {
        for (final view in LedgerView.values) {
          final report = _calculator.report(
            accounts: [_account()],
            transactions: rows,
            view: view,
          );
          expect(report.total, const Money(_maximum));
          expect(report.byCategory.values.single, const Money(_maximum));
          expect(report.byMonth.values.single.total, const Money(_maximum));
          expect(report.byYear.values.single.total, const Money(_maximum));
        }
      }
    });

    test(
      'balance cancellation includes opening seed and prior-period entries',
      () {
        final accounts = [_account(openingBalance: const Money(_maximum))];
        final transactions = [
          _entry(
            id: 'credit',
            kind: TransactionKind.income,
            direction: EntryDirection.credit,
            amount: const Money(1),
          ),
          _entry(id: 'debit', amount: const Money(1)),
        ];
        for (final from in [null, LocalDate(2026, 1, 2)]) {
          final balance = _calculator.accountBalances(
            accounts: accounts,
            transactions: transactions,
            from: from,
          )['bank']!;
          expect(balance.openingBalance, const Money(_maximum));
          expect(balance.closingBalance, const Money(_maximum));
        }
      },
    );

    test(
      'accepts the negative signed boundary without negating its int value',
      () {
        final refunds = [
          _entry(
            id: 'large-refund',
            amount: const Money(_maximum),
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
          ),
          _entry(
            id: 'one-refund',
            amount: const Money(1),
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
          ),
        ];
        expect(
          _calculator
              .report(accounts: [_account()], transactions: refunds)
              .total,
          const Money(_minimum),
        );
        final debits = [
          _entry(id: 'large', amount: const Money(_maximum)),
          _entry(id: 'one', amount: const Money(1)),
        ];
        expect(
          _calculator
              .accountBalances(
                accounts: [_account()],
                transactions: debits,
              )['bank']!
              .closingBalance,
          const Money(_minimum),
        );
      },
    );

    test('positive and negative report overflow throw instead of wrapping', () {
      for (final refund in [false, true]) {
        final transactions = [
          _entry(
            id: 'large',
            amount: const Money(_maximum),
            kind: refund ? TransactionKind.refund : TransactionKind.expense,
            direction: refund ? EntryDirection.credit : EntryDirection.debit,
          ),
          _entry(
            id: 'excess',
            amount: Money(refund ? 2 : 1),
            kind: refund ? TransactionKind.refund : TransactionKind.expense,
            direction: refund ? EntryDirection.credit : EntryDirection.debit,
          ),
        ];
        for (final view in LedgerView.values) {
          expect(
            () => _calculator.report(
              accounts: [_account()],
              transactions: transactions,
              view: view,
            ),
            throwsRangeError,
          );
        }
      }
    });

    test('positive and negative account balance overflow throw', () {
      for (final negative in [false, true]) {
        final accounts = [
          _account(openingBalance: Money(negative ? _minimum : _maximum)),
        ];
        final transactions = [
          _entry(
            amount: const Money(1),
            kind: TransactionKind.adjustment,
            direction: negative ? EntryDirection.debit : EntryDirection.credit,
          ),
        ];
        expect(
          () => _calculator.accountBalances(
            accounts: accounts,
            transactions: transactions,
          ),
          throwsRangeError,
        );
      }
    });

    test(
      'an overflowing category is rejected even when the grand total fits',
      () {
        expect(
          () => _calculator.report(
            accounts: [_account()],
            transactions: [
              _entry(
                id: 'large',
                amount: const Money(_maximum),
                categoryId: 'a',
              ),
              _entry(id: 'extra', amount: const Money(1), categoryId: 'a'),
              _entry(
                id: 'refund',
                amount: const Money(1),
                categoryId: 'b',
                kind: TransactionKind.refund,
                direction: EntryDirection.credit,
              ),
            ],
          ),
          throwsRangeError,
        );
      },
    );

    test(
      'an overflowing month/year is rejected even when the grand total fits',
      () {
        for (final creditDate in [
          LocalDate(2026, 2, 1),
          LocalDate(2027, 1, 1),
        ]) {
          expect(
            () => _calculator.report(
              accounts: [_account()],
              transactions: [
                _entry(id: 'large', amount: const Money(_maximum)),
                _entry(id: 'extra', amount: const Money(1)),
                _entry(
                  id: 'refund',
                  date: creditDate,
                  amount: const Money(1),
                  kind: TransactionKind.refund,
                  direction: EntryDirection.credit,
                ),
              ],
            ),
            throwsRangeError,
          );
        }
      },
    );
  });
}

Account _account({
  String id = 'bank',
  String name = 'Account',
  AccountType type = AccountType.bank,
  Money openingBalance = Money.zero,
  LocalDate? openingDate,
  bool archived = false,
}) => Account(
  id: id,
  name: name,
  type: type,
  openingBalance: openingBalance,
  openingDate: openingDate ?? LocalDate(2026, 1, 1),
  archived: archived,
);

LedgerTransaction _entry({
  String id = 'entry',
  String accountId = 'bank',
  LocalDate? date,
  Money amount = const Money(100),
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.expense,
  String? categoryId,
  String? linkGroupId,
  String? originalTransactionId,
  String? importBatchId,
  String narration = '',
  String source = 'manual',
  String? merchant,
}) => LedgerTransaction(
  id: id,
  merchant: merchant,
  accountId: accountId,
  date: date ?? LocalDate(2026, 1, 1),
  amount: amount,
  direction: direction,
  kind: kind,
  categoryId: categoryId,
  linkGroupId: linkGroupId,
  originalTransactionId: originalTransactionId,
  importBatchId: importBatchId,
  narration: narration,
  source: source,
  createdAt: _auditTime,
  updatedAt: _auditTime,
);
