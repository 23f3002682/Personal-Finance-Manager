/// "Ask Gemini for the layout" for the PDF layout editor (TASK-035).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ai/domain/ai_client.dart';
import '../features/imports/domain/ai_extraction.dart';
import '../features/imports/domain/ai_row_tagging.dart';
import '../features/imports/domain/statement_models.dart';
import '../features/imports/parsing/statement_values.dart' show DateOrder;
import 'ai_preview_dialog.dart';
import 'ai_services.dart';
import 'ai_settings_section.dart' show aiErrorMessage;
import 'app_services.dart';
import 'pdf_layout_column_editor.dart';
import 'pdf_layout_options_section.dart';

/// Shown above the preview: what Gemini can and cannot read.
const aiLayoutPreviewNotice =
    'Letters are replaced by x and digits by 9. Only column headings, labels '
    'such as "Opening Balance", and the positions of words are readable.';

/// Shown after an accepted proposal fills the editor.
const aiLayoutAcceptedMessage =
    'Proposed by Gemini. Check the columns, then continue.';

/// Shown when the proposal failed a check; the editor is left as it was.
String aiLayoutRejectedMessage(LayoutRejection reason) =>
    "Gemini's layout did not pass the checks (${reason.name}). "
    'Assign the columns by hand.';

/// Shown for an unexpected failure of the AI round.
String aiLayoutFailedMessage() => aiErrorMessage(AiErrorCode.malformed);

/// One "Ask Gemini" round: the line to show and, when accepted, the proposal.
typedef AiLayoutOutcome = ({String? message, LayoutAccepted? accepted});

/// Builds the request for page [pageNumber], shows the preview, and on Send
/// asks Gemini. A cancel gives no message; an [AiException] gives its fixed
/// message.
Future<AiLayoutOutcome> askGeminiForLayout(
  BuildContext context,
  WidgetRef ref,
  String accountId, {
  required int pageNumber,
}) async {
  const nothing = (message: null, accepted: null);
  final actions = ref.read(importActionsProvider);
  final request = await actions.buildAiLayoutRequest(
    accountId,
    pageNumber: pageNumber,
  );
  if (!context.mounted) return nothing;
  final send = await showAiPreviewDialog(
    context,
    systemInstruction: request.prompt.systemInstruction,
    payload: request.payload,
    notice: aiLayoutPreviewNotice,
  );
  if (!send) return nothing;
  try {
    final proposal = await actions.inferAiLayout(accountId, request);
    return switch (proposal) {
      LayoutAccepted() => (
        message: aiLayoutAcceptedMessage,
        accepted: proposal,
      ),
      LayoutRejected(:final reason) => (
        message: aiLayoutRejectedMessage(reason),
        accepted: null,
      ),
    };
  } on AiException catch (e) {
    return (message: aiErrorMessage(e.code), accepted: null);
  }
}

/// Shown above the tier-2 preview.
String aiRowsPreviewNotice(StatementType type, DateOrder order) =>
    'Letters are replaced by x. Dates and amounts stay readable so the rows '
    'can be found. Long numbers such as account, card and phone numbers are '
    'masked. The rows will be read as a '
    '${type == StatementType.creditCard ? 'credit card' : 'bank'} statement '
    'with dates ${order == DateOrder.dayFirst ? 'day first' : 'month first'}; '
    'change this in the options below if it is wrong.';

/// Shown when the statement is too long to send whole.
const aiRowsTooLargeMessage =
    'This statement is too long to send. Use the column layout instead.';

/// Shown when Gemini's row answer failed a check; nothing is staged.
String aiRowsRejectedMessage(RowsRejection reason) =>
    "Gemini's answer did not pass the checks (${reason.name}). "
    'Use the column layout instead.';

/// One tier-2 round: the line to show and, when staged, the new batch id.
typedef AiRowsUiOutcome = ({String? message, String? batchId});

/// Builds the whole-document request, shows the preview, and only on Send
/// asks Gemini and stages an accepted answer. A cancel gives no message.
Future<AiRowsUiOutcome> askGeminiForRows(
  BuildContext context,
  WidgetRef ref,
  String accountId, {
  required StatementType statementType,
  required DateOrder dateOrder,
}) async {
  const nothing = (message: null, batchId: null);
  final actions = ref.read(importActionsProvider);
  final request = await actions.buildAiRowsRequest(accountId);
  if (request == null) return (message: aiRowsTooLargeMessage, batchId: null);
  if (!context.mounted) return nothing;
  final send = await showAiPreviewDialog(
    context,
    systemInstruction: request.prompt.systemInstruction,
    payload: request.payload,
    notice: aiRowsPreviewNotice(statementType, dateOrder),
  );
  if (!send) return nothing;
  try {
    final outcome = await actions.stageWithAiRows(
      accountId,
      request,
      statementType: statementType,
      dateOrder: dateOrder,
    );
    final reason = outcome.rejection;
    if (reason != null) {
      return (message: aiRowsRejectedMessage(reason), batchId: null);
    }
    return (message: null, batchId: outcome.batchId);
  } on AiException catch (e) {
    return (message: aiErrorMessage(e.code), batchId: null);
  }
}

/// Replaces the editor drafts with the [accepted] layout (the user can still
/// change everything) and returns the header line index to select.
int applyAiLayoutToDrafts(
  LayoutAccepted accepted,
  List<PdfColumnDraft> columns,
  PdfLayoutOptionsDraft options,
) {
  final layout = accepted.layout;
  for (final old in columns) {
    old.dispose();
  }
  columns
    ..clear()
    ..addAll([for (final c in layout.columns) PdfColumnDraft.fromColumn(c)]);
  options
    ..statementType = layout.statementType
    ..dateOrder = layout.dateOrder
    ..twoDigit20xx = layout.twoDigitYearCentury == 2000
    ..dateHasTime = layout.dateHasTime
    ..newestFirst = layout.newestFirst
    ..unsignedAmountMeans = layout.unsignedAmountMeans;
  for (final old in options.summaryRows) {
    old.dispose();
  }
  options.summaryRows
    ..clear()
    ..addAll([
      for (final entry in layout.summaryLabels.entries)
        PdfSummaryDraft()
          ..labelCtrl.text = entry.key
          ..target = entry.value,
    ]);
  return accepted.headerLineIndex;
}

/// The "Ask Gemini for the layout" button and its result line; nothing at
/// all when AI is off ([aiClientProvider] is null).
class PdfLayoutAiSection extends ConsumerWidget {
  const PdfLayoutAiSection({
    super.key,
    required this.busy,
    required this.message,
    required this.onAsk,
    required this.onAskRows,
  });

  final bool busy;
  final String? message;
  final VoidCallback onAsk;
  final VoidCallback onAskRows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(aiClientProvider).value == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OutlinedButton.icon(
            onPressed: busy ? null : onAsk,
            icon: const Icon(Icons.auto_awesome),
            label: const Text('Ask Gemini for the layout'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: busy ? null : onAskRows,
            icon: const Icon(Icons.auto_awesome),
            label: const Text('Ask Gemini to read the rows'),
          ),
          if (message != null) ...[const SizedBox(height: 8), Text(message!)],
        ],
      ),
    );
  }
}
