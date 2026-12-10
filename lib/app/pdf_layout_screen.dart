import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/imports/domain/bank_profile.dart';
import '../features/imports/services/intake_result.dart';
import '../features/personal/domain/models.dart';
import 'app_services.dart';
import 'pdf_layout_ai_section.dart';
import 'pdf_layout_column_editor.dart';
import 'pdf_layout_options_section.dart';
import 'pdf_layout_page_picker.dart';

part 'pdf_layout_validation.dart';

/// Configures or selects a [PdfLayout] for an [IntakeNeedsLayout] PDF.
class PdfLayoutScreen extends ConsumerStatefulWidget {
  const PdfLayoutScreen({
    super.key,
    required this.accountId,
    required this.result,
    this.startFrom,
  });

  final String accountId;
  final IntakeNeedsLayout result;
  final BankProfile? startFrom;

  @override
  ConsumerState<PdfLayoutScreen> createState() => _PdfLayoutScreenState();
}

class _PdfLayoutScreenState extends ConsumerState<PdfLayoutScreen> {
  late int _pageNumber;
  int? _headerLineIndex;
  final List<PdfColumnDraft> _colRows = [];
  final _options = PdfLayoutOptionsDraft();
  final _profileNameCtrl = TextEditingController();
  bool _rememberPassword = false;
  bool _statementTypeInitialized = false;

  List<LayoutColumn> _previewColumns = const [];
  List<List<String>>? _previewRows;
  String? _previewMessage;
  String? _error;
  String? _aiMessage;
  bool _busy = false;
  int _previewSeq = 0;

  @override
  void initState() {
    super.initState();
    _pageNumber = widget.result.initialPageNumber;
    final startFrom = widget.startFrom;
    if (startFrom != null && startFrom.pdfLayout != null) {
      _statementTypeInitialized = true;
      final (:pageNumber, :headerLineIndex) = _prefillFromProfile(
        startFrom,
        _colRows,
        _options,
        widget.result.pages,
        widget.result.initialPageNumber,
      );
      _pageNumber = pageNumber;
      _headerLineIndex = headerLineIndex;
      if (_headerLineIndex != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _refreshPreview();
        });
      }
    }
  }

  IntakePdfPage get _currentPage =>
      widget.result.pages.firstWhere((p) => p.pageNumber == _pageNumber);

  /// Header and preview belong to one page; drafts and options are kept.
  void _switchPage(int pageNumber) {
    if (_busy || pageNumber == _pageNumber) return;
    _previewSeq++;
    setState(() {
      _pageNumber = pageNumber;
      _headerLineIndex = null;
      _previewRows = null;
      _previewMessage = null;
      _previewColumns = const [];
    });
  }

  void _applyDefaultStatementType(OverviewSnapshot snap) {
    _statementTypeInitialized = true;
    final acct = snap.accounts
        .where((a) => a.id == widget.accountId)
        .firstOrNull;
    if (acct != null) {
      _options.statementType = acct.type == AccountType.creditCard
          ? StatementType.creditCard
          : StatementType.bank;
    }
  }

  @override
  void dispose() {
    for (final col in _colRows) {
      col.dispose();
    }
    _options.dispose();
    _profileNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _runBusy(
    Future<void> Function() fn, {
    String fallback = 'Could not stage PDF.',
  }) async {
    setState(() {
      _busy = true;
      _error = _aiMessage = null;
    });
    try {
      await fn();
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on ArgumentError catch (e) {
      if (mounted) setState(() => _error = e.message?.toString() ?? fallback);
    } catch (_) {
      if (mounted) setState(() => _error = fallback);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useProfile(String profileId) => _runBusy(() async {
    final batchId = await ref
        .read(importActionsProvider)
        .stageWithProfile(
          accountId: widget.accountId,
          profileId: profileId,
          rememberPassword: _rememberPassword,
        );
    if (mounted) Navigator.pop(context, batchId);
  });

  Future<void> _selectHeaderLine(int index) async {
    var proposedOk = false;
    await _runBusy(() async {
      final proposed = await ref
          .read(importActionsProvider)
          .proposeColumnsFor(index, pageNumber: _pageNumber);
      if (!mounted) return;
      for (final old in _colRows) {
        old.dispose();
      }
      _colRows
        ..clear()
        ..addAll([for (final col in proposed) PdfColumnDraft.fromColumn(col)]);
      _headerLineIndex = index;
      proposedOk = true;
    }, fallback: 'Could not propose columns for that line.');
    if (proposedOk && mounted) await _refreshPreview();
  }

  Future<void> _askGemini() async {
    var applied = false;
    await _runBusy(() async {
      final outcome = await askGeminiForLayout(
        context,
        ref,
        widget.accountId,
        pageNumber: _pageNumber,
      );
      if (!mounted) return;
      _aiMessage = outcome.message;
      if (outcome.accepted case final accepted?) {
        _statementTypeInitialized = true;
        _pageNumber = accepted.headerPageNumber;
        _headerLineIndex = applyAiLayoutToDrafts(accepted, _colRows, _options);
        applied = true;
      }
    }, fallback: aiLayoutFailedMessage());
    if (applied && mounted) await _refreshPreview();
  }

  Future<void> _askGeminiRows() => _runBusy(() async {
    final outcome = await askGeminiForRows(
      context,
      ref,
      widget.accountId,
      statementType: _options.statementType,
      dateOrder: _options.dateOrder,
    );
    if (!mounted) return;
    _aiMessage = outcome.message;
    if (outcome.batchId case final batchId?) Navigator.pop(context, batchId);
  }, fallback: aiLayoutFailedMessage());

  Future<void> _refreshPreview() async {
    final headerIdx = _headerLineIndex;
    if (headerIdx == null) return;
    final cols = _tryBuildColumns(_colRows);
    if (cols == null || _hasColumnOverlap(cols)) {
      _previewSeq++;
      setState(() {
        _previewColumns = const [];
        _previewRows = null;
        _previewMessage = 'Fix the columns to see the preview.';
      });
      return;
    }
    if (cols.isEmpty) {
      _previewSeq++;
      setState(() {
        _previewColumns = const [];
        _previewRows = null;
        _previewMessage = 'Add a column to see the preview.';
      });
      return;
    }
    final seq = ++_previewSeq;
    try {
      final rows = await ref
          .read(importActionsProvider)
          .previewCellsFor(
            headerLineIndex: headerIdx,
            columns: cols,
            pageNumber: _pageNumber,
          );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _previewColumns = cols;
        _previewRows = rows;
        _previewMessage = rows.isEmpty
            ? 'No data lines after the selected heading.'
            : null;
      });
    } on StateError catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _previewColumns = const [];
        _previewRows = null;
        _previewMessage = e.message;
      });
    }
  }

  Future<void> _submit() async {
    final headerIdx = _headerLineIndex;
    if (headerIdx == null) return;
    final (:layout, :error) = _buildValidatedLayout(_colRows, _options);
    if (layout == null) {
      setState(() => _error = error);
      return;
    }

    await _runBusy(() async {
      final name = _profileNameCtrl.text.trim();
      final batchId = await ref
          .read(importActionsProvider)
          .stageWithLayout(
            accountId: widget.accountId,
            layout: layout,
            headerLineIndex: headerIdx,
            headerPageNumber: _pageNumber,
            saveAsProfileName: name.isEmpty ? null : name,
            rememberPassword: name.isNotEmpty && _rememberPassword,
          );
      if (mounted) Navigator.pop(context, batchId);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.startFrom == null && !_statementTypeInitialized) {
      final snap = ref.watch(snapshotProvider).value;
      if (snap != null) {
        _applyDefaultStatementType(snap);
      }
    }
    final showRemember =
        widget.result.passwordWasNeeded &&
        (widget.result.candidates.isNotEmpty ||
            _profileNameCtrl.text.trim().isNotEmpty);
    return Scaffold(
      appBar: AppBar(title: const Text('Set up PDF layout')),
      body: AbsorbPointer(
        absorbing: _busy,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.result.candidates.isNotEmpty) ...[
                Text(
                  'Use a saved profile',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                for (final profile in widget.result.candidates)
                  Card(
                    child: ListTile(
                      title: Text(profile.name),
                      subtitle: Text(
                        profile.statementType == StatementType.creditCard
                            ? 'Credit card'
                            : 'Bank',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _busy ? null : () => _useProfile(profile.id),
                    ),
                  ),
                const SizedBox(height: 16),
              ],
              PdfLayoutAiSection(
                busy: _busy,
                message: _aiMessage,
                onAsk: _askGemini,
                onAskRows: _askGeminiRows,
              ),
              Text(
                'Tap the line that holds the column headings',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              PdfLayoutPagePicker(
                pages: widget.result.pages,
                pageNumber: _pageNumber,
                enabled: !_busy,
                onChanged: _switchPage,
              ),
              PdfLayoutHeaderLines(
                lines: _currentPage.lines,
                selectedIndex: _headerLineIndex,
                enabled: !_busy,
                onSelected: _selectHeaderLine,
              ),
              if (_headerLineIndex != null) ...[
                const SizedBox(height: 16),
                PdfLayoutColumnEditor(
                  columns: _colRows,
                  previewColumns: _previewColumns,
                  previewRows: _previewRows,
                  previewMessage: _previewMessage,
                  busy: _busy,
                  onAddColumn: () {
                    setState(
                      () => _colRows.add(
                        PdfColumnDraft(field: LayoutField.ignore),
                      ),
                    );
                    _refreshPreview();
                  },
                  onRemoveColumn: (index) {
                    setState(() => _colRows.removeAt(index).dispose());
                    _refreshPreview();
                  },
                  onFieldChanged: (index, field) {
                    setState(() => _colRows[index].field = field);
                    _refreshPreview();
                  },
                  onRangeChanged: _refreshPreview,
                ),
              ],
              const SizedBox(height: 16),
              PdfLayoutOptionsSection(
                options: _options,
                busy: _busy,
                onChanged: () =>
                    setState(() => _statementTypeInitialized = true),
              ),
              if (_headerLineIndex != null) ...[
                const SizedBox(height: 16),
                TextField(
                  controller: _profileNameCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Save as bank profile',
                  ),
                ),
              ],
              if (showRemember)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    "Remember this statement's password on this device",
                  ),
                  subtitle: const Text(
                    'Stored in the device\'s secure storage, not in backups.',
                  ),
                  value: _rememberPassword,
                  onChanged: (v) =>
                      setState(() => _rememberPassword = v ?? false),
                ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (_headerLineIndex != null) ...[
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: const Text('Continue'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
