import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/ledger_links.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _T = InvestmentTxnType;
typedef _K = TransactionKind;

LinkEntryFacts _entry({
  String date = '2024-05-10',
  required int paise,
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.investment,
  AccountType accountType = AccountType.bank,
}) => LinkEntryFacts(
  date: LocalDate.parse(date),
  amount: Money(paise),
  direction: direction,
  kind: kind,
  accountType: accountType,
);

LinkTxnFacts _txn(_T type, int? paise, {String date = '2024-05-10'}) =>
    LinkTxnFacts(
      date: LocalDate.parse(date),
      type: type,
      amount: paise == null ? null : Money(paise),
    );

const _rs10000 = 1000000; // ₹10,000.00 in paise

void main() {
  group('linkableTypes', () {
    test('investment and income kinds', () {
      expect(linkableTypes(_K.investment), {
        _T.buy,
        _T.sip,
        _T.sell,
        _T.maturity,
        _T.charge,
      });
      expect(linkableTypes(_K.income), {_T.dividendPayout, _T.interest});
    });

    test('every other kind → empty', () {
      for (final kind in _K.values) {
        if (kind == _K.investment || kind == _K.income) continue;
        expect(linkableTypes(kind), isEmpty, reason: kind.name);
      }
    });
  });

  group('valid groups → null', () {
    test('one sip = entry amount, same day, debit, bank', () {
      expect(
        ledgerLinkProblem(_entry(paise: 2500000), [_txn(_T.sip, 2500000)]),
        isNull,
      );
    });

    test('cash and wallet accounts', () {
      for (final type in [AccountType.cash, AccountType.wallet]) {
        expect(
          ledgerLinkProblem(_entry(paise: 2500000, accountType: type), [
            _txn(_T.sip, 2500000),
          ]),
          isNull,
          reason: type.name,
        );
      }
    });

    test('buy ₹10,000.00 + charge ₹0.50 ↔ debit ₹10,000.50', () {
      expect(
        ledgerLinkProblem(_entry(paise: _rs10000 + 50), [
          _txn(_T.buy, _rs10000),
          _txn(_T.charge, 50),
        ]),
        isNull,
      );
    });

    test('sell ₹10,000 + charge ₹50 (exit load) ↔ credit ₹9,950', () {
      expect(
        ledgerLinkProblem(
          _entry(paise: 995000, direction: EntryDirection.credit),
          [_txn(_T.sell, _rs10000), _txn(_T.charge, 5000)],
        ),
        isNull,
      );
    });

    test('maturity ↔ investment credit', () {
      expect(
        ledgerLinkProblem(
          _entry(paise: 500000, direction: EntryDirection.credit),
          [_txn(_T.maturity, 500000)],
        ),
        isNull,
      );
    });

    test('dividend_payout and interest ↔ income credit', () {
      for (final type in [_T.dividendPayout, _T.interest]) {
        expect(
          ledgerLinkProblem(
            _entry(
              paise: 12345,
              direction: EntryDirection.credit,
              kind: _K.income,
            ),
            [_txn(type, 12345)],
          ),
          isNull,
          reason: type.name,
        );
      }
    });

    test('two holdings\' sips summing to one debit', () {
      expect(
        ledgerLinkProblem(_entry(paise: 1500000), [
          _txn(_T.sip, 1000000),
          _txn(_T.sip, 500000),
        ]),
        isNull,
      );
    });

    test('a zero-amount charge in a group changes nothing', () {
      expect(
        ledgerLinkProblem(_entry(paise: 2500000), [
          _txn(_T.sip, 2500000),
          _txn(_T.charge, 0),
        ]),
        isNull,
      );
    });

    test('mixed buy + sell nets to the entry', () {
      expect(
        ledgerLinkProblem(_entry(paise: 300000), [
          _txn(_T.buy, _rs10000),
          _txn(_T.sell, 700000),
        ]),
        isNull,
      );
    });
  });

  group('one test per code', () {
    test('noTransactions', () {
      expect(
        ledgerLinkProblem(_entry(paise: 100), const []),
        LinkProblem.noTransactions,
      );
    });

    test('accountType: creditCard and loan', () {
      for (final type in [AccountType.creditCard, AccountType.loan]) {
        expect(
          ledgerLinkProblem(_entry(paise: 100, accountType: type), [
            _txn(_T.sip, 100),
          ]),
          LinkProblem.accountType,
          reason: type.name,
        );
      }
    });

    test('entryKind: every kind except investment and income', () {
      for (final kind in _K.values) {
        if (kind == _K.investment || kind == _K.income) continue;
        expect(
          ledgerLinkProblem(_entry(paise: 100, kind: kind), [
            _txn(_T.sip, 100),
          ]),
          LinkProblem.entryKind,
          reason: kind.name,
        );
      }
    });

    test('txnType: dividend_payout ↔ investment entry', () {
      expect(
        ledgerLinkProblem(
          _entry(paise: 100, direction: EntryDirection.credit),
          [_txn(_T.dividendPayout, 100)],
        ),
        LinkProblem.txnType,
      );
    });

    test('txnType: buy ↔ income entry', () {
      expect(
        ledgerLinkProblem(
          _entry(paise: 100, direction: EntryDirection.credit, kind: _K.income),
          [_txn(_T.buy, 100)],
        ),
        LinkProblem.txnType,
      );
    });

    test('txnType: every never-linkable type on an investment entry', () {
      for (final type in [
        _T.switchIn,
        _T.switchOut,
        _T.opening,
        _T.dividendReinvest,
        _T.adjustAdd,
        _T.adjustRemove,
      ]) {
        expect(
          ledgerLinkProblem(_entry(paise: 100), [_txn(type, 100)]),
          LinkProblem.txnType,
          reason: type.name,
        );
      }
    });

    test('missingAmount: buy with no amount', () {
      expect(
        ledgerLinkProblem(_entry(paise: 100), [_txn(_T.buy, null)]),
        LinkProblem.missingAmount,
      );
    });

    test('zeroTotal: buy ₹100 + sell ₹100', () {
      expect(
        ledgerLinkProblem(_entry(paise: 10000), [
          _txn(_T.buy, 10000),
          _txn(_T.sell, 10000),
        ]),
        LinkProblem.zeroTotal,
      );
    });

    test('zeroTotal: a zero-amount charge alone', () {
      expect(
        ledgerLinkProblem(_entry(paise: 100), [_txn(_T.charge, 0)]),
        LinkProblem.zeroTotal,
      );
    });

    test('direction: sell + exit load ↔ debit ₹9,950', () {
      expect(
        ledgerLinkProblem(_entry(paise: 995000), [
          _txn(_T.sell, _rs10000),
          _txn(_T.charge, 5000),
        ]),
        LinkProblem.direction,
      );
    });

    test('direction: sip ↔ credit', () {
      expect(
        ledgerLinkProblem(
          _entry(paise: 100, direction: EntryDirection.credit),
          [_txn(_T.sip, 100)],
        ),
        LinkProblem.direction,
      );
    });

    test('amount: buy + charge ↔ ₹10,000.00, ₹10,000.49, ₹10,000.51', () {
      for (final paise in [_rs10000, _rs10000 + 49, _rs10000 + 51]) {
        expect(
          ledgerLinkProblem(_entry(paise: paise), [
            _txn(_T.buy, _rs10000),
            _txn(_T.charge, 50),
          ]),
          LinkProblem.amount,
          reason: '$paise',
        );
      }
    });
  });

  group('date window (inclusive, $linkWindowDays days)', () {
    LinkProblem? at(String entryDate, String txnDate) => ledgerLinkProblem(
      _entry(date: entryDate, paise: 100),
      [_txn(_T.sip, 100, date: txnDate)],
    );

    test('7 days before and after → null', () {
      expect(at('2024-05-10', '2024-05-03'), isNull);
      expect(at('2024-05-10', '2024-05-17'), isNull);
    });

    test('8 days either side → dateWindow', () {
      expect(at('2024-05-10', '2024-05-02'), LinkProblem.dateWindow);
      expect(at('2024-05-10', '2024-05-18'), LinkProblem.dateWindow);
    });

    test('across a month end: 31 Jan ↔ 7 Feb', () {
      expect(at('2024-01-31', '2024-02-07'), isNull);
      expect(at('2024-02-07', '2024-01-31'), isNull);
      expect(at('2024-01-31', '2024-02-08'), LinkProblem.dateWindow);
    });

    test('across a leap day', () {
      expect(at('2024-02-25', '2024-03-03'), isNull);
      expect(at('2024-02-24', '2024-03-03'), LinkProblem.dateWindow);
    });

    test('across the financial year end 31 Mar → 1 Apr', () {
      expect(at('2024-03-31', '2024-04-01'), isNull);
      expect(at('2024-03-28', '2024-04-04'), isNull);
      expect(at('2024-03-27', '2024-04-04'), LinkProblem.dateWindow);
    });
  });

  group('the earliest code wins', () {
    test('accountType before txnType', () {
      expect(
        ledgerLinkProblem(_entry(paise: 100, accountType: AccountType.loan), [
          _txn(_T.switchIn, 100),
        ]),
        LinkProblem.accountType,
      );
    });

    test('dateWindow on txn 1 before txnType on txn 2', () {
      expect(
        ledgerLinkProblem(_entry(paise: 200), [
          _txn(_T.sip, 100, date: '2024-06-30'),
          _txn(_T.switchIn, 100),
        ]),
        LinkProblem.dateWindow,
      );
    });

    test('txnType before missingAmount within one txn', () {
      expect(
        ledgerLinkProblem(_entry(paise: 100), [_txn(_T.switchIn, null)]),
        LinkProblem.txnType,
      );
    });

    test('missingAmount before dateWindow within one txn', () {
      expect(
        ledgerLinkProblem(_entry(paise: 100), [
          _txn(_T.sip, null, date: '2024-01-01'),
        ]),
        LinkProblem.missingAmount,
      );
    });

    test('direction before amount', () {
      expect(
        ledgerLinkProblem(
          _entry(paise: 999, direction: EntryDirection.credit),
          [_txn(_T.sip, 100)],
        ),
        LinkProblem.direction,
      );
    });
  });
}
