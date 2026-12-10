import 'package:expense_manager/app/investments/investments_providers.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/ledger_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('txnLinked has friendly copy', () {
    expect(
      investmentErrorMessage(
        const InvestmentException(InvestmentProblem.txnLinked),
      ),
      'This transaction is linked to a bank entry, so it cannot be changed or '
      'deleted here.',
    );
  });

  test('entryLinked has friendly copy', () {
    expect(
      investmentErrorMessage(
        const InvestmentException(InvestmentProblem.entryLinked),
      ),
      'This bank entry is linked to an investment transaction, so it cannot '
      'be changed here.',
    );
  });

  test('ledgerLink gives a reason for every LinkProblem and for null', () {
    const reasons = {
      null: 'the link rule was not met',
      LinkProblem.noTransactions: 'no investment transaction was chosen',
      LinkProblem.accountType:
          'the bank entry must be on a bank, cash or wallet account',
      LinkProblem.entryKind:
          "the bank entry's type does not match the transactions",
      LinkProblem.txnType: 'this transaction type can never be linked',
      LinkProblem.missingAmount: 'a transaction has no amount',
      LinkProblem.dateWindow: 'the dates are more than 7 days apart',
      LinkProblem.zeroTotal: 'the transactions add up to zero',
      LinkProblem.direction: 'the money moves the other way',
      LinkProblem.amount: 'the amounts do not match exactly',
    };
    expect(reasons.length, LinkProblem.values.length + 1);
    for (final MapEntry(key: problem, value: text) in reasons.entries) {
      expect(linkProblemText(problem), text);
      expect(
        investmentErrorMessage(
          InvestmentException(InvestmentProblem.ledgerLink, link: problem),
        ),
        'These cannot be linked: $text.',
      );
    }
  });

  test('an unrelated problem still gives the generic refusal', () {
    expect(
      investmentErrorMessage(
        const InvestmentException(InvestmentProblem.duplicateIsin),
      ),
      'Refused: duplicateIsin.',
    );
  });
}
