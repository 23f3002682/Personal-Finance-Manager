/// Preview dialog showing the exact masked text that will be sent to Gemini.
library;

import 'package:flutter/material.dart';

import '../features/ai/domain/ai_client.dart';

/// Shows a confirmation dialog displaying [notice], [systemInstruction], and
/// [payload.body] from the exact objects passed to [AiClient.generateJson].
///
/// Returns `true` only when the user taps "Send"; returns `false` on "Cancel"
/// or any dismissal. Makes no network call.
Future<bool> showAiPreviewDialog(
  BuildContext context, {
  required String systemInstruction,
  required AiPayload payload,
  required String notice,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => _AiPreviewDialog(
      systemInstruction: systemInstruction,
      payload: payload,
      notice: notice,
    ),
  );
  return confirmed ?? false;
}

class _AiPreviewDialog extends StatelessWidget {
  const _AiPreviewDialog({
    required this.systemInstruction,
    required this.payload,
    required this.notice,
  });

  final String systemInstruction;
  final AiPayload payload;
  final String notice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bodyText = payload.body;
    final monoStyle = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'monospace',
    );
    return AlertDialog(
      title: const Text('This will be sent to Gemini'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(notice),
              const SizedBox(height: 8),
              Text(
                '${bodyText.length} characters',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Instruction', style: theme.textTheme.labelMedium),
                        const SizedBox(height: 4),
                        SelectableText(systemInstruction, style: monoStyle),
                        const SizedBox(height: 12),
                        Text('Payload', style: theme.textTheme.labelMedium),
                        const SizedBox(height: 4),
                        SelectableText(bodyText, style: monoStyle),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Send'),
        ),
      ],
    );
  }
}
