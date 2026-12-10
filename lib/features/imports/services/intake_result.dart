import '../domain/bank_profile.dart';
import '../parsing/sheet_table.dart';

/// Outcome of statement intake for a user-selected file.
sealed class IntakeResult {
  const IntakeResult();

  /// File matched a unique active profile and was staged immediately.
  const factory IntakeResult.staged({
    required String batchId,
    BankProfile? profile,
    bool passwordWasNeeded,
    bool rememberedPasswordFailed,
  }) = IntakeStaged;

  /// File is a valid CSV/XLSX sheet awaiting column mapping or profile pick.
  factory IntakeResult.needsMapping({
    required SheetTable preview,
    CsvMapping? suggested,
    List<BankProfile> candidates,
  }) = IntakeNeedsMapping;

  /// File is a text PDF awaiting manual column layout or profile pick.
  factory IntakeResult.needsLayout({
    required List<IntakePdfPage> pages,
    required int initialPageNumber,
    List<BankProfile> candidates,
    bool passwordWasNeeded,
    bool rememberedPasswordFailed,
  }) = IntakeNeedsLayout;

  /// File format is unsupported or failed safe extraction.
  const factory IntakeResult.unsupported(String message) = IntakeUnsupported;
}

/// Result when intake auto-matched a single active profile and staged it.
final class IntakeStaged extends IntakeResult {
  /// Creates a staged intake result.
  const IntakeStaged({
    required this.batchId,
    this.profile,
    this.passwordWasNeeded = false,
    this.rememberedPasswordFailed = false,
  });

  final String batchId;
  final BankProfile? profile;
  final bool passwordWasNeeded;
  final bool rememberedPasswordFailed;
}

/// Result when the user must confirm or pick a column mapping before staging.
final class IntakeNeedsMapping extends IntakeResult {
  /// Creates a sheet-mapping intake result with unmodifiable [candidates].
  IntakeNeedsMapping({
    required this.preview,
    this.suggested,
    List<BankProfile> candidates = const [],
  }) : candidates = List<BankProfile>.unmodifiable(candidates);

  final SheetTable preview;
  final CsvMapping? suggested;
  final List<BankProfile> candidates;
}

/// One page of an in-memory PDF as shown on the layout screen.
final class IntakePdfPage {
  /// Creates a page with an unmodifiable copy of [lines].
  IntakePdfPage({required this.pageNumber, required List<String> lines})
    : lines = List<String>.unmodifiable(lines);

  final int pageNumber;
  final List<String> lines;
}

/// Result when a text PDF needs manual layout setup or profile disambiguation.
final class IntakeNeedsLayout extends IntakeResult {
  /// Creates a PDF-layout intake result with unmodifiable lists. Throws
  /// [ArgumentError] when [pages] is empty or has no [initialPageNumber].
  IntakeNeedsLayout({
    required List<IntakePdfPage> pages,
    required this.initialPageNumber,
    List<BankProfile> candidates = const [],
    this.passwordWasNeeded = false,
    this.rememberedPasswordFailed = false,
  }) : pages = List<IntakePdfPage>.unmodifiable(pages),
       candidates = List<BankProfile>.unmodifiable(candidates) {
    if (pages.isEmpty) {
      throw ArgumentError('A PDF layout needs at least one page.');
    }
    if (!pages.any((p) => p.pageNumber == initialPageNumber)) {
      throw ArgumentError.value(
        initialPageNumber,
        'initialPageNumber',
        'Unknown page.',
      );
    }
  }

  /// Every page of the document in document order, empty pages included.
  final List<IntakePdfPage> pages;

  /// The page the layout screen opens on.
  final int initialPageNumber;
  final List<BankProfile> candidates;
  final bool passwordWasNeeded;
  final bool rememberedPasswordFailed;
}

/// Result when the selected file cannot be imported on this route.
final class IntakeUnsupported extends IntakeResult {
  /// Creates an unsupported-file intake result with a user-safe [message].
  const IntakeUnsupported(this.message);

  final String message;
}
