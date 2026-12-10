import '../../personal/domain/models.dart';
import 'import_draft.dart';
import 'statement_models.dart';

/// One candidate counter-leg on another account for an imported movement row.
final class PairCandidate {
  /// Creates an immutable cross-account pair candidate with ranking [score].
  const PairCandidate({
    required this.entryId,
    required this.accountId,
    required this.kind,
    required this.score,
  });

  /// ID of the candidate imported entry on the other account.
  final String entryId;

  /// Account ID owning the candidate entry.
  final String accountId;

  /// Movement kind (`cardPayment` or `transfer`) that links this pair.
  final TransactionKind kind;

  /// Ranking score (higher is more likely); ties keep all candidates.
  final int score;

  @override
  bool operator ==(Object other) =>
      other is PairCandidate &&
      other.entryId == entryId &&
      other.accountId == accountId &&
      other.kind == kind &&
      other.score == score;

  @override
  int get hashCode => Object.hash(entryId, accountId, kind, score);
}

/// Ranked cross-account pair suggestions for one staged draft row.
final class PairSuggestion {
  /// Creates an immutable list of pair [candidates] for row [ordinal].
  PairSuggestion({
    required this.ordinal,
    required List<PairCandidate> candidates,
  }) : candidates = List.unmodifiable(candidates);

  /// Ordinal of the eligible draft row.
  final int ordinal;

  /// Candidate counter-legs sorted by descending score, then ascending entry ID.
  final List<PairCandidate> candidates;
}

const _paymentKeywords = <String>[
  'cc payment',
  'credit card',
  'card payment',
  'billdesk',
  'autopay',
  'payment received',
  'thank you',
];

final RegExp _credWordPattern = RegExp(r'\bcred\b');
final RegExp _whitespacePattern = RegExp(r'\s+');

/// Suggests unlinked, unclassified imported entries on other accounts within ±5
/// days as `cardPayment` or `transfer` pair legs for eligible draft [rows].
List<PairSuggestion> suggestPairs({
  required String accountId,
  required AccountType accountType,
  required List<ParsedRow> rows,
  required Map<int, RowDecision> decisions,
  required List<LedgerTransaction> candidates,
  required List<Account> accounts,
  required Map<String, String> accountLast4,
}) {
  final accountTypes = {
    for (final account in accounts) account.id: account.type,
  };
  final rowLast4 = accountLast4[accountId];
  final suggestions = <PairSuggestion>[];

  for (final row in rows) {
    final decision = decisions[row.ordinal];
    if (decision == null) {
      throw ArgumentError('Missing decision for row ordinal ${row.ordinal}.');
    }
    if (!row.isValid ||
        decision.action != RowAction.create ||
        decision.kind != TransactionKind.unclassified ||
        decision.movement != null) {
      continue;
    }

    final rowDate = row.date!;
    final rowAmount = row.amount!;
    final rowDirection = row.direction!;
    final normalizedRowNarration = _normalizeNarration(row.narration);
    final rowHasKeyword = _hasPaymentKeyword(normalizedRowNarration);
    final rowCandidates = <PairCandidate>[];

    for (final entry in candidates) {
      if (entry.accountId == accountId ||
          entry.source != 'import' ||
          entry.kind != TransactionKind.unclassified ||
          entry.linkGroupId != null ||
          entry.originalTransactionId != null ||
          entry.direction == rowDirection ||
          entry.amount != rowAmount) {
        continue;
      }

      final otherType = accountTypes[entry.accountId];
      if (otherType == null) continue;

      final dateDiff = entry.date.differenceInDays(rowDate).abs();
      if (dateDiff > 5) continue;

      final fromType = rowDirection == EntryDirection.debit
          ? accountType
          : otherType;
      final toType = rowDirection == EntryDirection.debit
          ? otherType
          : accountType;
      final pairKind = _movementKindForPair(fromType, toType);
      if (pairKind == null) continue;

      var score = 5 - dateDiff;
      final candidateLast4 = accountLast4[entry.accountId];
      final hasLast4Match =
          (candidateLast4 != null &&
              candidateLast4.isNotEmpty &&
              row.narration.contains(candidateLast4)) ||
          (rowLast4 != null &&
              rowLast4.isNotEmpty &&
              entry.narration.contains(rowLast4));
      if (hasLast4Match) score += 3;

      if (rowHasKeyword ||
          _hasPaymentKeyword(_normalizeNarration(entry.narration))) {
        score += 2;
      }

      rowCandidates.add(
        PairCandidate(
          entryId: entry.id,
          accountId: entry.accountId,
          kind: pairKind,
          score: score,
        ),
      );
    }

    if (rowCandidates.isNotEmpty) {
      rowCandidates.sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        return a.entryId.compareTo(b.entryId);
      });
      suggestions.add(
        PairSuggestion(ordinal: row.ordinal, candidates: rowCandidates),
      );
    }
  }

  return List.unmodifiable(suggestions);
}

/// Mirrors `LedgerValidator.checkMovementAccounts` for pairing eligibility.
TransactionKind? _movementKindForPair(AccountType from, AccountType to) {
  if (from == AccountType.creditCard || to == AccountType.creditCard) {
    final cashLikeFrom =
        from == AccountType.bank ||
        from == AccountType.cash ||
        from == AccountType.wallet;
    if (cashLikeFrom && to == AccountType.creditCard) {
      return TransactionKind.cardPayment;
    }
    return null;
  }
  return TransactionKind.transfer;
}

String _normalizeNarration(String value) =>
    value.trim().toLowerCase().replaceAll(_whitespacePattern, ' ');

bool _hasPaymentKeyword(String normalizedNarration) {
  if (normalizedNarration.isEmpty) return false;
  if (_credWordPattern.hasMatch(normalizedNarration)) return true;
  for (final keyword in _paymentKeywords) {
    if (normalizedNarration.contains(keyword)) return true;
  }
  return false;
}
