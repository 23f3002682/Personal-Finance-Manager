import 'dart:math';

import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:flutter_test/flutter_test.dart';

// Independent copies of the specification lists and grammar, intentionally not
// shared with MaskingService so edits to the service cannot mask test bugs.
const Set<String> _expectedKeepWords = <String>{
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

const Set<String> _expectedMonthNames = <String>{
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

final RegExp _asciiLetterRunRegex = RegExp(r'[A-Za-z]+');
final RegExp _asciiDigitRunRegex = RegExp(r'\d+');
final RegExp _onlyMaskXRegex = RegExp(r'^[xX]+$');
final RegExp _digit0To8Regex = RegExp(r'[0-8]');
final RegExp _fiveOrMoreDigitsRegex = RegExp(r'\d{5,}');

// Independent Level 2 grammar matchers.
final RegExp _gNumericDate = RegExp(
  r'^(\d{1,2})([/.-])(\d{1,2})\2(\d{4}|\d{2})$',
);
final RegExp _gIsoDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
final RegExp _gNamedDate = RegExp(
  r'^(\d{1,2})[-/.]?([A-Za-z]+)[-/.,]?(\d{2}|\d{4})$',
);
final RegExp _gTime = RegExp(r'^\d{1,2}:\d{2}(:\d{2})?$');
final RegExp _gGroupedAmount = RegExp(r'^\d{1,3}(,\d{2,3})+(\.\d{1,2})?$');
final RegExp _gPlainAmount = RegExp(r'^\d{1,4}\.\d{1,2}$');

bool _isLeapYear(int y) => (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;

int _daysInMonth(int y, int m) {
  const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  if (m == 2 && _isLeapYear(y)) return 29;
  return days[m - 1];
}

bool _isValidYmd(int y, int m, int d) =>
    y >= 1 &&
    y <= 9999 &&
    m >= 1 &&
    m <= 12 &&
    d >= 1 &&
    d <= _daysInMonth(y, m);

bool _independentIsDate(String s) {
  final iso = _gIsoDate.firstMatch(s);
  if (iso != null) {
    return _isValidYmd(
      int.parse(iso[1]!),
      int.parse(iso[2]!),
      int.parse(iso[3]!),
    );
  }
  final numMatch = _gNumericDate.firstMatch(s);
  if (numMatch != null) {
    final a = int.parse(numMatch[1]!);
    final b = int.parse(numMatch[3]!);
    final yStr = numMatch[4]!;
    final y = yStr.length == 2 ? 2000 + int.parse(yStr) : int.parse(yStr);
    return _isValidYmd(y, b, a) || _isValidYmd(y, a, b);
  }
  final named = _gNamedDate.firstMatch(s);
  if (named != null) {
    final day = int.parse(named[1]!);
    final month = named[2]!.toLowerCase();
    return day >= 1 && day <= 31 && _expectedMonthNames.contains(month);
  }
  return false;
}

bool _independentIsWholeMonth(String token) {
  var s = token;
  if (s.isNotEmpty && (s.endsWith(',') || s.endsWith('.'))) {
    s = s.substring(0, s.length - 1);
  }
  return s.isNotEmpty &&
      RegExp(r'^[A-Za-z]+$').hasMatch(s) &&
      _expectedMonthNames.contains(s.toLowerCase());
}

bool _independentIsSplitDate(String s, {String? prev, String? next}) {
  if (RegExp(r'^\d{1,2}$').hasMatch(s) &&
      next != null &&
      _independentIsWholeMonth(next)) {
    return true;
  }
  if (RegExp(r'^(\d{2}|\d{4})$').hasMatch(s) &&
      prev != null &&
      _independentIsWholeMonth(prev)) {
    return true;
  }
  return false;
}

bool _independentIsAmount(String s) {
  var cur = s;
  if (cur.length >= 2 && cur.startsWith('(') && cur.endsWith(')')) {
    cur = cur.substring(1, cur.length - 1);
  }
  final curr = RegExp(
    r'^(?:₹|Rs\.?|INR)',
    caseSensitive: false,
  ).matchAsPrefix(cur);
  if (curr != null) cur = cur.substring(curr.end);
  if (cur.startsWith('+') || cur.startsWith('-')) {
    cur = cur.substring(1);
  } else if (cur.endsWith('+') || cur.endsWith('-')) {
    cur = cur.substring(0, cur.length - 1);
  }
  final leadMarker = RegExp(
    r'^(?:Dr|Cr)\.?',
    caseSensitive: false,
  ).matchAsPrefix(cur);
  if (leadMarker != null) {
    cur = cur.substring(leadMarker.end);
  } else {
    final trailMarker = RegExp(
      r'(?:Dr|Cr)\.?$',
      caseSensitive: false,
    ).firstMatch(cur);
    if (trailMarker != null) {
      cur = cur.substring(0, trailMarker.start);
    }
  }
  return _gGroupedAmount.hasMatch(cur) || _gPlainAmount.hasMatch(cur);
}

bool _independentAllowsDigits(String token, {String? prev, String? next}) {
  if (_fiveOrMoreDigitsRegex.hasMatch(token)) return false;
  var s = token;
  if (s.isNotEmpty && (s.endsWith(',') || s.endsWith(';'))) {
    s = s.substring(0, s.length - 1);
  }
  if (s.isEmpty) return false;
  return _independentIsDate(s) ||
      _independentIsSplitDate(s, prev: prev, next: next) ||
      _gTime.hasMatch(s) ||
      _independentIsAmount(s);
}

List<String> _splitAsciiTokens(String s) {
  final tokens = <String>[];
  var i = 0;
  while (i < s.length) {
    while (i < s.length &&
        (s.codeUnitAt(i) == 0x20 ||
            (s.codeUnitAt(i) >= 0x09 && s.codeUnitAt(i) <= 0x0D))) {
      i++;
    }
    if (i >= s.length) break;
    final start = i;
    while (i < s.length &&
        !(s.codeUnitAt(i) == 0x20 ||
            (s.codeUnitAt(i) >= 0x09 && s.codeUnitAt(i) <= 0x0D))) {
      i++;
    }
    tokens.add(s.substring(start, i));
  }
  return tokens;
}

void _assertCommonInvariants(String input, String output) {
  expect(output.runes.length, input.runes.length);
  for (final match in _asciiLetterRunRegex.allMatches(output)) {
    final run = match.group(0)!;
    final ok =
        _onlyMaskXRegex.hasMatch(run) ||
        _expectedKeepWords.contains(run.toLowerCase()) ||
        _expectedMonthNames.contains(run.toLowerCase());
    expect(
      ok,
      isTrue,
      reason: 'Unexpected unmasked letter run "$run" in "$output"',
    );
  }
  for (final rune in output.runes) {
    if (rune > 0x7F) {
      expect(
        rune,
        0x20B9,
        reason: 'Unexpected non-ASCII rune U+${rune.toRadixString(16)}',
      );
    }
  }
}

class _Generator {
  _Generator(int seed) : _rng = Random(seed);
  final Random _rng;

  static final List<String> _keepList = _expectedKeepWords.toList(
    growable: false,
  );
  static final List<String> _monthList = _expectedMonthNames.toList(
    growable: false,
  );
  static const List<String> _nonKeepWords = [
    'page',
    'rahul',
    'sharma',
    'hdfc',
    'icici',
    'swiggy',
    'zomato',
    'grocery',
    'rent',
    'salary',
    'user',
    'june',
    'may',
    'branch',
  ];
  static const List<String> _punct = [
    '-',
    '/',
    '.',
    ',',
    ';',
    ':',
    '(',
    ')',
    '+',
    '@',
    '_',
  ];
  static const List<String> _ws = [' ', '  ', '\t'];

  String _pick(List<String> items) => items[_rng.nextInt(items.length)];

  String _randomDigits0To8(int minLen, int maxLen) {
    final len = minLen + _rng.nextInt(maxLen - minLen + 1);
    return List<String>.generate(len, (_) => _rng.nextInt(9).toString()).join();
  }

  String _randomAsciiLetters(int minLen, int maxLen) {
    final len = minLen + _rng.nextInt(maxLen - minLen + 1);
    return List<String>.generate(len, (_) {
      final upper = _rng.nextBool();
      return String.fromCharCode((upper ? 65 : 97) + _rng.nextInt(26));
    }).join();
  }

  String _randomCase(String s) {
    final mode = _rng.nextInt(3);
    if (mode == 0) return s.toLowerCase();
    if (mode == 1) return s.toUpperCase();
    return s[0].toUpperCase() + s.substring(1).toLowerCase();
  }

  String nextToken() {
    switch (_rng.nextInt(14)) {
      case 0:
        return _randomCase(_pick(_keepList));
      case 1:
        return _randomCase(_pick(_monthList));
      case 2:
        return _randomCase(_pick(_nonKeepWords));
      case 3:
        return _randomAsciiLetters(1, 8);
      case 4:
        // Long digit runs made of digits 0..8 (explicitly includes length 5).
        final digits = _randomDigits0To8(5, 12);
        return _rng.nextBool() ? '$digits.${_randomDigits0To8(2, 2)}' : digits;
      case 5:
        // Valid dates.
        const validDates = [
          '01/04/2025',
          '29/02/2024',
          '04/13/2025',
          '2025-04-01',
          '01-04-25',
          '12-Jan-2025',
          '12Jan25',
          '01.Apr,25',
        ];
        return _pick(validDates);
      case 6:
        // Invalid dates.
        const invalidDates = [
          '29/02/2025',
          '32/13/2025',
          '12-34-56',
          '00-Jan-2025',
          '32-Jan-2025',
          '01/04-2025',
          '123-Jan-2025',
        ];
        return _pick(invalidDates);
      case 7:
        // Valid amounts.
        const amounts = [
          '1,23,456.78',
          '1,250.00Cr',
          '(500.00)',
          '₹1,250.00',
          'Rs.1,250.00',
          '-45.50',
          '1234.5',
          '12,500',
          'INR99.50Dr.',
          '(₹-1,250.00Cr.);',
        ];
        return _pick(amounts);
      case 8:
        // Invalid amounts / plain numbers.
        const badAmounts = [
          '1234',
          '2025',
          '1234.567',
          'xx1234.56',
          '₹(1,250.00)',
          'Dr1,250.00Cr',
          '1,250.00-+',
          '12345.67',
        ];
        return _pick(badAmounts);
      case 9:
        // Times (valid and invalid).
        return _pick(['09:30', '23:59:59', '123:45', '00:00:00']);
      case 10:
        // Non-ASCII / mixed runes (standalone non-ASCII words or mixed with non-keep text).
        return _pick([
          'नमस्ते',
          'José',
          'Café',
          '€120.50',
          '😀',
          '१२३४५',
          '₹1,250.00',
          'foo\u00A0bar',
        ]);
      case 11:
        // Punctuated mix.
        return '${_pick(_punct)}${_randomAsciiLetters(1, 4)}${_pick(_punct)}${_randomDigits0To8(1, 4)}';
      case 12:
        // Split-date components.
        return _pick(['01', '2', '15', '25', '2025', 'Apr', 'Apr,', 'Sept.']);
      default:
        return '${_randomAsciiLetters(1, 3)}${_randomDigits0To8(1, 5)}${_pick(_punct)}';
    }
  }

  String nextLine() {
    final tokenCount = _rng.nextInt(9); // includes empty lines (0)
    if (tokenCount == 0) return _rng.nextBool() ? '' : _pick(_ws);
    final out = StringBuffer();
    if (_rng.nextInt(5) == 0) out.write(_pick(_ws));
    for (var i = 0; i < tokenCount; i++) {
      if (i > 0) out.write(_pick(_ws));
      out.write(nextToken());
    }
    if (_rng.nextInt(5) == 0) out.write(_pick(_ws));
    return out.toString();
  }

  List<String> nextNonEmptyWordList() {
    final count = 1 + _rng.nextInt(8);
    return List<String>.generate(count, (_) => nextToken());
  }
}

const int _seedOffset = 2026111600;

void main() {
  test('Property 1: Level 1 invariants over 2,500 generated lines', () {
    final gen = _Generator(_seedOffset + 1);
    for (var i = 0; i < 2500; i++) {
      final line = gen.nextLine();
      final out = MaskingService.structure(line).value;

      // (a) No ASCII digit other than 9.
      expect(
        _digit0To8Regex.hasMatch(out),
        isFalse,
        reason: 'Level 1 leaked digit in "$out" from "$line"',
      );
      // (b), (c), (d).
      _assertCommonInvariants(line, out);
    }
  });

  test('Property 2: Level 2 invariants and independent grammar over 2,500 lines', () {
    final gen = _Generator(_seedOffset + 2);
    for (var i = 0; i < 2500; i++) {
      final line = gen.nextLine();
      final out = MaskingService.datesAndAmounts(line).value;

      // (a) No maximal digit run of length >= 5 contains a digit other than 9.
      for (final match in _asciiDigitRunRegex.allMatches(out)) {
        final run = match.group(0)!;
        if (run.length >= 5) {
          expect(
            _digit0To8Regex.hasMatch(run),
            isFalse,
            reason: 'Long digit run "$run" unmasked in "$out" from "$line"',
          );
        }
      }

      // (b) Every token that still has a digit other than 9 satisfies the
      // independent date, split-date, time, or amount grammar.
      final inTokens = _splitAsciiTokens(line);
      final outTokens = _splitAsciiTokens(out);
      expect(outTokens.length, inTokens.length);
      for (var t = 0; t < outTokens.length; t++) {
        final tok = outTokens[t];
        if (_digit0To8Regex.hasMatch(tok)) {
          final prev = t > 0 ? inTokens[t - 1] : null;
          final next = t + 1 < inTokens.length ? inTokens[t + 1] : null;
          expect(
            _independentAllowsDigits(tok, prev: prev, next: next),
            isTrue,
            reason:
                'Token "$tok" (from "${inTokens[t]}") failed independent grammar in "$line"',
          );
        }
      }

      // (c) and (d) same as Level 1 (b), (c), (d).
      _assertCommonInvariants(line, out);
    }
  });

  test('Property 3: Semantic masking invariants over 2,500 generated lines', () {
    final rng = Random(_seedOffset + 3);
    const namePool = [
      'Aarav',
      'Meera',
      'Vikram',
      'Ananya',
      'Rohan',
      'Kavita',
      'Siddharth',
      'Priya',
    ];
    const railPrefixes = ['UPI/', 'IMPS-', 'NEFT/', 'RTGS-'];
    const titles = ['Mr.', 'Mrs', 'Ms.', 'Shri', 'Smt.', 'Dr.'];

    for (var i = 0; i < 2500; i++) {
      final ownCount = rng.nextInt(4);
      final ownNames = List<String>.generate(
        ownCount,
        (_) =>
            '${namePool[rng.nextInt(namePool.length)]} ${namePool[rng.nextInt(namePool.length)]}',
      );
      final ownParts = <String>{
        for (final entry in ownNames)
          for (final part in entry.split(' '))
            if (part.length >= 3) part,
      };

      final parts = <String>[];
      if (rng.nextInt(3) == 0) {
        parts.add(railPrefixes[rng.nextInt(railPrefixes.length)]);
      }
      final segCount = 1 + rng.nextInt(6);
      for (var s = 0; s < segCount; s++) {
        switch (rng.nextInt(9)) {
          case 0:
            parts.add('user${rng.nextInt(999)}@bank${rng.nextInt(9)}.co.in');
          case 1:
            parts.add('pay${rng.nextInt(99)}@okhdfc');
          case 2:
            parts.add('odd@${rng.nextInt(999)}');
          case 3:
            parts.add('ABCDE${1000 + rng.nextInt(8999)}F');
          case 4:
            parts.add('XXXX${1000 + rng.nextInt(8999)}');
          case 5:
            final len = 5 + rng.nextInt(10);
            parts.add(List.generate(len, (_) => rng.nextInt(9)).join());
          case 6:
            parts.add(
              '+91 ${10000 + rng.nextInt(78888)} ${10000 + rng.nextInt(78888)}',
            );
          case 7:
            parts.add(namePool[rng.nextInt(namePool.length)]);
          default:
            parts.add(
              '${titles[rng.nextInt(titles.length)]} ${namePool[rng.nextInt(namePool.length)]}',
            );
        }
      }
      final sep = rng.nextBool() ? ' ' : '/';
      final input = parts.join(sep);
      final out = MaskingService.semantic(input, ownNames: ownNames).value;

      expect(out.contains('@'), isFalse, reason: 'Found @ in "$out"');
      expect(
        _fiveOrMoreDigitsRegex.hasMatch(out),
        isFalse,
        reason: 'Found 5+ digits in "$out"',
      );
      for (final part in ownParts) {
        expect(
          RegExp(
            '\\b${RegExp.escape(part)}\\b',
            caseSensitive: false,
          ).hasMatch(out),
          isFalse,
          reason: 'Own name part "$part" survived in "$out"',
        );
      }
    }
  });

  test(
    'Property 4: document masking equals String API per line over 2,200 lines',
    () {
      final gen = _Generator(_seedOffset + 4);
      for (final level in MaskLevel.values) {
        final pages = <ExtractedPage>[];
        var pageNumber = 1;
        var lineTotal = 0;
        while (lineTotal < 1100) {
          // Periodically inject an empty page.
          if (pageNumber % 7 == 0) {
            pages.add(
              ExtractedPage(
                pageNumber: pageNumber++,
                width: 1000,
                height: 1000,
                lines: const [],
              ),
            );
            continue;
          }
          final pageLines = <ExtractedLine>[];
          final linesOnPage = 1 + (pageNumber % 15);
          for (var l = 0; l < linesOnPage && lineTotal < 1100; l++) {
            final tokens = gen.nextNonEmptyWordList();
            final words = <ExtractedWord>[
              for (var w = 0; w < tokens.length; w++)
                ExtractedWord(
                  text: tokens[w],
                  left: 10.0 + w * 20.0,
                  top: 10.0 + l * 15.0,
                  right: 25.0 + w * 20.0,
                  bottom: 20.0 + l * 15.0,
                ),
            ];
            pageLines.add(ExtractedLine(words));
            lineTotal++;
          }
          pages.add(
            ExtractedPage(
              pageNumber: pageNumber++,
              width: 1000,
              height: 1000,
              lines: pageLines,
            ),
          );
        }

        final doc = ExtractedDocument(sourceName: 'prop.pdf', pages: pages);
        final maskedDoc = MaskingService.document(
          doc,
          level: level,
          maxPages: pages.length,
          maxLinesPerPage: 20,
        );

        final expectedLines = doc.allLines.toList(growable: false);
        expect(maskedDoc.lines.length, expectedLines.length);

        for (var i = 0; i < expectedLines.length; i++) {
          final lineText = expectedLines[i].text;
          final stringMasked = level == MaskLevel.structure
              ? MaskingService.structure(lineText).value
              : MaskingService.datesAndAmounts(lineText).value;

          expect(maskedDoc.lines[i].text, stringMasked);
          expect(
            maskedDoc.lines[i].words.map((w) => w.text).toList(),
            stringMasked.split(' '),
          );
        }
      }
    },
  );
}
