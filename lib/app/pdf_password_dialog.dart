import 'package:flutter/material.dart';

/// Prompts the user for a PDF statement password without retaining it in UI state.
Future<String?> showPdfPasswordDialog(
  BuildContext context, {
  required bool previousAttemptFailed,
}) => showDialog<String>(
  context: context,
  builder: (_) =>
      _PdfPasswordDialog(previousAttemptFailed: previousAttemptFailed),
);

class _PdfPasswordDialog extends StatefulWidget {
  const _PdfPasswordDialog({required this.previousAttemptFailed});

  final bool previousAttemptFailed;

  @override
  State<_PdfPasswordDialog> createState() => _PdfPasswordDialogState();
}

class _PdfPasswordDialogState extends State<_PdfPasswordDialog> {
  final _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Statement password'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          const Text('This statement is password protected.'),
          if (widget.previousAttemptFailed)
            Text(
              'That password did not open the file.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          TextField(
            controller: _controller,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            autofocus: true,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Password',
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Show password' : 'Hide password',
                icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Open')),
      ],
    );
  }
}
