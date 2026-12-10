part of 'masking_service.dart';

final RegExp _emailDomainRegex = RegExp(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+');
final RegExp _upiHandleRegex = RegExp(r'[A-Za-z]{2,}');
final RegExp _nonWhitespaceRunRegex = RegExp(r'\S+');
final RegExp _panRegex = RegExp(r'\b[A-Za-z]{5}[0-9]{4}[A-Za-z]\b');
final RegExp _maskedNumberPrefixRegex = RegExp(r'[Xx*]{2,}');
final RegExp _maskedNumberSuffixRegex = RegExp(r'[ -]?\d{2,}');
// Digits joined by runs of non-line-break whitespace (incl. U+00A0, tab),
// '-', '.' or '/'; only runs holding 9+ digits in total are replaced.
final RegExp _digitGroupRegex = RegExp(r'\+?\d+(?:(?:[^\S\r\n]|[-./])+\d+)*');
final RegExp _asciiDigitRegex = RegExp(r'\d');
final RegExp _longDigitRunRegex = RegExp(r'\+?\d{5,}');
final RegExp _whitespaceRegex = RegExp(r'\s+');
final RegExp _asciiLettersOnlyRegex = RegExp(r'^[A-Za-z]+$');
final RegExp _ownWordScanRegex = RegExp(
  r'\[(?:email|upi|id|pan|number|name)\]|\b[A-Za-z]+\b',
);
final RegExp _placeholderTokenRegex = RegExp(
  r'\[(?:email|upi|id|pan|number|name)\]',
);
final RegExp _titleRegex = RegExp(
  r'\b(?:mr|mrs|ms|shri|smt|dr)\.?(?:\s+[A-Za-z][A-Za-z0-9_\x27]*\.?){1,3}',
  caseSensitive: false,
);
// A rail keyword at the start (after leading whitespace) or after '/', ' ' or
// '-', and followed by '/', ' ' or '-'.
final RegExp _paymentRailKeywordRegex = RegExp(
  r'(?:^\s*|(?<=[/ \-]))(?:upi|imps|neft|rtgs|mmt)(?=[/ \-])',
  caseSensitive: false,
);
final RegExp _segmentNameCharsRegex = RegExp(r"^[A-Za-z .']+$");
final RegExp _collapsePlaceholdersRegex = RegExp(
  r'\[(email|upi|id|pan|number|name)\](?: +\[\1\])+',
);

const Set<String> _paymentRailKeepWords = <String>{
  'upi',
  'imps',
  'neft',
  'rtgs',
  'mmt',
  'dr',
  'cr',
  'p2a',
  'p2m',
  'p2p',
  'payment',
  'pay',
  'to',
  'from',
  'ref',
  'txn',
};

String _maskSemantic(String text, {required List<String> ownNames}) {
  _checkRuneLimit(text);
  if (text.isEmpty) return '';

  var s = text;

  // 1 & 2. Emails, UPI IDs, and any remaining @-bearing token.
  if (s.contains('@')) {
    s = _replaceEmails(s);
    if (s.contains('@')) {
      s = _replaceUpiIds(s);
    }
    if (s.contains('@')) {
      s = s.replaceAllMapped(
        _nonWhitespaceRunRegex,
        (m) => m[0]!.contains('@') ? '[id]' : m[0]!,
      );
    }
  }

  // 3. PAN.
  s = s.replaceAll(_panRegex, '[pan]');

  // 4. Masked numbers (linear scan over [Xx*]{2,} runs to avoid quadratic backtracking).
  s = _replaceMaskedNumbers(s);

  // 5. Digit groups (9+ digits split by spaces, tabs, '-', '.' or '/'), then
  // 5+ consecutive digits.
  s = s.replaceAllMapped(_digitGroupRegex, (m) {
    final run = m[0]!;
    return _asciiDigitRegex.allMatches(run).length >= 9 ? '[number]' : run;
  });
  s = s.replaceAll(_longDigitRunRegex, '[number]');

  // 6. Own names (whole words of 3+ letters, case-insensitive).
  if (ownNames.isNotEmpty) {
    s = _replaceOwnNames(s, ownNames);
  }

  // 7. Titles followed by 1-3 words starting with a letter.
  s = s.replaceAll(_titleRegex, '[name]');

  // 8. Payment-rail narrations (UPI/IMPS/NEFT/RTGS/MMT).
  s = _replacePaymentRailSegments(s);

  // Collapse adjacent identical placeholders separated only by ASCII spaces.
  return s.replaceAllMapped(_collapsePlaceholdersRegex, (m) => '[${m[1]!}]');
}

String _replaceEmails(String s) {
  final out = StringBuffer();
  var floor = 0;
  var searchFrom = 0;
  while (true) {
    final at = s.indexOf('@', searchFrom);
    if (at < 0) break;
    var start = at;
    while (start > floor && _isEmailLocalChar(s.codeUnitAt(start - 1))) {
      start--;
    }
    if (start < at) {
      final domain = _emailDomainRegex.matchAsPrefix(s, at + 1);
      if (domain != null) {
        out.write(s.substring(floor, start));
        out.write('[email]');
        floor = domain.end;
        searchFrom = floor;
        continue;
      }
    }
    searchFrom = at + 1;
  }
  if (floor == 0) return s;
  out.write(s.substring(floor));
  return out.toString();
}

String _replaceUpiIds(String s) {
  final out = StringBuffer();
  var floor = 0;
  var searchFrom = 0;
  while (true) {
    final at = s.indexOf('@', searchFrom);
    if (at < 0) break;
    var start = at;
    while (start > floor && _isUpiLocalChar(s.codeUnitAt(start - 1))) {
      start--;
    }
    if (at - start >= 2) {
      final handle = _upiHandleRegex.matchAsPrefix(s, at + 1);
      if (handle != null) {
        out.write(s.substring(floor, start));
        out.write('[upi]');
        floor = handle.end;
        searchFrom = floor;
        continue;
      }
    }
    searchFrom = at + 1;
  }
  if (floor == 0) return s;
  out.write(s.substring(floor));
  return out.toString();
}

String _replaceMaskedNumbers(String s) {
  final out = StringBuffer();
  var cursor = 0;
  for (final prefix in _maskedNumberPrefixRegex.allMatches(s)) {
    if (prefix.start < cursor) continue;
    final suffix = _maskedNumberSuffixRegex.matchAsPrefix(s, prefix.end);
    if (suffix == null) continue;
    out.write(s.substring(cursor, prefix.start));
    out.write('[number]');
    cursor = suffix.end;
  }
  if (cursor == 0) return s;
  out.write(s.substring(cursor));
  return out.toString();
}

String _replaceOwnNames(String s, List<String> ownNames) {
  final asciiWordParts = <String>{};
  final complexParts = <String>{};

  for (final entry in ownNames) {
    for (final raw in entry.trim().split(_whitespaceRegex)) {
      if (raw.isEmpty) continue;
      if (_countAsciiLetters(raw) < 3) continue;
      if (_asciiLettersOnlyRegex.hasMatch(raw)) {
        asciiWordParts.add(raw.toLowerCase());
      } else {
        complexParts.add(raw.toLowerCase());
      }
    }
  }

  var result = s;
  if (asciiWordParts.isNotEmpty) {
    result = result.replaceAllMapped(_ownWordScanRegex, (m) {
      final token = m[0]!;
      if (token.startsWith('[')) return token;
      return asciiWordParts.contains(token.toLowerCase()) ? '[name]' : token;
    });
  }

  if (complexParts.isNotEmpty) {
    final ordered = complexParts.toList()
      ..sort((a, b) {
        final byLen = b.length.compareTo(a.length);
        return byLen != 0 ? byLen : a.compareTo(b);
      });
    for (final part in ordered) {
      result = _replaceComplexOwnPart(result, part);
    }
  }

  return result;
}

String _replaceComplexOwnPart(String s, String lowerPart) {
  final partLen = lowerPart.length;
  final startsWord = _isWordChar(lowerPart.codeUnitAt(0));
  final endsWord = _isWordChar(lowerPart.codeUnitAt(partLen - 1));
  final protectedSpans = <({int start, int end})>[
    for (final m in _placeholderTokenRegex.allMatches(s))
      (start: m.start, end: m.end),
  ];

  final out = StringBuffer();
  var cursor = 0;
  var searchFrom = 0;
  while (true) {
    final idx = _asciiIndexOfIgnoreCase(s, lowerPart, searchFrom);
    if (idx < 0) break;
    final end = idx + partLen;
    final leftOk =
        !startsWord || idx == 0 || !_isWordChar(s.codeUnitAt(idx - 1));
    final rightOk =
        !endsWord || end == s.length || !_isWordChar(s.codeUnitAt(end));
    final inPlaceholder = protectedSpans.any(
      (span) => idx < span.end && end > span.start,
    );
    if (leftOk && rightOk && !inPlaceholder) {
      out.write(s.substring(cursor, idx));
      out.write('[name]');
      cursor = end;
      searchFrom = end;
    } else {
      searchFrom = idx + 1;
    }
  }
  if (cursor == 0) return s;
  out.write(s.substring(cursor));
  return out.toString();
}

int _asciiIndexOfIgnoreCase(String haystack, String lowerNeedle, int start) {
  final limit = haystack.length - lowerNeedle.length;
  final first = lowerNeedle.codeUnitAt(0);
  for (var i = start; i <= limit; i++) {
    if (_asciiToLower(haystack.codeUnitAt(i)) != first) continue;
    var matched = true;
    for (var j = 1; j < lowerNeedle.length; j++) {
      if (_asciiToLower(haystack.codeUnitAt(i + j)) !=
          lowerNeedle.codeUnitAt(j)) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}

int _asciiToLower(int cu) => (cu >= 0x41 && cu <= 0x5A) ? (cu + 0x20) : cu;

String _replacePaymentRailSegments(String s) {
  if (!s.contains('\n') && !s.contains('\r')) {
    return _replacePaymentRailLine(s);
  }
  final out = StringBuffer();
  var lineStart = 0;
  for (var i = 0; i < s.length; i++) {
    final cu = s.codeUnitAt(i);
    if (cu == 0x0D || cu == 0x0A) {
      out.write(_replacePaymentRailLine(s.substring(lineStart, i)));
      out.writeCharCode(cu);
      if (cu == 0x0D && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x0A) {
        out.writeCharCode(0x0A);
        i++;
      }
      lineStart = i + 1;
    }
  }
  out.write(_replacePaymentRailLine(s.substring(lineStart)));
  return out.toString();
}

String _replacePaymentRailLine(String line) {
  final keyword = _paymentRailKeywordRegex.firstMatch(line);
  if (keyword == null) return line;

  // Text up to and including the first rail keyword on this line is kept; only
  // the segments after it are name candidates.
  final out = StringBuffer(line.substring(0, keyword.end));
  var segStart = keyword.end;
  for (var i = keyword.end; i < line.length; i++) {
    final cu = line.codeUnitAt(i);
    if (cu == 0x5B /* [ */ ) {
      final placeholder = _placeholderTokenRegex.matchAsPrefix(line, i);
      if (placeholder != null) {
        _flushRailSegment(out, line.substring(segStart, i));
        out.write(placeholder[0]!);
        i = placeholder.end - 1;
        segStart = placeholder.end;
        continue;
      }
    }
    if (!_isRailNameChar(cu)) {
      _flushRailSegment(out, line.substring(segStart, i));
      out.writeCharCode(cu);
      segStart = i + 1;
    }
  }
  _flushRailSegment(out, line.substring(segStart));
  return out.toString();
}

void _flushRailSegment(StringBuffer out, String segment) {
  if (segment.isEmpty) return;
  final trimmed = segment.trim();
  // Unspaced >40-char runs (codes/hashes) stay unmasked, while multi-word
  // tails with spaces keep masking regardless of length (P2-6 / NA-6).
  final isNameSegment =
      trimmed.length >= 2 &&
      (trimmed.length <= 40 || trimmed.contains(' ')) &&
      _segmentNameCharsRegex.hasMatch(segment) &&
      !_paymentRailKeepWords.contains(trimmed.toLowerCase());
  if (isNameSegment) {
    // Keep the spaces around the name so a space-separated keyword
    // stays readable ("UPI [name]", not "UPI[name]").
    final lead = segment.length - segment.trimLeft().length;
    final tail = segment.length - segment.trimRight().length;
    out
      ..write(segment.substring(0, lead))
      ..write('[name]')
      ..write(segment.substring(segment.length - tail));
  } else {
    out.write(segment);
  }
}

bool _isRailNameChar(int cu) =>
    _isAsciiLetter(cu) || cu == 0x20 || cu == 0x2E || cu == 0x27;

int _countAsciiLetters(String s) {
  var count = 0;
  for (var i = 0; i < s.length; i++) {
    if (_isAsciiLetter(s.codeUnitAt(i))) count++;
  }
  return count;
}

bool _isEmailLocalChar(int cu) =>
    _isUpiLocalChar(cu) || cu == 0x25 /* % */ || cu == 0x2B /* + */;

bool _isUpiLocalChar(int cu) =>
    _isAsciiLetter(cu) ||
    _isAsciiDigit(cu) ||
    cu == 0x2E /* . */ ||
    cu == 0x5F /* _ */ ||
    cu == 0x2D /* - */;

bool _isWordChar(int cu) =>
    _isAsciiLetter(cu) || _isAsciiDigit(cu) || cu == 0x5F /* _ */;
