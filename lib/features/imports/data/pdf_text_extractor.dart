import 'dart:typed_data';

import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

/// Base class for all extraction failures. Messages are user-presentable and
/// never contain document contents.
class StatementExtractionException implements Exception {
  const StatementExtractionException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The PDF is encrypted and no (or no usable) password was supplied.
class PdfPasswordRequiredException extends StatementExtractionException {
  const PdfPasswordRequiredException()
    : super('This PDF is password protected. Enter the password to import it.');
}

/// A password was supplied but did not open the PDF.
class PdfWrongPasswordException extends StatementExtractionException {
  const PdfWrongPasswordException()
    : super('The password was not accepted. Please try again.');
}

/// Asked whenever the PDF needs a password. Return `null` to cancel.
/// [previousAttemptFailed] is true when the last password was wrong.
/// Implementations must not log passwords; remembering one is done only by
/// `ImportService` through `SecretStore` (D-029).
typedef PdfPasswordPrompt = Future<String?> Function({
  required bool previousAttemptFailed,
});

/// Extracts positioned text from PDFs using pdfrx/PDFium.
///
/// The initialisation of the PDF engine is the caller's job:
/// * Flutter app: `await pdfrxFlutterInitialize()` once at start-up.
/// * Dart CLI / tests without Flutter: `await pdfrxInitialize()`.
///
/// Limits bound accepted evidence and adapter work. PDFium still decodes each
/// page internally before its text/box counts can be checked; these are not
/// native-engine memory or execution-time guarantees.
class PdfTextExtractor {
  const PdfTextExtractor({
    this.maxBytes = 30 * 1024 * 1024,
    this.maxPages = 500,
    this.maxCharactersPerPage = 200000,
    this.maxCharacters = 2000000,
    this.maxPageDimension = 14400,
    this.maxPasswordAttempts = 3,
  });

  /// Files larger than this are rejected before parsing.
  final int maxBytes;
  final int maxPages;

  /// Text budgets count UTF-16 code units (including whitespace).
  final int maxCharactersPerPage;
  final int maxCharacters;

  /// Maximum width or height in PDF points.
  final double maxPageDimension;
  final int maxPasswordAttempts;

  Future<ExtractedDocument> extract(
    Uint8List bytes, {
    required String sourceName,
    PdfPasswordPrompt? passwordPrompt,
  }) async {
    if (maxBytes <= 0 ||
        maxPages <= 0 ||
        maxCharactersPerPage <= 0 ||
        maxCharacters <= 0 ||
        !maxPageDimension.isFinite ||
        maxPageDimension <= 0 ||
        maxPasswordAttempts <= 0) {
      throw ArgumentError('PDF extraction limits must be finite and positive.');
    }
    if (bytes.isEmpty) {
      throw const StatementExtractionException('The selected file is empty.');
    }
    if (bytes.length > maxBytes) {
      throw const StatementExtractionException(
        'The file is too large to import.',
      );
    }

    var attempts = 0;
    Future<String?> provider() async {
      if (passwordPrompt == null || attempts >= maxPasswordAttempts) {
        return null;
      }
      final password = await passwordPrompt(
        previousAttemptFailed: attempts > 0,
      );
      if (password != null) attempts++;
      return password;
    }

    PdfDocument document;
    try {
      document = await PdfDocument.openData(
        bytes,
        passwordProvider: provider,
        sourceName: sourceName,
      );
    } on PdfPasswordException {
      throw attempts > 0
          ? const PdfWrongPasswordException()
          : const PdfPasswordRequiredException();
    } on PdfException {
      throw const StatementExtractionException(
        'This file could not be opened as a PDF. It may be damaged or unsupported.',
      );
    } on Object {
      throw const StatementExtractionException(
        'This file could not be read. It may be damaged or unsupported.',
      );
    }

    try {
      if (document.pages.isEmpty) {
        throw const StatementExtractionException('This PDF has no pages.');
      }
      if (document.pages.length > maxPages) {
        throw const StatementExtractionException(
          'This PDF has too many pages.',
        );
      }
      final pages = <ExtractedPage>[];
      var characters = 0;
      for (final page in document.pages) {
        if (page.pageNumber != pages.length + 1) {
          throw const StatementExtractionException(
            'This PDF has invalid page order.',
          );
        }
        _validatePageDimension(page.width, maxPageDimension);
        _validatePageDimension(page.height, maxPageDimension);

        // pdfrx_engine 0.6.1 writes GetUnicode values and boxes per PDFium
        // character. PDFium can expose surrogate halves with duplicate boxes.
        // Use raw evidence to validate indexing before any whitespace rewriting.
        final text = await page.loadText();
        if (text == null) {
          throw const StatementExtractionException(
            'Text evidence could not be loaded from this PDF.',
          );
        }
        if (text.fullText.length > maxCharactersPerPage ||
            text.charRects.length > maxCharactersPerPage ||
            text.fullText.length > maxCharacters - characters ||
            text.charRects.length > maxCharacters - characters) {
          throw const StatementExtractionException(
            'This PDF contains too much text to import.',
          );
        }
        characters += text.fullText.length;
        final words = wordsFromCharacters(
          fullText: text.fullText,
          charRects: [
            for (final r in text.charRects)
              (left: r.left, top: r.top, right: r.right, bottom: r.bottom),
          ],
          pageWidth: page.width,
          pageHeight: page.height,
        );
        pages.add(
          ExtractedPage(
            pageNumber: page.pageNumber,
            width: page.width,
            height: page.height,
            lines: groupWordsIntoLines(words),
          ),
        );
      }
      return ExtractedDocument(sourceName: sourceName, pages: pages);
    } on StatementExtractionException {
      rethrow;
    } on Object {
      throw const StatementExtractionException(
        'Text could not be read from this PDF.',
      );
    } finally {
      await document.dispose();
    }
  }
}

void _validatePageDimension(double value, double maximum) {
  if (!value.isFinite || value <= 0 || value > maximum) {
    throw const StatementExtractionException(
      'This PDF has invalid or unsupported page dimensions.',
    );
  }
}

/// Character box in PDF page coordinates (origin bottom-left, y up).
typedef CharBox = ({double left, double top, double right, double bottom});

/// Converts character boxes into words (top-left origin).
///
/// Accepts exact Unicode-scalar or UTF-16 indexing. In the UTF-16 form both
/// surrogate boxes must coincide, as observed with PDFium's ToUnicode mapping;
/// an inconsistent count or ambiguous surrogate geometry is an error.
/// Whitespace always ends a word. A horizontal gap wider than
/// [gapFactor] × word/glyph ink height also ends a word. The default allows
/// ordinary glyph side bearings (notably `1,` in Helvetica). A vertical jump ends a word
/// even when PDF text runs omit a newline. Invalid evidence fails as a whole;
/// neither excess boxes nor text without usable geometry is discarded.
List<ExtractedWord> wordsFromCharacters({
  required String fullText,
  required List<CharBox> charRects,
  required double pageWidth,
  required double pageHeight,
  double gapFactor = 0.5,
}) {
  _validatePageDimension(pageWidth, double.maxFinite);
  _validatePageDimension(pageHeight, double.maxFinite);
  if (!gapFactor.isFinite || gapFactor < 0) {
    throw ArgumentError(
      'The character gap factor must be finite and nonnegative.',
    );
  }
  final scalars = fullText.runes.toList(growable: false);
  final utf16Boxes = fullText.length == charRects.length;
  if (!utf16Boxes && scalars.length != charRects.length) {
    throw const StatementExtractionException(
      'This PDF has inconsistent text and character geometry.',
    );
  }
  final words = <ExtractedWord>[];
  final buffer = StringBuffer();
  double? left;
  double? right;
  double? top;
  double? bottom;
  CharBox? previous;

  void flush() {
    if (buffer.isNotEmpty) {
      words.add(
        ExtractedWord(
          text: buffer.toString(),
          left: left!,
          top: top!,
          right: right!,
          bottom: bottom!,
        ),
      );
    }
    buffer.clear();
    left = right = top = bottom = null;
    previous = null;
  }

  var rectIndex = 0;
  for (final rawScalar in scalars) {
    // PDFium replaces a line-end hyphen with U+0002 (CHAR_HYPHEN) in
    // FPDFText_GetText while keeping the hyphen glyph's bounding box.
    final scalar = rawScalar == 0x0002 ? 0x002d : rawScalar;
    final char = String.fromCharCode(scalar);
    final whitespace = _whitespace.hasMatch(char);
    if ((scalar >= 0xd800 && scalar <= 0xdfff) ||
        (!whitespace && (scalar < 0x20 || scalar == 0x7f))) {
      throw const StatementExtractionException(
        'This PDF contains invalid or unmapped text characters.',
      );
    }
    final box = charRects[rectIndex++];
    if (utf16Boxes && scalar > 0xffff && charRects[rectIndex++] != box) {
      throw const StatementExtractionException(
        'This PDF has inconsistent Unicode character geometry.',
      );
    }
    // PDFium generates degenerate boxes for separators. They are valid only
    // for whitespace; a visible character must have a usable rectangle.
    if (!box.left.isFinite ||
        !box.top.isFinite ||
        !box.right.isFinite ||
        !box.bottom.isFinite ||
        box.left < 0 ||
        box.bottom < 0 ||
        box.right > pageWidth ||
        box.top > pageHeight ||
        box.right < box.left ||
        box.top < box.bottom ||
        (!whitespace && (box.right == box.left || box.top == box.bottom))) {
      throw const StatementExtractionException(
        'This PDF has invalid character geometry.',
      );
    }
    if (whitespace) {
      flush();
      continue;
    }
    final charTop = pageHeight - box.top;
    final charBottom = pageHeight - box.bottom;
    final charHeight = charBottom - charTop;
    final last = previous;
    // Raw punctuation has short ink boxes. Using only the current glyph's
    // height would split ordinary amounts at commas/decimal points.
    final wordHeight = top == null ? charHeight : bottom! - top!;
    final gapHeight = wordHeight > charHeight ? wordHeight : charHeight;
    final gapLimit = gapHeight * gapFactor;
    if (!gapLimit.isFinite) {
      throw ArgumentError('The character gap limit must be finite.');
    }
    if (last != null &&
        (box.left - last.right > gapLimit ||
            box.top <= last.bottom ||
            box.bottom >= last.top)) {
      flush();
    }
    buffer.write(char);
    left = left == null || box.left < left! ? box.left : left;
    right = right == null || box.right > right! ? box.right : right;
    top = top == null || charTop < top! ? charTop : top;
    bottom = bottom == null || charBottom > bottom! ? charBottom : bottom;
    previous = box;
  }
  flush();
  return words;
}

final _whitespace = RegExp(r'^\s$', unicode: true);
