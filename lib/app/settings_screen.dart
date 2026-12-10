import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/backup/backup_service.dart';
import 'ai_settings_section.dart';
import 'app_invalidation.dart';
import 'app_services.dart';
import 'investments/investments_screen.dart';
import 'ledger_forms.dart';
import 'phase_d/phase_d_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, required this.services});
  final AppServices services;
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _busy = false;
  String? _status;
  int? _month;
  int? _bytes, _count;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final month = await widget.services.settings.financialYearStartMonth();
      final usage = await widget.services.attachments.storageUsage();
      if (mounted) {
        setState(() {
          _month = month;
          _bytes = usage.encryptedBytes;
          _count = usage.fileCount;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'Could not read local storage settings.');
      }
    }
  }

  Future<void> _backup(bool restore) async {
    final confirmed =
        !restore ||
        await confirmAction(
          context,
          'Restore replaces all current accounts, entries and receipts. Make a backup of current data first. Continue?',
        );
    if (!mounted || !confirmed) return;
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _PassphraseDialog(confirm: !restore),
    );
    if (password == null || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _status = restore ? 'Validating and restoring…' : 'Encrypting backup…';
    });
    try {
      // Finish any overview read before starting the exclusive backup operation.
      await ref.read(snapshotProvider.future);
      if (restore) {
        final file = await widget.services.platformFiles.pickBackup();
        if (file == null) {
          if (mounted) setState(() => _status = 'Restore cancelled.');
          return;
        }
        await widget.services.backups.restore(
          bytes: file.bytes,
          passphrase: password,
        );
        invalidateAllUserData(container);
        if (mounted) setState(() => _status = 'Backup restored successfully.');
      } else {
        final bytes = await widget.services.backups.export(
          passphrase: password,
        );
        final saved = await widget.services.platformFiles.saveBackup(bytes);
        if (mounted) {
          setState(
            () => _status = saved
                ? 'Encrypted backup saved. Keep your recovery passphrase safe.'
                : 'Save cancelled.',
          );
        }
      }
      await _refresh();
    } on BackupException catch (error) {
      if (mounted) {
        setState(
          () => _status = switch (error.code) {
            BackupError.authenticationFailed => 'Wrong passphrase or damaged backup. Current data was not replaced.',
            BackupError.tooLarge => 'Backup exceeds the supported size limits. Current data was not replaced.',
            BackupError.invalidPassphrase =>
              'Use a recovery passphrase of at least 12 characters.',
            _ =>
              'Backup operation failed safely. Current data was not replaced.',
          },
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _status = 'Could not finish the backup operation. Check file access and free storage.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Settings and backup'),
        automaticallyImplyLeading: !_busy,
      ),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('Reporting', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            if (_month != null)
              DropdownButtonFormField<int>(
                key: ValueKey(_month),
                initialValue: _month,
                decoration: const InputDecoration(
                  labelText: 'Financial year starts in',
                ),
                items: [
                  for (var i = 1; i <= 12; i++)
                    DropdownMenuItem(value: i, child: Text(_months[i - 1])),
                ],
                onChanged: (v) async {
                  if (v == null) return;
                  try {
                    await widget.services.settings.setFinancialYearStartMonth(
                      v,
                    );
                    if (mounted) {
                      setState(() {
                        _month = v;
                        _status = 'Reporting year saved. Dates and balances are unchanged.';
                      });
                    }
                  } catch (_) {
                    if (mounted) {
                      setState(
                        () => _status = 'Could not save reporting settings.',
                      );
                    }
                  }
                },
              ),
            const SizedBox(height: 8),
            const Text(
              'This affects yearly report grouping only, not account balances.',
            ),
            const SizedBox(height: 28),
            Text(
              'Encrypted backup',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text(
              'Backups include all local records and receipts. Use a unique recovery passphrase of at least 12 characters. '
              'It is not stored and cannot be recovered. Restore replaces, rather than merges, your data.',
            ),
            const SizedBox(height: 8),
            Text(
              'Limits: ${BackupService.maxPayloadBytes ~/ (1024 * 1024)} MiB backup, ${BackupService.maxRows ~/ 1000}k rows, ${BackupService.maxTotalAttachmentBytes ~/ (1024 * 1024)} MiB receipts. Larger backups fail explicitly.',
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => _backup(false),
              icon: const Icon(Icons.save_outlined),
              label: const Text('Export encrypted backup'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => _backup(true),
              icon: const Icon(Icons.restore),
              label: const Text('Restore encrypted backup'),
            ),
            const SizedBox(height: 28),
            Text(
              'Receipt storage',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              _bytes == null
                  ? 'Reading usage…'
                  : '$_count files · ${(_bytes! + 1023) ~/ 1024} KiB encrypted storage',
            ),
            const Text('Maximum 10 MiB per receipt. OCR is not included.'),
            TextButton(
              onPressed: () async {
                if (!await confirmAction(
                  context,
                  'Remove encrypted files with no receipt links? Linked receipts are kept.',
                )) {
                  return;
                }
                if (!mounted) return;
                setState(() => _busy = true);
                try {
                  final count = await widget.services.attachments
                      .collectOrphans();
                  if (mounted) {
                    setState(() => _status = 'Removed $count unused files.');
                  }
                  await _refresh();
                } catch (_) {
                  if (mounted) {
                    setState(
                      () => _status = 'Unused files could not be removed.',
                    );
                  }
                } finally {
                  if (mounted) setState(() => _busy = false);
                }
              },
              child: const Text('Clear unused receipt files'),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(_status!),
              ),
            const SizedBox(height: 28),
            AiSettingsSection(services: widget.services),
            const SizedBox(height: 28),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.rule),
              title: const Text('Rules & recurring'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const PhaseDScreen()),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.trending_up),
              title: const Text('Investments'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const InvestmentsScreen(),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({required this.confirm});
  final bool confirm;
  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController(),
      _confirmation = TextEditingController();
  @override
  void dispose() {
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Recovery passphrase'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _password,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Passphrase'),
              validator: (s) => (s ?? '').runes.length < 12
                  ? 'Use at least 12 characters'
                  : null,
            ),
            if (widget.confirm) ...[
              const SizedBox(height: 16),
              TextFormField(
                controller: _confirmation,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Confirm passphrase',
                ),
                validator: (s) => s != _password.text
                    ? 'Passphrases must match exactly'
                    : null,
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState!.validate()) {
            Navigator.pop(context, _password.text);
          }
        },
        child: const Text('Continue'),
      ),
    ],
  );
}
