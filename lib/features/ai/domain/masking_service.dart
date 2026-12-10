/// Privacy masking for statement text before any AI call leaves the device.
///
/// Only this library can construct [MaskedText], [MaskedWord], [MaskedLine],
/// and [MaskedDocument], preventing unmasked text from being passed where
/// masked output is required.
library;

import '../../imports/domain/extracted_document.dart';
import '../../imports/parsing/statement_values.dart';

part 'level2_rules.dart';
part 'masking_rules.dart';
part 'name_masking.dart';
part 'semantic_masking.dart';

/// How much numerical detail [MaskingService] retains.
enum MaskLevel {
  /// Structural shape only: digits become `9`, non-whitelisted letters become `x`/`X`.
  structure,

  /// Retains digits of validated dates, split dates, times, and amounts; 5+ digit runs stay masked.
  datesAndAmounts,
}

/// Text that has passed masking. Only this library can create one.
final class MaskedText {
  const MaskedText._(this.value, this.level);

  /// The masked output string.
  final String value;

  /// The masking level applied, or `null` when produced by [MaskingService.semantic].
  final MaskLevel? level;
}

/// One masked word and its horizontal PDF bounds in whole points.
final class MaskedWord {
  const MaskedWord._(this.text, this.left, this.right);

  /// The masked word text.
  final String text;

  /// Left coordinate in whole PDF points (rounded).
  final int left;

  /// Right coordinate in whole PDF points (rounded).
  final int right;
}

/// One masked line of a document with its `p<page>l<line>` identifier.
final class MaskedLine {
  MaskedLine._(this.id, List<MaskedWord> words)
    : words = List<MaskedWord>.unmodifiable(words);

  /// Line identifier in `p<pageNumber>l<n>` format (1-based position on the page).
  final String id;

  /// Unmodifiable list of masked words in reading order.
  final List<MaskedWord> words;

  /// The line's masked words joined by a single space.
  String get text => words.map((w) => w.text).join(' ');
}

/// Masked slice of an [ExtractedDocument] ready for AI layout or row extraction.
final class MaskedDocument {
  MaskedDocument._(this.level, List<MaskedLine> lines)
    : lines = List<MaskedLine>.unmodifiable(lines);

  /// The masking level applied to every word in [lines].
  final MaskLevel level;

  /// Unmodifiable list of masked lines from the selected pages.
  final List<MaskedLine> lines;
}

/// Pure masking service enforcing what text may leave the device.
abstract final class MaskingService {
  /// Masks [text] at [MaskLevel.structure], keeping only punctuation, `₹`,
  /// whitelisted structural words, and month names in date context.
  static MaskedText structure(String text) => MaskedText._(
    _maskString(text, level: MaskLevel.structure),
    MaskLevel.structure,
  );

  /// Masks [text] at [MaskLevel.datesAndAmounts], keeping digits only for
  /// validated dates, split dates, times, and amounts.
  static MaskedText datesAndAmounts(String text) => MaskedText._(
    _maskString(text, level: MaskLevel.datesAndAmounts),
    MaskLevel.datesAndAmounts,
  );

  /// Masks PII patterns (emails, UPI IDs, PAN, masked/long numbers, own names,
  /// titles, and payment-rail names) in free text such as narrations.
  ///
  /// Name masking is a heuristic; Phase G must not rely on it for
  /// person-to-person narrations.
  static MaskedText semantic(
    String text, {
    List<String> ownNames = const <String>[],
  }) => MaskedText._(_maskSemantic(text, ownNames: ownNames), null);

  /// Masks up to [maxPages] pages and [maxLinesPerPage] lines per page of [doc].
  static MaskedDocument document(
    ExtractedDocument doc, {
    required MaskLevel level,
    required int maxPages,
    required int maxLinesPerPage,
  }) => _maskDocument(
    doc,
    level: level,
    maxPages: maxPages,
    maxLinesPerPage: maxLinesPerPage,
  );

  /// True when [word] (compared lower-case) is in the kept-word list or the
  /// month list. Used by AI answer validation (TASK-035).
  static bool isKeptWord(String word) => _isKeptWord(word);

  /// Cleaned, masked business name for a category-suggestion payload, or
  /// `null` when [text] might hold personal data or is not a usable name.
  static MaskedText? merchantName(String text) => _merchantName(text);

  /// The user's category name for a category-suggestion payload, or `null`
  /// when it might hold personal data or is not usable.
  static MaskedText? categoryName(String text) => _categoryName(text);
}
