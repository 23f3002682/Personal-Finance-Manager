import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/money/money_format.dart';
import '../features/imports/domain/statement_models.dart';
import 'app_services.dart';
import 'ledger_forms.dart';

/// Shows PDF-specific credit card due details, remembered-password prompt,
/// and the "Use a different layout" action.
class ImportReviewPdfSection extends ConsumerStatefulWidget {
  const ImportReviewPdfSection({
    super.key,
    required this.cardDue,
    this.passwordProfileId,
    this.passwordUpdate = false,
    this.onUseDifferentLayout,
  });

  final CardDueInfo? cardDue;
  final String? passwordProfileId;
  final bool passwordUpdate;
  final VoidCallback? onUseDifferentLayout;

  @override
  ConsumerState<ImportReviewPdfSection> createState() =>
      _ImportReviewPdfSectionState();
}

class _ImportReviewPdfSectionState
    extends ConsumerState<ImportReviewPdfSection> {
  bool _saving = false;
  bool _saved = false;

  Future<void> _savePassword() async {
    final profileId = widget.passwordProfileId;
    if (profileId == null || _saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(importActionsProvider).rememberCurrentPassword(profileId);
      if (!mounted) return;
      setState(() => _saved = true);
      showMessage(context, 'Password saved.');
    } on StateError catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (_) {
      if (mounted) {
        showMessage(context, 'The password could not be saved on this device.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final due = widget.cardDue;
    final showPasswordPrompt = widget.passwordProfileId != null && !_saved;
    final onDifferentLayout = widget.onUseDifferentLayout;
    if (due == null && !showPasswordPrompt && onDifferentLayout == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (due != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  _dueLine(
                    'Total due',
                    due.totalDue == null
                        ? 'not printed'
                        : MoneyFormat.format(due.totalDue!),
                  ),
                  _dueLine(
                    'Minimum due',
                    due.minimumDue == null
                        ? 'not printed'
                        : MoneyFormat.format(due.minimumDue!),
                  ),
                  _dueLine(
                    'Payment due date',
                    due.dueDate == null ? 'not printed' : due.dueDate!.toIso(),
                  ),
                ],
              ),
            ),
          ),
        if (showPasswordPrompt)
          Card(
            child: ListTile(
              onTap: _saving ? null : _savePassword,
              leading: const Icon(Icons.key_outlined),
              title: Text(
                widget.passwordUpdate
                    ? 'Update the remembered password'
                    : "Remember this statement's password on this device",
              ),
              trailing: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.chevron_right),
            ),
          ),
        if (onDifferentLayout != null)
          OutlinedButton.icon(
            onPressed: onDifferentLayout,
            icon: const Icon(Icons.tune_outlined),
            label: const Text('Use a different layout'),
          ),
      ],
    );
  }

  Widget _dueLine(String label, String value) => Row(
    children: [
      Expanded(child: Text(label)),
      Text(value),
    ],
  );
}
