part of 'ai_row_tagging.dart';

/// One row before ordinals and directions are final.
final class _Draft {
  const _Draft({
    required this.date,
    required this.amount,
    required this.evidence,
    required this.balance,
    required this.narration,
    required this.rawText,
    required this.sourcePage,
    required this.sourceLine,
  });

  final LocalDate date;

  /// Always positive.
  final Money amount;

  /// Direction printed with the amount (marker, sign or parentheses).
  final EntryDirection? evidence;
  final Money? balance;
  final String narration;
  final String rawText;
  final int sourcePage;
  final int sourceLine;
}

/// Builds the statement once rules 1–9 have passed. Every value comes from
/// [values], which were parsed from the real words of the document.
ParsedStatement _buildStatement(
  _RowsAnswer answer,
  Map<String, _LineRef> refs,
  _ParsedValues values,
  StatementType statementType,
) {
  // Printed order: (page, first line index). Lines are never shared between
  // rows (rule 3), so the answer index only breaks impossible ties.
  final order = List<int>.generate(answer.rows.length, (i) => i)
    ..sort((a, b) {
      final first = refs[answer.rows[a].lines.first]!;
      final second = refs[answer.rows[b].lines.first]!;
      final byPage = first.pageNumber.compareTo(second.pageNumber);
      if (byPage != 0) return byPage;
      final byLine = first.index.compareTo(second.index);
      return byLine != 0 ? byLine : a.compareTo(b);
    });
  final printed = [
    for (final i in order) _draft(answer.rows[i], values.rows[i], refs),
  ];

  final chain = _chainDirections(printed, values.opening, statementType);
  final directions = <EntryDirection?>[];
  final contradictory = <bool>[];
  for (var i = 0; i < printed.length; i++) {
    final marker = printed[i].evidence;
    final fromChain = chain.directions[i];
    final conflict = marker != null && fromChain != null && marker != fromChain;
    contradictory.add(conflict);
    directions.add(conflict ? null : marker ?? fromChain);
  }
  _applyOneSidedMarking(
    printed,
    directions,
    contradictory: contradictory,
    opening: values.opening,
    closing: values.closing,
    statementType: statementType,
  );

  final indexes = List<int>.generate(printed.length, (i) => i);
  final chronological = chain.newestFirst ? indexes.reversed.toList() : indexes;
  final rows = <ParsedRow>[];
  for (var ordinal = 0; ordinal < chronological.length; ordinal++) {
    final i = chronological[ordinal];
    final draft = printed[i];
    final direction = directions[i];
    rows.add(
      ParsedRow(
        ordinal: ordinal,
        narration: draft.narration,
        date: draft.date,
        amount: draft.amount,
        direction: direction,
        runningBalance: draft.balance,
        sourcePage: draft.sourcePage,
        sourceLine: draft.sourceLine,
        raw: {'text': draft.rawText},
        issues: [
          if (draft.narration.isEmpty)
            ImportIssue(
              'invalid_narration',
              'Narration is missing.',
              rowOrdinal: ordinal,
            ),
          if (contradictory[i])
            ImportIssue(
              'contradictory_direction',
              'The amount marker contradicts the running balance.',
              rowOrdinal: ordinal,
            )
          else if (direction == null)
            ImportIssue(
              'ambiguous_direction',
              'The direction of this row could not be established. '
                  'Set it in review.',
              rowOrdinal: ordinal,
            ),
        ],
      ),
    );
  }

  return ParsedStatement(
    parserId: aiRowsParserId,
    metadata: StatementMetadata(
      type: statementType,
      openingBalance: values.opening,
      closingBalance: values.closing,
      periodStart: values.periodStart,
      periodEnd: values.periodEnd,
    ),
    rows: rows,
  );
}

_Draft _draft(_AnswerRow row, _RowValues values, Map<String, _LineRef> refs) {
  final pointed = <(String, int)>{
    for (final p in row.pointers)
      for (var k = p.word; k < p.word + p.count; k++) (p.line, k),
  };
  final narration = <String>[];
  for (final id in row.lines) {
    final words = refs[id]!.real.words;
    for (var k = 0; k < words.length; k++) {
      if (!pointed.contains((id, k))) narration.add(words[k].text);
    }
  }
  final first = refs[row.lines.first]!;
  return _Draft(
    date: values.date,
    amount: values.amount.value.abs(),
    evidence: values.amount.direction,
    balance: values.balance,
    narration: narration.join(' '),
    rawText: row.lines.map((id) => refs[id]!.real.text).join('\n'),
    sourcePage: first.pageNumber,
    sourceLine: first.index + 1,
  );
}

/// The direction of a balance change: for a bank an increase is a credit,
/// for a card (outstanding debt) an increase is a debit. [change] is never
/// zero here (amounts are non-zero and the chain matched them).
EntryDirection _directionOfChange(BigInt change, StatementType type) {
  final increase = change > BigInt.zero;
  return (type == StatementType.bank) == increase
      ? EntryDirection.credit
      : EntryDirection.debit;
}

BigInt _big(Money money) => BigInt.from(money.paise);

/// True when every step of [rows] moves the balance by exactly its amount.
bool _chainHolds(List<_Draft> rows) {
  for (var i = 1; i < rows.length; i++) {
    final change = _big(rows[i].balance!) - _big(rows[i - 1].balance!);
    if (change.abs() != _big(rows[i].amount)) return false;
  }
  return true;
}

/// Rule (b): chain directions in printed order, and whether the chain proved
/// the statement is printed newest first.
({List<EntryDirection?> directions, bool newestFirst}) _chainDirections(
  List<_Draft> printed,
  Money? opening,
  StatementType type,
) {
  final none = List<EntryDirection?>.filled(printed.length, null);
  if (printed.length < 2 || printed.any((r) => r.balance == null)) {
    return (directions: none, newestFirst: false);
  }
  final reversed = printed.reversed.toList();
  final forward = _chainHolds(printed);
  final backward = _chainHolds(reversed);
  if (forward == backward) return (directions: none, newestFirst: false);

  final chronological = forward ? printed : reversed;
  final found = List<EntryDirection?>.filled(printed.length, null);
  for (var i = 1; i < chronological.length; i++) {
    found[i] = _directionOfChange(
      _big(chronological[i].balance!) - _big(chronological[i - 1].balance!),
      type,
    );
  }
  if (opening != null) {
    final change = _big(chronological.first.balance!) - _big(opening);
    if (change.abs() == _big(chronological.first.amount)) {
      found[0] = _directionOfChange(change, type);
    }
  }
  return (
    directions: forward ? found : found.reversed.toList(),
    newestFirst: !forward,
  );
}

/// Rule (c): when exactly one of "every undecided row is a debit" and "every
/// undecided row is a credit" reconciles opening to closing, apply it.
void _applyOneSidedMarking(
  List<_Draft> rows,
  List<EntryDirection?> directions, {
  required List<bool> contradictory,
  required Money? opening,
  required Money? closing,
  required StatementType statementType,
}) {
  if (contradictory.contains(true) ||
      !directions.contains(null) ||
      !rows.any((r) => r.evidence != null) ||
      opening == null ||
      closing == null) {
    return;
  }
  bool reconcilesWith(EntryDirection fill) {
    var debits = BigInt.zero;
    var credits = BigInt.zero;
    for (var i = 0; i < rows.length; i++) {
      if ((directions[i] ?? fill) == EntryDirection.debit) {
        debits += _big(rows[i].amount);
      } else {
        credits += _big(rows[i].amount);
      }
    }
    final net = statementType == StatementType.bank
        ? credits - debits
        : debits - credits;
    return _big(opening) + net == _big(closing);
  }

  final asDebits = reconcilesWith(EntryDirection.debit);
  final asCredits = reconcilesWith(EntryDirection.credit);
  if (asDebits == asCredits) return;
  final fill = asDebits ? EntryDirection.debit : EntryDirection.credit;
  for (var i = 0; i < directions.length; i++) {
    directions[i] ??= fill;
  }
}
