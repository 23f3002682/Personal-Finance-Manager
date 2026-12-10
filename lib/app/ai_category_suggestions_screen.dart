/// G-01 screen: ask Gemini for categories of one import's unknown payees.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ai/domain/ai_client.dart';
import '../features/rules/domain/category_suggestion.dart';
import '../features/rules/services/ai_category_suggestion_service.dart';
import 'ai_preview_dialog.dart';
import 'ai_services.dart';
import 'app_services.dart';
import 'phase_d/phase_d_providers.dart';

const _aiOffText = 'AI is off. Turn it on and add a key in Settings.';
const _failedText = 'Something went wrong.';

/// One batched AI category suggestion per import; the user confirms each (D-049).
class AiCategorySuggestionsScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const AiCategorySuggestionsScreen({super.key});

  @override
  ConsumerState<AiCategorySuggestionsScreen> createState() =>
      _AiCategorySuggestionsScreenState();
}

class _AiCategorySuggestionsScreenState
    extends ConsumerState<AiCategorySuggestionsScreen> {
  Future<List<SuggestionBatch>>? _batches;
  String? _batchId;
  bool _busy = false;
  // Off while the preview dialog is open: only real work shows progress.
  bool _working = false;
  String? _message;
  List<CategorySuggestion> _suggestions = const [];
  Map<String, String> _categoryNames = const {};

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Category suggestions')),
      body: ref
          .watch(aiClientProvider)
          .when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, _) => const _Padded(child: Text(_failedText)),
            data: (client) => client == null
                ? const _Padded(child: Text(_aiOffText))
                : _body(client),
          ),
    );
  }

  Widget _body(AiClient client) {
    _batches ??= ref
        .read(aiCategorySuggestionServiceProvider.future)
        .then((service) => service.recentBatches());
    return FutureBuilder<List<SuggestionBatch>>(
      future: _batches,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const _Padded(child: Text(_failedText));
        final batches = snapshot.data;
        if (batches == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (batches.isEmpty) {
          return const _Padded(child: Text('No committed imports.'));
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            DropdownButton<String>(
              value: _batchId,
              isExpanded: true,
              hint: const Text('Choose an import'),
              items: [
                for (final batch in batches)
                  DropdownMenuItem<String>(
                    value: batch.id,
                    child: Text(
                      _batchLabel(batch),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (id) => setState(() {
                      _batchId = id;
                      _message = null;
                      _suggestions = const [];
                    }),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(
                onPressed: _busy || _batchId == null
                    ? null
                    : () => _suggest(_batchId!, client),
                child: const Text('Suggest categories'),
              ),
            ),
            if (_working) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (_message != null) ...[
              const SizedBox(height: 12),
              Text(_message!),
            ],
            for (final suggestion in _suggestions)
              _SuggestionRow(
                key: ValueKey(suggestion),
                payeeKey: suggestion.payeeKey,
                categoryName:
                    _categoryNames[suggestion.categoryId] ??
                    '(category removed)',
                busy: _busy,
                onAccept: () => _accept(suggestion),
                onIgnore: () => setState(
                  () => _suggestions = [
                    for (final s in _suggestions)
                      if (s != suggestion) s,
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _suggest(String batchId, AiClient client) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _working = true;
      _message = null;
      _suggestions = const [];
    });
    try {
      final service = await ref.read(
        aiCategorySuggestionServiceProvider.future,
      );
      final request = await service.prepare(batchId);
      if (!mounted) return;
      if (request == null) {
        setState(
          () => _message = 'No business-like unknown payees in this import.',
        );
        return;
      }
      setState(() => _working = false);
      final send = await showAiPreviewDialog(
        context,
        systemInstruction: request.prompt.systemInstruction,
        payload: request.payload,
        notice:
            'Only these masked names and your category names are sent. '
            '${request.skippedPayees} payees are not sent.',
      );
      if (!send || !mounted) return;
      setState(() => _working = true);
      final CategorySuggestionResult result;
      try {
        result = await service.send(request, client);
      } finally {
        container.invalidate(aiCallsThisMonthProvider);
      }
      if (!mounted) return;
      switch (result) {
        case CategorySuggestionsRejected():
          if (mounted) {
            setState(() => _message = 'The AI answer was not usable.');
          }
        case CategorySuggestionsAccepted(:final suggestions):
          if (suggestions.isEmpty) {
            if (mounted) setState(() => _message = 'No suggestions.');
            return;
          }
          final names = await service.expenseCategoryNames();
          if (!mounted) return;
          setState(() {
            _categoryNames = names;
            _suggestions = suggestions;
          });
      }
    } on AiException catch (e) {
      if (mounted) {
        setState(() => _message = 'AI request failed (${e.code.name}).');
      }
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _working = false;
        });
      }
    }
  }

  Future<void> _accept(CategorySuggestion suggestion) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _working = true;
    });
    try {
      final service = await ref.read(
        aiCategorySuggestionServiceProvider.future,
      );
      final changed = await service.accept(suggestion);
      // The rule and its re-categorised entries show on other screens (CD-4).
      container
        ..invalidate(snapshotProvider)
        ..invalidate(phaseDRulesProvider)
        ..invalidate(phaseDUnknownPayeesProvider);
      if (!mounted) return;
      setState(
        () => _suggestions = [
          for (final s in _suggestions)
            if (s != suggestion) s,
        ],
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$changed entries changed')));
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _working = false;
        });
      }
    }
  }

  /// Fixed text only: a service `StateError`/`ArgumentError` message, else a
  /// generic line (never the exception itself).
  void _showError(Object error) {
    if (!mounted) return;
    final text = switch (error) {
      StateError(:final message) => message,
      ArgumentError(:final message) when message is String => message,
      _ => _failedText,
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}

String _batchLabel(SuggestionBatch batch) {
  final start = batch.periodStart;
  final end = batch.periodEnd;
  if (start == null || end == null) {
    final committed = batch.committedAt.length > 10
        ? batch.committedAt.substring(0, 10)
        : batch.committedAt;
    return '${batch.accountName} · committed $committed';
  }
  return '${batch.accountName} · $start–$end';
}

class _Padded extends StatelessWidget {
  const _Padded({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.all(16), child: child);
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({
    super.key,
    required this.payeeKey,
    required this.categoryName,
    required this.busy,
    required this.onAccept,
    required this.onIgnore,
  });

  final String payeeKey;
  final String categoryName;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onIgnore;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(payeeKey, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(categoryName),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: busy ? null : onAccept,
                  child: const Text('Accept'),
                ),
                TextButton(
                  onPressed: busy ? null : onIgnore,
                  child: const Text('Ignore'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
