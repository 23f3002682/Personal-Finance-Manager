import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../ledger_forms.dart';
import 'phase_d_providers.dart';

/// Runs [action]; returns its value, or null after showing the failure as a
/// SnackBar (`phaseDErrorMessage`).
Future<T?> guarded<T extends Object>(
  BuildContext context,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } catch (error) {
    if (context.mounted) showMessage(context, phaseDErrorMessage(error));
    return null;
  }
}

/// Like [guarded] for actions without a value; true when it succeeded.
Future<bool> guardedRun(
  BuildContext context,
  Future<void> Function() action,
) async =>
    await guarded(context, () async {
      await action();
      return true;
    }) ??
    false;

/// Loading, error and data states of a provider value.
Widget asyncView<T>(AsyncValue<T> value, Widget Function(T data) data) =>
    value.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => const Center(child: Text('Could not load.')),
      data: data,
    );

/// `YYYY-MM` text as a month, or null when it is not one.
YearMonth? tryParseMonth(String text) {
  try {
    return YearMonth.parse(text.trim());
  } on FormatException {
    return null;
  }
}

/// A section heading inside a tab.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

/// Asks for one line of text; returns null when cancelled.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String? helper,
}) => showDialog<String>(
  context: context,
  builder: (_) =>
      _TextDialog(title: title, label: label, initial: initial, helper: helper),
);

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.helper,
  });
  final String title, label, initial;
  final String? helper;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('Save'),
      ),
    ],
  );
}
