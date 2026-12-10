part of 'masking_service.dart';

const int _maxInputRunes = 200000;

const Set<String> _keepWords = <String>{
  'date',
  'txn',
  'transaction',
  'tran',
  'value',
  'dt',
  'description',
  'narration',
  'particulars',
  'remarks',
  'ref',
  'reference',
  'no',
  'cheque',
  'chq',
  'debit',
  'debits',
  'credit',
  'credits',
  'withdrawal',
  'withdrawals',
  'deposit',
  'deposits',
  'amt',
  'amount',
  'balance',
  'running',
  'closing',
  'opening',
  'inr',
  'rs',
  'dr',
  'cr',
  'direction',
  'total',
  'due',
  'minimum',
  'payment',
  'payments',
  'previous',
  'statement',
  'period',
  'from',
  'to',
  'of',
  'brought',
  'carried',
  'forward',
  'purchases',
  'fees',
  'charges',
  'interest',
  'limit',
  'available',
};

const Set<String> _monthNames = <String>{
  'jan',
  'feb',
  'mar',
  'apr',
  'may',
  'jun',
  'jul',
  'aug',
  'sep',
  'sept',
  'oct',
  'nov',
  'dec',
  'january',
  'february',
  'march',
  'april',
  'june',
  'july',
  'august',
  'september',
  'october',
  'november',
  'december',
};

bool _isKeptWord(String word) {
  if (!_isAllAsciiLetters(word) || word.isEmpty) return false;
  final lower = word.toLowerCase();
  return _keepWords.contains(lower) || _monthNames.contains(lower);
}

void _checkRuneLimit(String text) {
  if (text.length <= _maxInputRunes) return;
  if (text.length > _maxInputRunes * 2) {
    throw ArgumentError('Text too long.');
  }
  var count = 0;
  for (final _ in text.runes) {
    count++;
    if (count > _maxInputRunes) {
      throw ArgumentError('Text too long.');
    }
  }
}

String _maskString(String text, {required MaskLevel level}) {
  _checkRuneLimit(text);
  if (text.isEmpty) return '';

  // Split into alternating ASCII whitespace runs and non-whitespace tokens.
  final segments = <String>[];
  final isToken = <bool>[];
  final tokenTexts = <String>[];

  var pos = 0;
  final len = text.length;
  while (pos < len) {
    final wsStart = pos;
    while (pos < len && _isAsciiWhitespace(text.codeUnitAt(pos))) {
      pos++;
    }
    if (pos > wsStart) {
      segments.add(text.substring(wsStart, pos));
      isToken.add(false);
    }
    if (pos >= len) break;

    final tokStart = pos;
    while (pos < len && !_isAsciiWhitespace(text.codeUnitAt(pos))) {
      pos++;
    }
    final token = text.substring(tokStart, pos);
    segments.add(token);
    isToken.add(true);
    tokenTexts.add(token);
  }

  final maskedTokens = _maskTokenList(tokenTexts, level: level);
  final out = StringBuffer();
  var tokenIndex = 0;
  for (var i = 0; i < segments.length; i++) {
    out.write(isToken[i] ? maskedTokens[tokenIndex++] : segments[i]);
  }
  return out.toString();
}

MaskedDocument _maskDocument(
  ExtractedDocument doc, {
  required MaskLevel level,
  required int maxPages,
  required int maxLinesPerPage,
}) {
  if (maxPages < 1) {
    throw ArgumentError('maxPages must be at least 1.');
  }
  if (maxLinesPerPage < 1) {
    throw ArgumentError('maxLinesPerPage must be at least 1.');
  }

  // Track UTF-16 length first and compute exact rune count only if it could exceed the cap.
  var totalUtf16 = 0;
  final selectedPages = doc.pages.take(maxPages).toList(growable: false);
  for (final page in selectedPages) {
    for (final line in page.lines.take(maxLinesPerPage)) {
      for (var i = 0; i < line.words.length; i++) {
        totalUtf16 += line.words[i].text.length + (i > 0 ? 1 : 0);
      }
    }
  }
  if (totalUtf16 > _maxInputRunes) {
    if (totalUtf16 > _maxInputRunes * 2) {
      throw ArgumentError('Text too long.');
    }
    var totalRunes = 0;
    for (final page in selectedPages) {
      for (final line in page.lines.take(maxLinesPerPage)) {
        for (var i = 0; i < line.words.length; i++) {
          if (i > 0) totalRunes++;
          for (final _ in line.words[i].text.runes) {
            totalRunes++;
            if (totalRunes > _maxInputRunes) {
              throw ArgumentError('Text too long.');
            }
          }
        }
      }
    }
  }

  final maskedLines = <MaskedLine>[];
  for (final page in selectedPages) {
    if (page.lines.isEmpty) continue;
    var lineNumber = 0;
    for (final line in page.lines.take(maxLinesPerPage)) {
      lineNumber++;
      final tokens = <String>[for (final w in line.words) w.text];
      final maskedTokens = _maskTokenList(tokens, level: level);
      final maskedWords = <MaskedWord>[
        for (var i = 0; i < line.words.length; i++)
          MaskedWord._(
            maskedTokens[i],
            line.words[i].left.round(),
            line.words[i].right.round(),
          ),
      ];
      maskedLines.add(
        MaskedLine._('p${page.pageNumber}l$lineNumber', maskedWords),
      );
    }
  }
  return MaskedDocument._(level, maskedLines);
}

List<String> _maskTokenList(List<String> tokens, {required MaskLevel level}) {
  final result = List<String>.filled(tokens.length, '');
  for (var i = 0; i < tokens.length; i++) {
    final prev = i > 0 ? tokens[i - 1] : null;
    final next = i + 1 < tokens.length ? tokens[i + 1] : null;
    result[i] = _maskToken(tokens[i], prev: prev, next: next, level: level);
  }
  return result;
}

String _maskToken(
  String token, {
  required String? prev,
  required String? next,
  required MaskLevel level,
}) {
  final keepDigits =
      level == MaskLevel.datesAndAmounts &&
      _shouldKeepDigits(token, prev: prev, next: next);
  final runes = token.runes.toList(growable: false);
  final out = StringBuffer();

  var idx = 0;
  while (idx < runes.length) {
    final rune = runes[idx];
    if (_isAsciiLetter(rune)) {
      final runStart = idx;
      while (idx < runes.length && _isAsciiLetter(runes[idx])) {
        idx++;
      }
      final runEnd = idx;
      final word = String.fromCharCodes(runes, runStart, runEnd);
      final keepWord = _shouldKeepLetterRun(
        word: word,
        runes: runes,
        runStart: runStart,
        runEnd: runEnd,
        prev: prev,
        next: next,
      );
      if (keepWord) {
        out.write(word);
      } else {
        for (var j = runStart; j < runEnd; j++) {
          out.write(_isAsciiUpper(runes[j]) ? 'X' : 'x');
        }
      }
    } else if (_isAsciiDigit(rune)) {
      out.write(keepDigits ? String.fromCharCode(rune) : '9');
      idx++;
    } else if (rune == 0x20B9) {
      out.write('₹');
      idx++;
    } else if (rune > 0x7F) {
      out.write('x');
      idx++;
    } else {
      out.writeCharCode(rune);
      idx++;
    }
  }
  return out.toString();
}

bool _shouldKeepLetterRun({
  required String word,
  required List<int> runes,
  required int runStart,
  required int runEnd,
  required String? prev,
  required String? next,
}) {
  final lower = word.toLowerCase();
  if (_keepWords.contains(lower)) return true;
  if (!_monthNames.contains(lower)) return false;

  if (_hasDayPrefix(runes, runStart) || _hasYearSuffix(runes, runEnd)) {
    return true;
  }

  final isWholeToken =
      runStart == 0 &&
      (runEnd == runes.length ||
          (runEnd == runes.length - 1 &&
              (runes[runEnd] == 0x2C || runes[runEnd] == 0x2E)));
  if (!isWholeToken) return false;

  if (prev != null && _isOneOrTwoDigits(_stripOneTrailingCommaOrDot(prev))) {
    return true;
  }
  if (next != null && _isTwoOrFourDigits(_stripOneTrailingCommaOrDot(next))) {
    return true;
  }
  return false;
}

bool _hasDayPrefix(List<int> runes, int runStart) {
  var p = runStart;
  if (p > 0 &&
      (runes[p - 1] == 0x2D || runes[p - 1] == 0x2F || runes[p - 1] == 0x2E)) {
    p--;
  }
  var digits = 0;
  while (p > 0 && _isAsciiDigit(runes[p - 1])) {
    digits++;
    p--;
  }
  if (digits < 1 || digits > 2) return false;
  return p == 0 ||
      (!_isAsciiDigit(runes[p - 1]) && !_isAsciiLetter(runes[p - 1]));
}

bool _hasYearSuffix(List<int> runes, int runEnd) {
  var q = runEnd;
  if (q < runes.length &&
      (runes[q] == 0x2D ||
          runes[q] == 0x2F ||
          runes[q] == 0x2E ||
          runes[q] == 0x2C)) {
    q++;
  }
  var digits = 0;
  while (q < runes.length && _isAsciiDigit(runes[q])) {
    digits++;
    q++;
  }
  if (digits != 2 && digits != 4) return false;
  return q == runes.length ||
      (!_isAsciiDigit(runes[q]) && !_isAsciiLetter(runes[q]));
}

String _stripOneTrailingCommaOrDot(String s) {
  if (s.isNotEmpty && (s.endsWith(',') || s.endsWith('.'))) {
    return s.substring(0, s.length - 1);
  }
  return s;
}

bool _isOneOrTwoDigits(String s) =>
    (s.length == 1 || s.length == 2) && _isAllAsciiDigits(s);

bool _isTwoOrFourDigits(String s) =>
    (s.length == 2 || s.length == 4) && _isAllAsciiDigits(s);

bool _isAllAsciiDigits(String s) {
  if (s.isEmpty) return false;
  for (var i = 0; i < s.length; i++) {
    if (!_isAsciiDigit(s.codeUnitAt(i))) return false;
  }
  return true;
}

bool _isAllAsciiLetters(String s) {
  for (var i = 0; i < s.length; i++) {
    if (!_isAsciiLetter(s.codeUnitAt(i))) return false;
  }
  return true;
}

bool _isAsciiWhitespace(int cu) => cu == 0x20 || (cu >= 0x09 && cu <= 0x0D);

bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

bool _isAsciiUpper(int cu) => cu >= 0x41 && cu <= 0x5A;

bool _isAsciiLower(int cu) => cu >= 0x61 && cu <= 0x7A;

bool _isAsciiLetter(int cu) => _isAsciiUpper(cu) || _isAsciiLower(cu);
