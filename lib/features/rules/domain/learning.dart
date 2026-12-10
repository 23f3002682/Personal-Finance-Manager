import '../../personal/domain/models.dart';
import 'payee.dart';
import 'rule.dart';

/// Why a manual correction cannot become a standing rule.
enum NoProposalReason {
  noPayee,
  tooShort,
  tooBroad,
  tooLong,
  kindNotLearnable,
  directionMismatch,
  nothingToLearn,
}

/// Outcome of [proposeRule]: either a [RuleProposal] or a [NoProposal].
sealed class LearningResult {
  const LearningResult();
}

/// A suggested "always do this for this payee" rule. Nothing is saved or asked.
final class RuleProposal extends LearningResult {
  RuleProposal({
    required this.payeeKey,
    required List<RuleCondition> conditions,
    required this.actions,
    required this.suggestedName,
  }) : conditions = List<RuleCondition>.unmodifiable(conditions);

  final String payeeKey;
  final List<RuleCondition> conditions;
  final RuleActions actions;
  final String suggestedName;
}

/// No safe rule can be learned; [reason] says why.
final class NoProposal extends LearningResult {
  const NoProposal(this.reason);

  final NoProposalReason reason;
}

/// Payment rails, filler words and bank names that are never a payee on their own.
const Set<String> learningStopWords = {
  // rails and filler
  'upi', 'neft', 'imps', 'rtgs', 'pos', 'ach', 'nach', 'ecs', 'atm',
  'payment', 'transfer', 'txn', 'ref', 'to', 'from', 'by', 'dr', 'cr',
  // banks
  'bank', 'hdfc', 'icici', 'sbi', 'axis', 'kotak', 'idfc', 'indusind', 'pnb',
  'bob', 'canara', 'idbi', 'federal', 'rbl', 'yes',
};

const int _maxText = 80;

/// Proposes a rule from one manual classification; never throws.
LearningResult proposeRule({
  required String narration,
  required EntryDirection direction,
  required TransactionKind kind,
  String? categoryId,
  String? merchant,
  String? incomeSourceId,
}) {
  try {
    return _propose(
      narration: narration,
      direction: direction,
      kind: kind,
      categoryId: categoryId,
      merchant: merchant,
      incomeSourceId: incomeSourceId,
    );
  } on ArgumentError {
    return const NoProposal(NoProposalReason.nothingToLearn);
  }
}

LearningResult _propose({
  required String narration,
  required EntryDirection direction,
  required TransactionKind kind,
  String? categoryId,
  String? merchant,
  String? incomeSourceId,
}) {
  final key = normalizePayee(narration);
  if (key.isEmpty) return const NoProposal(NoProposalReason.noPayee);
  if (key.length > _maxText) return const NoProposal(NoProposalReason.tooLong);
  if (_asciiLetterCount(key) < 3) {
    return const NoProposal(NoProposalReason.tooShort);
  }
  if (_isTooBroad(key)) return const NoProposal(NoProposalReason.tooBroad);

  final isExpense = kind == TransactionKind.expense;
  final isIncome = kind == TransactionKind.income;
  final isInvestment = kind == TransactionKind.investment;
  if (!isExpense && !isIncome && !isInvestment) {
    return const NoProposal(NoProposalReason.kindNotLearnable);
  }
  final needed = isIncome ? EntryDirection.credit : EntryDirection.debit;
  if (direction != needed) {
    return const NoProposal(NoProposalReason.directionMismatch);
  }

  final cleanMerchant = _cleanMerchant(merchant);
  final actions = RuleActions(
    kind: kind,
    categoryId: (isExpense || isIncome) ? categoryId : null,
    merchant: cleanMerchant,
    incomeSourceId: isIncome ? incomeSourceId : null,
  );
  return RuleProposal(
    payeeKey: key,
    conditions: [PayeeEquals(key), DirectionIs(direction)],
    actions: actions,
    suggestedName: cleanMerchant ?? key,
  );
}

String? _cleanMerchant(String? merchant) {
  final trimmed = merchant?.trim();
  if (trimmed == null || trimmed.isEmpty || trimmed.length > _maxText) {
    return null;
  }
  return trimmed;
}

bool _isAsciiLetter(int c) =>
    (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A);

bool _isAsciiDigit(int c) => c >= 0x30 && c <= 0x39;

int _asciiLetterCount(String text) {
  var count = 0;
  for (var i = 0; i < text.length; i++) {
    if (_isAsciiLetter(text.codeUnitAt(i))) count++;
  }
  return count;
}

/// True when every word (run of ASCII letters/digits) is digits-only or a stop word.
bool _isTooBroad(String key) {
  var start = -1;
  var sawWord = false;
  for (var i = 0; i <= key.length; i++) {
    final c = i < key.length ? key.codeUnitAt(i) : 0;
    final inWord = _isAsciiLetter(c) || _isAsciiDigit(c);
    if (inWord) {
      if (start < 0) start = i;
      continue;
    }
    if (start >= 0) {
      sawWord = true;
      if (!_isBroadWord(key.substring(start, i))) return false;
      start = -1;
    }
  }
  return sawWord;
}

bool _isBroadWord(String word) {
  var allDigits = true;
  for (var i = 0; i < word.length; i++) {
    if (!_isAsciiDigit(word.codeUnitAt(i))) {
      allDigits = false;
      break;
    }
  }
  return allDigits || learningStopWords.contains(word);
}
