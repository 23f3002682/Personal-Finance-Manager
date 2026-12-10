/// Builds the masked layout request, sends it, and validates the answer.
library;

import '../../ai/domain/ai_client.dart';
import '../../ai/domain/ai_prompts.dart';
import '../../ai/domain/masking_service.dart';
import '../domain/ai_extraction.dart';
import '../domain/ai_row_tagging.dart';
import '../domain/extracted_document.dart';
import '../domain/statement_models.dart';
import '../parsing/statement_values.dart';
import '../parsing/table_start.dart';

/// The exact objects the preview shows and the client then receives.
final class LayoutRequest {
  /// Creates a request; normally built by [layoutRequestFor].
  const LayoutRequest({
    required this.prompt,
    required this.payload,
    required this.sent,
  });

  /// The fixed prompt sent with [payload]; the preview shows its instruction.
  final AiPrompt prompt;
  final AiPayload payload;

  /// The masked lines [payload] was rendered from; validation checks the
  /// answer against these.
  final MaskedDocument sent;
}

/// Masks one page of [doc] at [MaskLevel.structure] (60 lines at most) into
/// a [LayoutRequest]: page [pageNumber], or [suggestTableStartPage] when
/// null. Pure; nothing from any other page is included. Throws
/// [ArgumentError] when [doc] has no such page.
LayoutRequest layoutRequestFor(ExtractedDocument doc, {int? pageNumber}) {
  final number = pageNumber ?? suggestTableStartPage(doc);
  final page = doc.pages.where((p) => p.pageNumber == number).firstOrNull;
  if (page == null) {
    throw ArgumentError('Page $number is not in the document.');
  }
  final sent = MaskingService.document(
    ExtractedDocument(sourceName: doc.sourceName, pages: [page]),
    level: MaskLevel.structure,
    maxPages: 1,
    maxLinesPerPage: 60,
  );
  return LayoutRequest(
    prompt: AiPrompt.statementLayoutV1,
    payload: AiPayload.document(sent),
    sent: sent,
  );
}

/// The exact objects the preview shows and the client then receives (tier 2).
final class RowsRequest {
  /// Creates a request; normally built by [rowsRequestFor].
  const RowsRequest({
    required this.prompt,
    required this.payload,
    required this.sent,
  });

  /// Always [AiPrompt.statementRowsV1].
  final AiPrompt prompt;
  final AiPayload payload;

  /// The masked lines [payload] was rendered from; validation checks the
  /// answer against these.
  final MaskedDocument sent;
}

/// Max pages sent in one tier-2 request.
const int maxRowsRequestPages = 40;

/// Max lines per page sent in one tier-2 request.
const int maxRowsRequestLinesPerPage = 200;

/// Masks the whole of [doc] at [MaskLevel.datesAndAmounts]. Pure. Returns
/// null when the document cannot be sent whole (too large); never truncates.
RowsRequest? rowsRequestFor(ExtractedDocument doc) {
  if (doc.pages.length > maxRowsRequestPages ||
      doc.pages.any((p) => p.lines.length > maxRowsRequestLinesPerPage)) {
    return null;
  }
  final MaskedDocument sent;
  final AiPayload payload;
  try {
    sent = MaskingService.document(
      doc,
      level: MaskLevel.datesAndAmounts,
      maxPages: maxRowsRequestPages,
      maxLinesPerPage: maxRowsRequestLinesPerPage,
    );
  } on ArgumentError {
    return null;
  }
  try {
    payload = AiPayload.document(sent);
  } on ArgumentError {
    return null;
  }
  return RowsRequest(
    prompt: AiPrompt.statementRowsV1,
    payload: payload,
    sent: sent,
  );
}

/// AI tiers 1 and 2: asks [client] for a PDF layout or for the rows as
/// pointers, and validates the answer locally.
final class StatementAiExtractor {
  /// Creates an extractor that calls [client].
  StatementAiExtractor(this.client);

  final AiClient client;

  /// Pure; the preview and the call use this one object.
  LayoutRequest buildLayoutRequest(ExtractedDocument doc, {int? pageNumber}) =>
      layoutRequestFor(doc, pageNumber: pageNumber);

  /// Sends [request] and validates the answer against [doc]. [AiException]
  /// passes through unchanged; the answer is not kept.
  Future<LayoutProposal> inferLayout(
    ExtractedDocument doc,
    LayoutRequest request,
  ) async {
    final answer = await client.generateJson(
      prompt: request.prompt,
      payload: request.payload,
    );
    return validateLayoutProposal(answer, doc: doc, sent: request.sent);
  }

  /// Pure; the preview and the call use this one object. Null when [doc] is
  /// too large to send whole.
  RowsRequest? buildRowsRequest(ExtractedDocument doc) => rowsRequestFor(doc);

  /// Sends [request] and validates the pointer answer against [doc] with the
  /// user's [statementType] and [dateOrder]. [AiException] passes through
  /// unchanged; nothing is logged or kept.
  Future<RowsProposal> tagRows(
    ExtractedDocument doc,
    RowsRequest request, {
    required StatementType statementType,
    required DateOrder dateOrder,
  }) async {
    final answer = await client.generateJson(
      prompt: request.prompt,
      payload: request.payload,
    );
    return validateRowTagging(
      answer,
      doc: doc,
      sent: request.sent,
      statementType: statementType,
      dateOrder: dateOrder,
    );
  }
}
