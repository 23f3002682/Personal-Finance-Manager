import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/dates/local_date.dart';
import '../core/money/money_format.dart';
import '../features/imports/data/import_repository.dart';
import '../features/imports/data/import_suggestions.dart'
    show ImportSuggestions, RuleHint, ScheduleOption;
import '../features/imports/domain/bank_profile.dart';
import '../features/imports/domain/import_draft.dart';
import '../features/imports/domain/import_gate.dart';
import '../features/imports/domain/reconciliation.dart';
import '../features/imports/domain/statement_models.dart';
import '../features/imports/services/intake_result.dart';
import '../features/personal/domain/models.dart';
import '../features/recurring/domain/schedule_effect.dart';
import 'app_services.dart';
import 'import_review_pdf_section.dart';
import 'ledger_forms.dart';
import 'pdf_layout_screen.dart';

part 'import_review_row.dart';
part 'import_review_rule_caption.dart';
part 'import_review_schedule_caption.dart';

class ImportReviewScreen extends ConsumerStatefulWidget {
  const ImportReviewScreen({
    super.key,
    required this.batchId,
    this.passwordProfileId,
    this.passwordUpdate = false,
    this.stagedProfile,
  });
  final String batchId;
  final String? passwordProfileId;
  final bool passwordUpdate;
  final BankProfile? stagedProfile;
  @override
  ConsumerState<ImportReviewScreen> createState() => _ImportReviewScreenState();
}

class _ImportReviewScreenState extends ConsumerState<ImportReviewScreen> {
  bool _setOpening = false,
      _acceptIncomplete = false,
      _busy = false,
      _syncedMeta = false;
  String? _metaError;
  final _ctrls = List.generate(4, (_) => TextEditingController());

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _syncMeta(StatementMetadata m) {
    if (_syncedMeta) return;
    _syncedMeta = true;
    _ctrls[0].text = m.periodStart?.toIso() ?? '';
    _ctrls[1].text = m.periodEnd?.toIso() ?? '';
    _ctrls[2].text = m.openingBalance == null
        ? ''
        : MoneyFormat.format(m.openingBalance!, symbol: false);
    _ctrls[3].text = m.closingBalance == null
        ? ''
        : MoneyFormat.format(m.closingBalance!, symbol: false);
  }

  Future<void> _runBusy(Future<void> Function() fn, String fallback) async {
    setState(() => _busy = true);
    try {
      await fn();
    } on StateError catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (_) {
      if (mounted) showMessage(context, fallback);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyMetadata(StagedDraft draft) async {
    final t = [for (final c in _ctrls) c.text.trim()];
    final start = t[0].isEmpty ? null : LocalDate.tryParse(t[0]);
    final end = t[1].isEmpty ? null : LocalDate.tryParse(t[1]);
    final open = t[2].isEmpty ? null : MoneyFormat.tryParse(t[2]);
    final close = t[3].isEmpty ? null : MoneyFormat.tryParse(t[3]);
    final err =
        (t[0].isNotEmpty && start == null) || (t[1].isNotEmpty && end == null)
        ? 'Enter valid dates (YYYY-MM-DD).'
        : (start != null && end != null && start.isAfter(end))
        ? 'Period start must not follow end.'
        : (t[2].isNotEmpty && open == null) ||
              (t[3].isNotEmpty && close == null)
        ? 'Enter valid amounts (up to 2 decimals).'
        : null;
    if (err != null) return setState(() => _metaError = err);
    setState(() {
      _busy = true;
      _metaError = null;
    });
    try {
      await ref
          .read(importActionsProvider)
          .restageWithMetadata(
            widget.batchId,
            StatementMetadata(
              type: draft.statementType,
              periodStart: start,
              periodEnd: end,
              openingBalance: open,
              closingBalance: close,
            ),
          );
      if (mounted) {
        setState(() => _syncedMeta = false);
        showMessage(context, 'Statement details updated.');
      }
    } on StateError catch (e) {
      if (mounted) setState(() => _metaError = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _metaError = 'Could not update statement details.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useDifferentLayout(String accountId) async {
    final profile = widget.stagedProfile;
    if (profile == null) return;
    final act = ref.read(importActionsProvider);
    IntakeNeedsLayout? needsLayout;
    await _runBusy(() async {
      needsLayout = await act.useDifferentLayout(
        widget.batchId,
        accountId: accountId,
      );
    }, 'Pick the file again.');
    if (needsLayout == null || !mounted) return;
    final newBatchId = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => PdfLayoutScreen(
          accountId: accountId,
          result: needsLayout!,
          startFrom: profile,
        ),
      ),
    );
    if (!mounted) return;
    if (newBatchId == null) {
      await act.cancelIntake();
      if (mounted) Navigator.pop(context, true);
    } else {
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<bool>(
          builder: (_) => ImportReviewScreen(batchId: newBatchId),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final draftAsync = ref.watch(importDraftProvider(widget.batchId));
    final sugAsync = ref.watch(importSuggestionsProvider(widget.batchId));
    final snapAsync = ref.watch(snapshotProvider);
    final evalAsync = ref.watch(
      importEvaluationProvider((
        batchId: widget.batchId,
        setOpeningFromStatement: _setOpening,
        acceptIncomplete: _acceptIncomplete,
      )),
    );
    final draft = draftAsync.value,
        sug = sugAsync.value,
        snap = snapAsync.value,
        out = evalAsync.value;
    final hasError =
        draftAsync.hasError ||
        sugAsync.hasError ||
        snapAsync.hasError ||
        evalAsync.hasError;

    Widget body;
    Widget? bottomBar;
    if (hasError) {
      body = const Center(child: Text('Could not evaluate staged import.'));
    } else if (draft == null || sug == null || snap == null || out == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      _syncMeta(draft.metadata);
      final staged = draft.status == 'staged',
          hasEntries = snap.entries.any((e) => e.accountId == draft.accountId);
      final offerOpen =
          staged &&
          !hasEntries &&
          draft.metadata.openingBalance != null &&
          draft.metadata.periodStart != null;
      final blockedAlways = out.issues.any(
        (i) =>
            i.blocking &&
            const {
              'already_imported',
              'before_account_opening',
              'tieout_overflow',
            }.contains(i.code),
      );
      final showInc =
          staged &&
          (out.label == 'acceptedIncomplete' ||
              (!out.canCommit &&
                  out.gate1.status != ReconciliationStatus.mismatch &&
                  !blockedAlways));
      body = AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _metaCard(draft, staged),
            if (draft.cardDue != null ||
                widget.passwordProfileId != null ||
                (staged && widget.stagedProfile != null)) ...[
              const SizedBox(height: 12),
              ImportReviewPdfSection(
                cardDue: draft.cardDue,
                passwordProfileId: widget.passwordProfileId,
                passwordUpdate: widget.passwordUpdate,
                onUseDifferentLayout: staged && widget.stagedProfile != null
                    ? () => _useDifferentLayout(draft.accountId)
                    : null,
              ),
            ],
            const SizedBox(height: 12),
            _gateCard(out, sug.warnings, offerOpen, showInc),
            const SizedBox(height: 12),
            Text(
              'Rows (${draft.rows.length})',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            for (final r in draft.rows)
              _rowCard(r, draft.decisions[r.ordinal]!, staged, sug, snap),
          ],
        ),
      );
      if (staged) bottomBar = _bottomActions(draft, out);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Review import')),
      body: body,
      bottomNavigationBar: bottomBar,
    );
  }

  Widget _chk(String title, bool val, ValueChanged<bool> fn) =>
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        value: val,
        onChanged: (v) => fn(v ?? false),
      );

  Widget _metaCard(StagedDraft d, bool staged) => Card(
    child: ExpansionTile(
      title: Text(d.sourceName.isEmpty ? 'Statement details' : d.sourceName),
      subtitle: Text(
        '${d.statementType.name} · ${d.metadata.periodStart?.toIso() ?? '?'} to ${d.metadata.periodEnd?.toIso() ?? '?'}',
      ),
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              for (final (i, lbl) in [
                (0, 'Period start (YYYY-MM-DD)'),
                (1, 'Period end (YYYY-MM-DD)'),
                (2, 'Opening balance (INR)'),
                (3, 'Closing balance (INR)'),
              ])
                TextField(
                  controller: _ctrls[i],
                  enabled: staged,
                  decoration: InputDecoration(labelText: lbl),
                ),
              if (_metaError != null) Text(_metaError!),
              if (staged)
                OutlinedButton(
                  onPressed: () => _applyMetadata(d),
                  child: const Text('Apply details'),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _gateCard(
    GateOutcome out,
    List<String> warns,
    bool offerOpen,
    bool showInc,
  ) => _card([
    Text(
      'Gate: ${out.gate1.status.name} · ${out.label ?? 'blocked'}',
      style: Theme.of(context).textTheme.titleMedium,
    ),
    if (out.continuityDifference != null)
      Text(
        'Continuity difference: ${MoneyFormat.format(out.continuityDifference!)}',
      ),
    if (out.closingDifference != null)
      Text('Closing difference: ${MoneyFormat.format(out.closingDifference!)}'),
    for (final w in warns) Text('Warning: $w'),
    for (final i in [...out.gate1.issues, ...out.issues])
      Text(
        '${i.rowOrdinal == null ? '' : 'Row ${i.rowOrdinal! + 1} · '}[${i.code}] ${i.message}',
      ),
    if (offerOpen)
      _chk(
        'Set the account opening from this statement',
        _setOpening,
        (v) => setState(() => _setOpening = v),
      ),
    if (showInc)
      _chk(
        'Accept as incomplete',
        _acceptIncomplete,
        (v) => setState(() => _acceptIncomplete = v),
      ),
  ]);

  Widget _bottomActions(StagedDraft draft, GateOutcome out) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _busy
                  ? null
                  : () async {
                      if (!await confirmAction(
                        context,
                        'Discard this staged import draft?',
                      )) {
                        return;
                      }
                      await _runBusy(() async {
                        await ref
                            .read(importActionsProvider)
                            .discard(
                              widget.batchId,
                              accountId: draft.accountId,
                            );
                        if (mounted) Navigator.pop(context, true);
                      }, 'Could not discard draft.');
                    },
              child: const Text('Discard'),
            ),
          ),
          Expanded(
            child: FilledButton(
              onPressed: (!_busy && out.canCommit)
                  ? () => _runBusy(() async {
                      await ref
                          .read(importActionsProvider)
                          .commit(
                            widget.batchId,
                            accountId: draft.accountId,
                            setOpeningFromStatement: _setOpening,
                            acceptIncomplete: _acceptIncomplete,
                          );
                      if (mounted) Navigator.pop(context, true);
                    }, 'Could not commit import.')
                  : null,
              child: const Text('Commit'),
            ),
          ),
        ],
      ),
    ),
  );
}
