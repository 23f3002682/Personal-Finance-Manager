part of 'ai_row_tagging.dart';

/// A line id resolved to the real line and to the masked line that was sent.
final class _LineRef {
  const _LineRef(this.pageNumber, this.index, this.real, this.sent);

  /// [ExtractedPage.pageNumber] of the line.
  final int pageNumber;

  /// 0-based index into that page's lines (`n - 1` from `p<page>l<n>`).
  final int index;
  final ExtractedLine real;
  final MaskedLine sent;
}

final _lineIdPattern = RegExp(r'^p([1-9][0-9]*)l([1-9][0-9]*)$');

/// Rule 2 (`unknownLine`): every line id the answer names, resolved; null
/// when an id is malformed, was not sent, or is not a line of [doc].
Map<String, _LineRef>? _resolveLineIds(
  _RowsAnswer answer,
  ExtractedDocument doc,
  MaskedDocument sent,
) {
  final sentById = <String, MaskedLine>{
    for (final line in sent.lines) line.id: line,
  };
  final pages = <int, ExtractedPage>{
    for (final page in doc.pages) page.pageNumber: page,
  };
  final refs = <String, _LineRef>{};
  for (final id in answer.allLineIds) {
    if (refs.containsKey(id)) continue;
    final match = _lineIdPattern.firstMatch(id);
    final masked = sentById[id];
    if (match == null || masked == null) return null;
    final pageNumber = int.tryParse(match[1]!);
    final n = int.tryParse(match[2]!);
    final page = pageNumber == null ? null : pages[pageNumber];
    if (page == null || n == null || n > page.lines.length) return null;
    refs[id] = _LineRef(page.pageNumber, n - 1, page.lines[n - 1], masked);
  }
  return refs;
}

/// Rule 3 (`lineReused`).
bool _reusesLine(_RowsAnswer answer) {
  final rowLines = <String>{};
  for (final row in answer.rows) {
    for (final id in row.lines) {
      if (!rowLines.add(id)) return true;
    }
  }
  final others = <String>{};
  for (final id in answer.otherLines) {
    if (rowLines.contains(id) || !others.add(id)) return true;
  }
  return answer.summaryPointers.any((p) => rowLines.contains(p.line));
}

/// Rule 4 (`badRowShape`).
bool _hasBadRowShape(_RowsAnswer answer, Map<String, _LineRef> refs) {
  for (final row in answer.rows) {
    final first = refs[row.lines.first]!;
    var previous = first;
    for (final id in row.lines.skip(1)) {
      final ref = refs[id]!;
      if (ref.pageNumber != first.pageNumber || ref.index <= previous.index) {
        return true;
      }
      previous = ref;
    }
    if (previous.index - first.index > 8) return true;
    if (row.date.line != row.lines.first ||
        row.amount.line != row.lines.first) {
      return true;
    }
    final balance = row.balance;
    if (balance != null && !row.lines.contains(balance.line)) return true;
    if (_anyOverlap(row.pointers.toList())) return true;
  }
  return false;
}

/// Rule 5 (`badPointer`).
bool _hasBadPointer(_RowsAnswer answer, Map<String, _LineRef> refs) {
  bool fits(_Pointer p) {
    final n = refs[p.line]!.real.words.length;
    // Written so that a huge `word` cannot overflow.
    return p.word >= 0 && p.word < n && p.count <= n - p.word;
  }

  for (final row in answer.rows) {
    if (!row.pointers.every(fits)) return true;
  }
  final summary = answer.summaryPointers.toList();
  return !summary.every(fits) || _anyOverlap(summary);
}

/// True when two of [pointers] on the same line share a word.
bool _anyOverlap(List<_Pointer> pointers) {
  for (var i = 0; i < pointers.length; i++) {
    for (var j = i + 1; j < pointers.length; j++) {
      final a = pointers[i];
      final b = pointers[j];
      if (a.line != b.line) continue;
      // BigInt: `word` is untrusted here and may be near the int limits.
      final aStart = BigInt.from(a.word);
      final bStart = BigInt.from(b.word);
      if (aStart < bStart + BigInt.from(b.count) &&
          bStart < aStart + BigInt.from(a.count)) {
        return true;
      }
    }
  }
  return false;
}

/// Every pointer of [answer], rows first.
Iterable<_Pointer> _allPointers(_RowsAnswer answer) sync* {
  for (final row in answer.rows) {
    yield* row.pointers;
  }
  yield* answer.summaryPointers;
}

/// Rule 6 (`pointerToMasked`): a pointed word whose digits the masker hid
/// (the model could not have seen a date or amount there).
bool _pointsAtMasked(_RowsAnswer answer, Map<String, _LineRef> refs) {
  for (final p in _allPointers(answer)) {
    final ref = refs[p.line]!;
    for (var k = p.word; k < p.word + p.count; k++) {
      if (k >= ref.sent.words.length) return true;
      if (_asciiDigits(ref.real.words[k].text) !=
          _asciiDigits(ref.sent.words[k].text)) {
        return true;
      }
    }
  }
  return false;
}

String _asciiDigits(String text) {
  final out = StringBuffer();
  for (final unit in text.codeUnits) {
    if (unit >= 0x30 && unit <= 0x39) out.writeCharCode(unit);
  }
  return out.toString();
}

/// The real words of [p] joined by one space. Only after rule 5 passed.
String _realText(_Pointer p, Map<String, _LineRef> refs) => refs[p.line]!
    .real
    .words
    .sublist(p.word, p.word + p.count)
    .map((w) => w.text)
    .join(' ');

/// Values of one row, parsed from the real words only.
final class _RowValues {
  const _RowValues(this.date, this.amount, this.balance);

  final LocalDate date;
  final ParsedAmount amount;
  final Money? balance;
}

/// Every value of the statement, parsed from the real words only.
final class _ParsedValues {
  const _ParsedValues({
    required this.rows,
    required this.opening,
    required this.closing,
    required this.periodStart,
    required this.periodEnd,
  });

  /// Same order as the answer's rows.
  final List<_RowValues> rows;
  final Money? opening;
  final Money? closing;
  final LocalDate? periodStart;
  final LocalDate? periodEnd;
}

/// Rule 7 (`unparseable`): every pointed value parsed, or null.
_ParsedValues? _parseValues(
  _RowsAnswer answer,
  Map<String, _LineRef> refs, {
  required StatementType statementType,
  required DateOrder dateOrder,
}) {
  final card = statementType == StatementType.creditCard;
  LocalDate? date(_Pointer p) => parseStatementDate(
    _realText(p, refs),
    order: dateOrder,
    twoDigitYearCentury: 2000,
    allowTrailingTime: true,
  );
  Money? balance(_Pointer p) {
    final text = _realText(p, refs);
    return (card ? parseCardSummaryAmount(text) : parseStatementAmount(text))
        ?.value;
  }

  final rows = <_RowValues>[];
  for (final row in answer.rows) {
    final rowDate = date(row.date);
    final amount = parseStatementAmount(
      _realText(row.amount, refs),
      creditCardRow: card,
    );
    final b = row.balance;
    final rowBalance = b == null ? null : balance(b);
    if (rowDate == null ||
        amount == null ||
        amount.value.isZero ||
        // The smallest Money has no positive counterpart.
        amount.value.paise == _minInt64 ||
        (b != null && rowBalance == null)) {
      return null;
    }
    rows.add(_RowValues(rowDate, amount, rowBalance));
  }

  final opening = answer.openingBalance;
  final closing = answer.closingBalance;
  final start = answer.periodStart;
  final end = answer.periodEnd;
  final values = _ParsedValues(
    rows: rows,
    opening: opening == null ? null : balance(opening),
    closing: closing == null ? null : balance(closing),
    periodStart: start == null ? null : date(start),
    periodEnd: end == null ? null : date(end),
  );
  if ((opening != null && values.opening == null) ||
      (closing != null && values.closing == null) ||
      (start != null && values.periodStart == null) ||
      (end != null && values.periodEnd == null)) {
    return null;
  }
  if (values.periodStart != null &&
      values.periodEnd != null &&
      values.periodStart!.isAfter(values.periodEnd!)) {
    return null;
  }
  return values;
}

const int _minInt64 = -0x7FFFFFFFFFFFFFFF - 1;

/// Rule 8 (`uncoveredLine`): a transaction-looking line of [doc] that is
/// neither a row line, nor listed or pointed at outside its page's row span.
bool _leavesLineUncovered(
  _RowsAnswer answer,
  Map<String, _LineRef> refs,
  ExtractedDocument doc,
  DateOrder dateOrder,
) {
  final rowLines = <(int, int)>{};
  final spans = <int, (int, int)>{};
  for (final row in answer.rows) {
    for (final id in row.lines) {
      final ref = refs[id]!;
      rowLines.add((ref.pageNumber, ref.index));
      final span = spans[ref.pageNumber];
      spans[ref.pageNumber] = span == null
          ? (ref.index, ref.index)
          : (
              ref.index < span.$1 ? ref.index : span.$1,
              ref.index > span.$2 ? ref.index : span.$2,
            );
    }
  }
  (int, int) key(String id) => (refs[id]!.pageNumber, refs[id]!.index);
  final listed = {for (final id in answer.otherLines) key(id)};
  final summary = {for (final p in answer.summaryPointers) key(p.line)};

  for (final page in doc.pages) {
    final span = spans[page.pageNumber];
    for (var i = 0; i < page.lines.length; i++) {
      if (!looksLikeTransactionLine(page.lines[i], order: dateOrder)) continue;
      final here = (page.pageNumber, i);
      if (rowLines.contains(here)) continue;
      final outsideSpan = span == null || i < span.$1 || i > span.$2;
      if (outsideSpan && (listed.contains(here) || summary.contains(here))) {
        continue;
      }
      return true;
    }
  }
  return false;
}
