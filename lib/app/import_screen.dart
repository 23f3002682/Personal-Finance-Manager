import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/imports/data/import_repository.dart';
import '../features/imports/domain/bank_profile.dart';
import '../features/imports/parsing/sheet_table.dart';
import '../features/imports/parsing/statement_values.dart';
import '../features/imports/services/coverage.dart';
import '../features/imports/services/import_service.dart';
import '../features/personal/domain/models.dart' show Account;
import 'app_services.dart';
import 'bank_profiles_screen.dart';
import 'import_review_screen.dart';
import 'incoming_files.dart';
import 'ledger_forms.dart';
import 'pdf_layout_screen.dart';
import 'pdf_password_dialog.dart';

part 'import_map_dialog.dart';
part 'import_received_card.dart';

class ImportScreen extends ConsumerStatefulWidget {
  const ImportScreen({super.key});
  @override
  ConsumerState<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends ConsumerState<ImportScreen> {
  String? _accountId;
  bool _busy = false;

  Future<void> _run(Future<void> Function() fn, {String? confirm}) async {
    if (confirm != null && !await confirmAction(context, confirm)) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await fn();
    } on StateError catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (_) {
      if (mounted) showMessage(context, 'Operation failed.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick(String acctId) => _run(() async {
    final doc = await ref.read(importActionsProvider).pickStatement();
    if (doc == null || !mounted) return;
    await _intake(acctId, doc.bytes, doc.name);
  });

  /// Runs a received file through the same intake as a picked one.
  Future<void> _continueReceived(String acctId, IncomingFile file) {
    // The container outlives this screen, so the callback below still works if
    // the user leaves while the intake runs.
    final container = ProviderScope.containerOf(context);
    return _run(
      () => _intake(
        acctId,
        file.bytes,
        file.name,
        onIntakeReturned: () {
          // Drop only the file this intake was for: a newer one may have
          // arrived meanwhile. If the intake throws, the card stays.
          if (identical(container.read(receivedFileProvider), file)) {
            container.read(receivedFileProvider.notifier).set(null);
          }
        },
      ),
    );
  }

  Future<void> _intake(
    String acctId,
    Uint8List bytes,
    String sourceName, {
    VoidCallback? onIntakeReturned,
  }) async {
    final act = ref.read(importActionsProvider);
    final res = await act.intake(
      accountId: acctId,
      bytes: bytes,
      sourceName: sourceName,
      passwordPrompt: ({required previousAttemptFailed}) => mounted
          ? showPdfPasswordDialog(
              context,
              previousAttemptFailed: previousAttemptFailed,
            )
          : Future.value(null),
    );
    onIntakeReturned?.call();
    if (!mounted) return;
    switch (res) {
      case IntakeUnsupported(:final message):
        showMessage(context, message);
      case IntakeStaged(
        :final batchId,
        :final profile,
        :final passwordWasNeeded,
        :final rememberedPasswordFailed,
      ):
        final askPassword =
            passwordWasNeeded &&
            profile != null &&
            (rememberedPasswordFailed ||
                !await act.hasRememberedPassword(profile.id));
        if (!mounted) return;
        await _openReview(
          batchId,
          passwordProfileId: askPassword ? profile.id : null,
          passwordUpdate: askPassword && rememberedPasswordFailed,
          stagedProfile:
              profile != null && profile.sourceFormat == SourceFormat.pdf
              ? profile
              : null,
        );
      case IntakeNeedsMapping(
        :final preview,
        :final suggested,
        :final candidates,
      ):
        final id = await showDialog<String>(
          context: context,
          builder: (_) => _MapDlg(acctId, preview, suggested, candidates, act),
        );
        if (id == null) {
          await act.cancelIntake();
        } else if (mounted) {
          await _openReview(id);
        }
      case IntakeNeedsLayout():
        final id = await Navigator.push<String>(
          context,
          MaterialPageRoute(
            builder: (_) => PdfLayoutScreen(accountId: acctId, result: res),
          ),
        );
        if (id == null) {
          await act.cancelIntake();
        } else if (mounted) {
          await _openReview(id);
        }
    }
  }

  Future<void> _openReview(
    String id, {
    String? passwordProfileId,
    bool passwordUpdate = false,
    BankProfile? stagedProfile,
  }) => Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => ImportReviewScreen(
        batchId: id,
        passwordProfileId: passwordProfileId,
        passwordUpdate: passwordUpdate,
        stagedProfile: stagedProfile,
      ),
    ),
  );

  Future<void> _undo(String acctId, String batchId) => _run(() async {
    final act = ref.read(importActionsProvider);
    try {
      await act.undo(batchId, accountId: acctId);
    } on UndoNeedsConfirmation catch (e) {
      if (!mounted) return;
      final ok = await confirmAction(
        context,
        'Undoing removes ${e.classified} classified/reviewed entries and ${e.attachments} receipt links'
        '${e.scheduleMatches > 0 ? ' and ${e.scheduleMatches} schedule matches' : ''}'
        '${e.tagged > 0 ? ' and ${e.tagged} tagged entries' : ''}. Continue?',
      );
      if (!ok || !mounted) return;
      await act.undo(batchId, accountId: acctId, confirmLoss: true);
    }
    if (mounted) showMessage(context, 'Import undone.');
  });

  @override
  Widget build(BuildContext context) {
    final snapAsync = ref.watch(snapshotProvider);
    final covAsync = ref.watch(importCoverageProvider);
    final received = ref.watch(receivedFileProvider);
    return snapAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => const Center(child: Text('Could not load accounts.')),
      data: (snap) {
        final accts = [
          for (final a in snap.accounts)
            if (!a.archived) a,
        ];
        final sel = accts.any((a) => a.id == _accountId)
            ? _accountId
            : accts.firstOrNull?.id;
        return AbsorbPointer(
          absorbing: _busy,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
            children: [
              if (received != null) _received(received, accts, sel),
              if (accts.isEmpty)
                const Text('Create an account first to import statements.')
              else ...[
                _accountField(accts, sel, 'import-acct'),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: sel == null || _busy ? null : () => _pick(sel),
                      icon: const Icon(Icons.upload_file_outlined),
                      label: const Text('Pick statement (PDF, CSV, XLSX)'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => Navigator.push<void>(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const BankProfilesScreen(),
                              ),
                            ),
                      icon: const Icon(Icons.tune_outlined),
                      label: const Text('Bank profiles'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Import batches',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (sel != null)
                  ref
                      .watch(importBatchesProvider(sel))
                      .when(
                        loading: () => const LinearProgressIndicator(),
                        error: (_, _) => const Text('Could not load batches.'),
                        data: (bs) => bs.isEmpty
                            ? const Text('No imports for this account yet.')
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [for (final b in bs) _batch(sel, b)],
                              ),
                      ),
              ],
              const SizedBox(height: 20),
              Text(
                'Statement coverage (last 12 months)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              covAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (_, _) => const Text('Could not load coverage grid.'),
                data: (g) => _coverage(g, snap),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _accountField(List<Account> accts, String? sel, String keyPrefix) =>
      DropdownButtonFormField<String>(
        key: ValueKey('$keyPrefix-$sel'),
        initialValue: sel,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Account'),
        items: [
          for (final a in accts)
            DropdownMenuItem(value: a.id, child: Text(a.name)),
        ],
        onChanged: (v) => setState(() => _accountId = v),
      );

  Widget _batch(String acctId, ImportBatchSummary b) {
    final p = b.period, act = ref.read(importActionsProvider), c = b.counts;
    final period = p == null ? 'No period' : '${p.start} to ${p.end}';
    void del() => _run(
      () => act.deletePermanently(b.id, accountId: acctId),
      confirm: 'Permanently delete this undone import batch?',
    );
    void disc() => _run(
      () => act.discard(b.id, accountId: acctId),
      confirm: 'Discard this staged import draft?',
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(b.sourceName.isEmpty ? 'Statement' : b.sourceName),
            Text('${b.status} · ${b.reconcileStatus} · $period'),
            Text(
              'Rows: create ${c.create}, dup ${c.skipDuplicate}, skip ${c.skipUser}',
            ),
            Wrap(
              spacing: 8,
              children: [
                if (b.status == 'staged') ...[
                  FilledButton(
                    onPressed: () => _openReview(b.id),
                    child: const Text('Review'),
                  ),
                  OutlinedButton(onPressed: disc, child: const Text('Discard')),
                ],
                if (b.status == 'committed')
                  OutlinedButton(
                    onPressed: () => _undo(acctId, b.id),
                    child: const Text('Undo'),
                  ),
                if (b.status == 'undone')
                  TextButton(
                    onPressed: del,
                    child: const Text('Delete permanently'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _coverage(CoverageGrid grid, OverviewSnapshot snap) {
    if (grid.accountIds.isEmpty) {
      return const Text('No statement-tracked accounts yet.');
    }
    String name(String id) =>
        snap.accounts.where((a) => a.id == id).firstOrNull?.name ?? id;
    String mark(CoverageStatus s) => switch (s) {
      CoverageStatus.reconciled => '✓',
      CoverageStatus.incomplete => '!',
      CoverageStatus.missing => '–',
    };
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 12,
        horizontalMargin: 8,
        columns: [
          const DataColumn(label: Text('Account')),
          for (final m in grid.months) DataColumn(label: Text(m.toIso())),
        ],
        rows: [
          for (final id in grid.accountIds)
            DataRow(
              cells: [
                DataCell(Text(name(id))),
                for (final m in grid.months)
                  DataCell(Text(mark(grid.statusFor(id, m)))),
              ],
            ),
        ],
      ),
    );
  }
}
