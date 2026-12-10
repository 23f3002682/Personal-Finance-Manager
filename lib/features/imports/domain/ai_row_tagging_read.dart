part of 'ai_row_tagging.dart';

/// One pointer from the answer: a line id, a first word index and a count.
/// Nothing about it is trusted until rules 2–6 have passed.
final class _Pointer {
  const _Pointer(this.line, this.word, this.count);

  final String line;
  final int word;
  final int count;
}

/// One row of the answer, typed but not yet checked against the document.
final class _AnswerRow {
  const _AnswerRow({
    required this.lines,
    required this.date,
    required this.amount,
    required this.balance,
  });

  final List<String> lines;
  final _Pointer date;
  final _Pointer amount;
  final _Pointer? balance;

  Iterable<_Pointer> get pointers sync* {
    yield date;
    yield amount;
    final b = balance;
    if (b != null) yield b;
  }
}

/// The whole answer, typed (rule 1 passed).
final class _RowsAnswer {
  const _RowsAnswer({
    required this.rows,
    required this.otherLines,
    required this.openingBalance,
    required this.closingBalance,
    required this.periodStart,
    required this.periodEnd,
  });

  final List<_AnswerRow> rows;
  final List<String> otherLines;
  final _Pointer? openingBalance;
  final _Pointer? closingBalance;
  final _Pointer? periodStart;
  final _Pointer? periodEnd;

  /// The summary pointers that are present.
  Iterable<_Pointer> get summaryPointers sync* {
    for (final p in [openingBalance, closingBalance, periodStart, periodEnd]) {
      if (p != null) yield p;
    }
  }

  /// Every line id the answer names, in any role.
  Iterable<String> get allLineIds sync* {
    for (final row in rows) {
      yield* row.lines;
      for (final p in row.pointers) {
        yield p.line;
      }
    }
    yield* otherLines;
    for (final p in summaryPointers) {
      yield p.line;
    }
  }
}

const _topLevelKeys = {
  'rows',
  'otherLines',
  'openingBalance',
  'closingBalance',
  'periodStart',
  'periodEnd',
};
const _rowKeys = {'lines', 'date', 'amount', 'balance'};
const _pointerKeys = {'line', 'word', 'count'};
const _maxListLength = 2000;
const _maxRowLines = 6;
const _maxDateWords = 3;
const _maxAmountWords = 2;

bool _keysWithin(Map<Object?, Object?> map, Set<String> allowed) =>
    map.keys.every((k) => k is String && allowed.contains(k));

/// Rule 1: the typed answer, or null when any schema rule fails.
_RowsAnswer? _readRowsAnswer(Map<String, Object?> answer) {
  if (!_keysWithin(answer, _topLevelKeys) ||
      !answer.containsKey('rows') ||
      !answer.containsKey('otherLines')) {
    return null;
  }
  final rawRows = answer['rows'];
  if (rawRows is! List || rawRows.length > _maxListLength) return null;
  final rows = <_AnswerRow>[];
  for (final item in rawRows) {
    final row = _readRow(item);
    if (row == null) return null;
    rows.add(row);
  }
  final otherLines = _readLineIds(answer['otherLines'], min: 0);
  if (otherLines == null) return null;
  final opening = _readOptionalPointer(answer, 'openingBalance', 2);
  final closing = _readOptionalPointer(answer, 'closingBalance', 2);
  final start = _readOptionalPointer(answer, 'periodStart', 3);
  final end = _readOptionalPointer(answer, 'periodEnd', 3);
  if (!opening.ok || !closing.ok || !start.ok || !end.ok) return null;
  return _RowsAnswer(
    rows: rows,
    otherLines: otherLines,
    openingBalance: opening.pointer,
    closingBalance: closing.pointer,
    periodStart: start.pointer,
    periodEnd: end.pointer,
  );
}

_AnswerRow? _readRow(Object? raw) {
  if (raw is! Map ||
      !_keysWithin(raw, _rowKeys) ||
      !raw.containsKey('lines') ||
      !raw.containsKey('date') ||
      !raw.containsKey('amount')) {
    return null;
  }
  final rawLines = raw['lines'];
  if (rawLines is! List || rawLines.length > _maxRowLines) return null;
  final lines = _readLineIds(rawLines, min: 1);
  final date = _readPointer(raw['date'], _maxDateWords);
  final amount = _readPointer(raw['amount'], _maxAmountWords);
  final balance = _readOptionalPointer(raw, 'balance', _maxAmountWords);
  if (lines == null || date == null || amount == null || !balance.ok) {
    return null;
  }
  return _AnswerRow(
    lines: lines,
    date: date,
    amount: amount,
    balance: balance.pointer,
  );
}

/// A list of [min]–2,000 strings, or null.
List<String>? _readLineIds(Object? raw, {required int min}) {
  if (raw is! List || raw.length < min || raw.length > _maxListLength) {
    return null;
  }
  final ids = <String>[];
  for (final item in raw) {
    if (item is! String) return null;
    ids.add(item);
  }
  return ids;
}

/// `ok` is false only when [key] is present and not a valid pointer (a
/// present `null` included).
({bool ok, _Pointer? pointer}) _readOptionalPointer(
  Map<Object?, Object?> map,
  String key,
  int maxCount,
) {
  if (!map.containsKey(key)) return (ok: true, pointer: null);
  final pointer = _readPointer(map[key], maxCount);
  return (ok: pointer != null, pointer: pointer);
}

/// A map with exactly `line` (String), `word` (int) and `count` (int,
/// 1–[maxCount]), or null.
_Pointer? _readPointer(Object? raw, int maxCount) {
  if (raw is! Map ||
      raw.length != _pointerKeys.length ||
      !_keysWithin(raw, _pointerKeys)) {
    return null;
  }
  final line = raw['line'];
  final word = raw['word'];
  final count = raw['count'];
  if (line is! String ||
      word is! int ||
      count is! int ||
      count < 1 ||
      count > maxCount) {
    return null;
  }
  return _Pointer(line, word, count);
}
