part of 'layout_table_parser.dart';

StatementMetadata _withStatementType(
  StatementMetadata explicit,
  StatementType statementType,
) => StatementMetadata(
  type: statementType,
  openingBalance: explicit.openingBalance,
  closingBalance: explicit.closingBalance,
  totalDebits: explicit.totalDebits,
  totalCredits: explicit.totalCredits,
  periodStart: explicit.periodStart,
  periodEnd: explicit.periodEnd,
);

final class _LayoutMetadataCollector {
  _LayoutMetadataCollector({
    required StatementMetadata initialMetadata,
    required this.explicit,
    required this.layout,
  }) : _amountCollector = StatementMetadataCollector(initialMetadata);

  final StatementMetadata explicit;
  final PdfLayout layout;
  final StatementMetadataCollector _amountCollector;
  final Map<String, LocalDate> _foundDates = {};
  final Set<String> _conflictedDates = {};
  final Map<String, Money> _dueAmounts = {};
  final Set<String> _conflictedDueAmounts = {};
  final Set<String> _attemptedFields = {};
  final List<ImportIssue> _issues = [];

  /// Inline date per balance field (`openingBalance`, `closingBalance`);
  /// null once two matches of the field carried different dates.
  final Map<String, LocalDate?> _inlineDates = {};

  bool scanLine(ExtractedLine line, List<_SummaryMatcher> matchers) {
    final matches = _matchSummaryLineAll(line, matchers);
    if (matches.isEmpty) return false;
    for (final match in matches) {
      _attemptedFields.add(match.field);
      switch (match.field) {
        case 'openingBalance':
        case 'closingBalance':
          final scanned = _scanFirstAmount(match.valueText, layout);
          final parsed = scanned.value;
          if (parsed == null) {
            _addInvalid(match.field);
          } else {
            _amountCollector.add(match.field, parsed.value);
            _recordInlineDate(match.field, scanned.inlineDate);
          }
        case 'totalDue':
        case 'minimumDue':
          _recordPrinted(
            match.field,
            _extractFirstAmount(match.valueText, layout)?.value,
            _dueAmounts,
            _conflictedDueAmounts,
          );
        case 'periodStart':
        case 'periodEnd':
        case 'dueDate':
          _recordPrinted(
            match.field,
            _extractFirstDate(match.valueText, layout),
            _foundDates,
            _conflictedDates,
          );
      }
    }
    return true;
  }

  void _recordInlineDate(String field, LocalDate? date) {
    if (date == null) return;
    if (!_inlineDates.containsKey(field)) {
      _inlineDates[field] = date;
    } else if (_inlineDates[field] != date) {
      _inlineDates[field] = null;
    }
  }

  void _addInvalid(String field) {
    _issues.add(
      ImportIssue('invalid_metadata', 'Printed $field value is invalid.'),
    );
  }

  void _recordPrinted<T>(
    String field,
    T? parsed,
    Map<String, T> store,
    Set<String> conflicted,
  ) {
    if (parsed == null) {
      _addInvalid(field);
      return;
    }
    final previous = store[field];
    if (previous != null && previous != parsed) {
      conflicted.add(field);
      _issues.add(
        ImportIssue(
          'contradictory_metadata',
          'Printed $field values disagree.',
        ),
      );
    }
    store.putIfAbsent(field, () => parsed);
  }

  ({StatementMetadata metadata, CardDueInfo? cardDue, List<ImportIssue> issues})
  finish() {
    final collected = _amountCollector.finish();
    final periodStart = _resolvePeriod(
      'periodStart',
      explicit.periodStart,
      _inlineDates['openingBalance'],
      'Statement period start was taken from the opening balance date, not printed as a period.',
    );
    final periodEnd = _resolvePeriod(
      'periodEnd',
      explicit.periodEnd,
      _inlineDates['closingBalance'],
      'Statement period end was taken from the closing balance date, not printed as a period.',
    );

    final metadata = StatementMetadata(
      type: collected.type,
      openingBalance: collected.openingBalance,
      closingBalance: collected.closingBalance,
      totalDebits: collected.totalDebits,
      totalCredits: collected.totalCredits,
      periodStart: periodStart,
      periodEnd: periodEnd,
    );

    var totalDue = _conflictedDueAmounts.contains('totalDue')
        ? null
        : _dueAmounts['totalDue'];
    if (layout.statementType == StatementType.creditCard &&
        !_attemptedFields.contains('totalDue') &&
        metadata.closingBalance != null) {
      totalDue = metadata.closingBalance;
    }
    final minimumDue = _conflictedDueAmounts.contains('minimumDue')
        ? null
        : _dueAmounts['minimumDue'];
    final dueDate = _conflictedDates.contains('dueDate')
        ? null
        : _foundDates['dueDate'];

    final cardDue = totalDue == null && minimumDue == null && dueDate == null
        ? null
        : CardDueInfo(
            totalDue: totalDue,
            minimumDue: minimumDue,
            dueDate: dueDate,
          );

    return (
      metadata: metadata,
      cardDue: cardDue,
      issues: [..._amountCollector.issues, ..._issues],
    );
  }

  /// Explicit, then printed, then (only when no [field] label was attempted)
  /// the [inlineDate] of the matching balance with a `derived_<field>` issue.
  LocalDate? _resolvePeriod(
    String field,
    LocalDate? supplied,
    LocalDate? inlineDate,
    String derivedMessage,
  ) {
    final resolved = _resolveDate(field, supplied);
    if (resolved != null ||
        supplied != null ||
        _attemptedFields.contains(field) ||
        inlineDate == null) {
      return resolved;
    }
    _issues.add(ImportIssue('derived_$field', derivedMessage, blocking: false));
    return inlineDate;
  }

  LocalDate? _resolveDate(String field, LocalDate? supplied) {
    final found = _foundDates[field];
    if (supplied != null && found != null && supplied != found) {
      _issues.add(
        ImportIssue(
          'contradictory_metadata',
          'Explicit and printed $field disagree.',
        ),
      );
    }
    return supplied ?? (_conflictedDates.contains(field) ? null : found);
  }
}

ParsedAmount? _extractFirstAmount(String slice, PdfLayout layout) =>
    _scanFirstAmount(slice, layout).value;

/// The first amount in [slice], skipping at most one leading inline date
/// (`"on 01-10-26: 12,345.00"`), which is returned as `inlineDate`.
({ParsedAmount? value, LocalDate? inlineDate}) _scanFirstAmount(
  String slice,
  PdfLayout layout,
) {
  LocalDate? skipDate(String candidate) => _parseLayoutDate(candidate, layout);
  if (layout.statementType == StatementType.creditCard) {
    return _scanFirstToken(
      slice,
      5,
      parseCardSummaryAmount,
      blockDrCrFallback: true,
      skipDate: skipDate,
    );
  }
  return _scanFirstToken(slice, 5, parseStatementAmount, skipDate: skipDate);
}

/// A card summary or balance amount (D-043b): `Dr` = owed = positive, `Cr` =
/// negative; without a marker it parses as [parseStatementAmount].
ParsedAmount? parseCardSummaryAmount(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final match = _cardEdgeMarker.firstMatch(trimmed);
  if (match == null) return parseStatementAmount(trimmed);
  final marker = (match[1] ?? match[2] ?? match[3] ?? match[4])!.toUpperCase();
  final rest = trimmed.replaceRange(match.start, match.end, '').trim();
  if (rest.isEmpty) return null;
  final parsed = parseStatementAmount(rest);
  if (parsed == null || parsed.direction != null) return null;
  final value = marker == 'CR' ? -parsed.value : parsed.value;
  return ParsedAmount(
    value: value,
    direction: marker == 'CR' ? EntryDirection.credit : EntryDirection.debit,
  );
}

LocalDate? _extractFirstDate(String slice, PdfLayout layout) =>
    _scanFirstToken(slice, 4, (text) => _parseLayoutDate(text, layout)).value;

/// When [skipDate] is given, the first date of up to 3 tokens (one trailing
/// `':'` removed) is skipped once and returned as `inlineDate`.
({T? value, LocalDate? inlineDate}) _scanFirstToken<T>(
  String slice,
  int maxTokens,
  T? Function(String candidate) parse, {
  bool blockDrCrFallback = false,
  LocalDate? Function(String candidate)? skipDate,
}) {
  LocalDate? inlineDate;
  ({T? value, LocalDate? inlineDate}) result(T? value) =>
      (value: value, inlineDate: inlineDate);

  final collapsed = _collapseWhitespace(slice);
  if (collapsed.isEmpty) return result(null);
  final tokens = collapsed.split(' ');
  var start = 0;
  while (start < tokens.length) {
    if (skipDate != null && inlineDate == null) {
      final skipped = _skipInlineDate(tokens, start, skipDate);
      if (skipped != null) {
        inlineDate = skipped.date;
        start += skipped.length;
        continue;
      }
    }
    final maxLen = math.min(maxTokens, tokens.length - start);
    for (var len = maxLen; len >= 1; len--) {
      final end = start + len - 1;
      if (blockDrCrFallback &&
          end + 1 < tokens.length &&
          _standaloneDrCr.hasMatch(tokens[end + 1])) {
        continue;
      }
      final candidate = tokens.sublist(start, end + 1).join(' ');
      final parsed = parse(candidate);
      if (parsed != null) return result(parsed);
    }
    if (blockDrCrFallback && _standaloneDrCr.hasMatch(tokens[start])) {
      return result(null);
    }
    if (_asciiDigit.hasMatch(tokens[start])) {
      return result(null);
    }
    start++;
  }
  return result(null);
}

/// A date of 3, 2 or 1 tokens (longest first) at [start], ignoring one
/// trailing `':'` on its last token.
({LocalDate date, int length})? _skipInlineDate(
  List<String> tokens,
  int start,
  LocalDate? Function(String candidate) parseDate,
) {
  for (var len = math.min(3, tokens.length - start); len >= 1; len--) {
    final parts = tokens.sublist(start, start + len);
    final last = parts.last;
    if (last.endsWith(':')) {
      parts[len - 1] = last.substring(0, last.length - 1);
    }
    final date = parseDate(parts.join(' '));
    if (date != null) return (date: date, length: len);
  }
  return null;
}

bool _isFinancialField(LayoutField field) =>
    field == LayoutField.debit ||
    field == LayoutField.credit ||
    field == LayoutField.amount ||
    field == LayoutField.balance;

bool _isFinancialColumnAmount(String text, PdfLayout layout) {
  if (parseStatementAmount(text) != null) return true;
  return layout.statementType == StatementType.creditCard &&
      parseCardSummaryAmount(text) != null;
}

int _computeMaxPhraseWords(Iterable<String> extraKeys) {
  var maxWords = 1;
  for (final key in statementHeaderSynonyms.keys) {
    final count = key.split(_whitespaceRun).length;
    if (count > maxWords) maxWords = count;
  }
  for (final key in extraKeys) {
    final count = key.trim().split(_whitespaceRun).length;
    if (count > maxWords) maxWords = count;
  }
  return maxWords;
}

LocalDate? _parseLayoutDate(String text, PdfLayout layout) =>
    parseStatementDate(
      text,
      order: layout.dateOrder,
      twoDigitYearCentury: layout.twoDigitYearCentury,
      allowTrailingTime: layout.dateHasTime,
    );

String _collapseWhitespace(String value) =>
    value.trim().replaceAll(_whitespaceRun, ' ');

String _collapseLower(String value) => _collapseWhitespace(value).toLowerCase();

final class _ClassifiedLine {
  const _ClassifiedLine({
    required this.line,
    required this.columnTexts,
    required this.strayWords,
    required this.isHeader,
    required this.isTxStart,
    required this.canContinue,
    required this.hasFinancialOrStray,
    required this.hasFinancialAmount,
  });

  final ExtractedLine line;
  final List<String> columnTexts;
  final List<ExtractedWord> strayWords;
  final bool isHeader;
  final bool isTxStart;
  final bool canContinue;
  final bool hasFinancialOrStray;
  final bool hasFinancialAmount;
}

final class _PendingRow {
  _PendingRow({
    required this.cells,
    required this.page,
    required this.line,
    required this.lastBottom,
    required this.lastHeight,
    required this.issues,
  });

  final Map<String, String> cells;
  final int page;
  final int line;
  double lastBottom;
  double lastHeight;
  final List<ImportIssue> issues;
}

final _whitespaceRun = RegExp(r'\s+');
final _cardEdgeMarker = RegExp(
  r'^(?:\((DR|CR)\)|(DR|CR)\.?(?![A-Za-z]))\s*|\s*(?:\((DR|CR)\)|(?<![A-Za-z])(DR|CR)\.?)$',
  caseSensitive: false,
);
final _standaloneDrCr = RegExp(
  r'^(?:\((?:DR|CR)\)|(?:DR|CR)\.?)$',
  caseSensitive: false,
);
final _asciiDigit = RegExp(r'\d');
