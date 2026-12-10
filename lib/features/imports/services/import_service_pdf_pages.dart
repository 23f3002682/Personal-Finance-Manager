part of 'import_service.dart';

/// Page-aware helpers for multi-page PDFs (TASK-061): cover pages can come
/// before the transaction table, so nothing here assumes page 1.
extension _ImportServicePdfPages on ImportService {
  ExtractedPage? _findPage(ExtractedDocument doc, int pageNumber) {
    for (final page in doc.pages) {
      if (page.pageNumber == pageNumber) return page;
    }
    return null;
  }

  /// Every page in document order, empty pages included.
  List<IntakePdfPage> _intakePages(ExtractedDocument doc) => [
    for (final page in doc.pages)
      IntakePdfPage(
        pageNumber: page.pageNumber,
        lines: [for (final line in page.lines) line.text],
      ),
  ];

  /// Header signature → where it first appears (first 80 lines of each page,
  /// document order; the first occurrence wins).
  Map<String, TableStart> _signatureIndex(ExtractedDocument doc) {
    final index = <String, TableStart>{};
    for (final page in doc.pages) {
      final lines = page.lines.take(80).toList();
      for (var i = 0; i < lines.length; i++) {
        final signature = normalizeSignature(lines[i].words.map((w) => w.text));
        if (signature.isEmpty) continue;
        index.putIfAbsent(
          signature,
          () => TableStart(pageNumber: page.pageNumber, lineIndex: i),
        );
      }
    }
    return index;
  }

  /// The in-memory PDF, or [StateError] when there is none.
  ExtractedDocument _requirePdfDoc() {
    final doc = _current?.pdfDoc;
    if (doc == null) {
      throw StateError('Pick the file again.');
    }
    return doc;
  }

  /// Page [pageNumber] of [doc], or [ArgumentError] when it does not exist.
  ExtractedPage _requirePage(ExtractedDocument doc, int pageNumber) {
    final page = _findPage(doc, pageNumber);
    if (page == null) {
      throw ArgumentError.value(pageNumber, 'pageNumber', 'Unknown page.');
    }
    return page;
  }

  /// Validates the user's header choice for [accountId]'s in-memory PDF.
  TableStart _tableStartFor({
    required String accountId,
    required int pageNumber,
    required int headerLineIndex,
  }) {
    final current = _current;
    final doc = current?.pdfDoc;
    if (current == null || doc == null || current.accountId != accountId) {
      throw StateError('Pick the file again.');
    }
    final page = _requirePage(doc, pageNumber);
    RangeError.checkValidIndex(headerLineIndex, page.lines, 'headerLineIndex');
    return TableStart(pageNumber: pageNumber, lineIndex: headerLineIndex);
  }

  List<LayoutColumn> _proposeColumnsFor(
    int headerLineIndex, {
    required int pageNumber,
  }) {
    final doc = _requirePdfDoc();
    final page = _requirePage(doc, pageNumber);
    RangeError.checkValidIndex(headerLineIndex, page.lines, 'headerLineIndex');
    return proposeColumns(
      doc,
      pageNumber: pageNumber,
      headerLineIndex: headerLineIndex,
    );
  }

  List<List<String>> _previewCellsFor({
    required int headerLineIndex,
    required List<LayoutColumn> columns,
    required int pageNumber,
  }) {
    final doc = _requirePdfDoc();
    final page = _requirePage(doc, pageNumber);
    RangeError.checkValidIndex(headerLineIndex, page.lines, 'headerLineIndex');
    return previewCells(page.lines.sublist(headerLineIndex + 1), columns);
  }

  Future<IntakeNeedsLayout> _useDifferentLayout(String batchId) async {
    final current = _current;
    final doc = current?.pdfDoc;
    final profile = current?.stagedFromProfile;
    if (current == null ||
        current.sourceFormat != SourceFormat.pdf ||
        current.batchId != batchId ||
        doc == null ||
        profile == null) {
      throw StateError('Pick the file again.');
    }
    await _imports.discard(batchId);
    _current = current.withoutStagedPdf();
    return IntakeNeedsLayout(
      pages: _intakePages(doc),
      initialPageNumber:
          current.pdfTableStart?.pageNumber ?? suggestTableStartPage(doc),
      candidates: [profile],
      passwordWasNeeded: current.passwordWasNeeded,
      rememberedPasswordFailed: current.rememberedPasswordFailed,
    );
  }
}
