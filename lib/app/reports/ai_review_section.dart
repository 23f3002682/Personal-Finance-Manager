import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../features/ai/domain/ai_client.dart';
import '../../features/reports/domain/insights.dart';
import '../../features/reports/services/ai_monthly_review_service.dart';
import '../ai_preview_dialog.dart';
import '../ai_services.dart';
import '../investments/investment_labels.dart';
import 'insight_wording.dart';
import 'monthly_review_providers.dart';
import 'reports_providers.dart';

/// The optional Gemini review under the insights. Only the preview dialog's
/// Send button ever starts a network call.
class AiReviewSection extends ConsumerStatefulWidget {
  const AiReviewSection({
    super.key,
    required this.month,
    required this.insights,
    required this.categoryNames,
  });

  final YearMonth month;
  final MonthlyInsights insights;
  final Map<String, String> categoryNames;

  @override
  ConsumerState<AiReviewSection> createState() => _AiReviewSectionState();
}

class _AiReviewSectionState extends ConsumerState<AiReviewSection> {
  bool _busy = false;
  bool _sending = false;

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(aiClientProvider);
    if (client.isLoading && !client.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    if (client.hasError) return const Text('Could not check AI settings.');
    if (client.value == null) {
      return const Text(
        'AI review is off. Turn on AI and add a key in Settings to have '
        'Gemini write a short review of these insights.',
      );
    }
    final storedAsync = ref.watch(storedMonthlyReviewProvider(widget.month));
    final serviceAsync = ref.watch(aiMonthlyReviewServiceProvider);
    if ((storedAsync.isLoading && !storedAsync.hasValue) ||
        (serviceAsync.isLoading && !serviceAsync.hasValue)) {
      return const Center(child: CircularProgressIndicator());
    }
    if (serviceAsync.hasError) {
      return const Text('Could not prepare AI review.');
    }
    final review = storedAsync.hasError ? null : storedAsync.value;
    final request = serviceAsync.value?.prepare(
      widget.insights,
      categoryNames: widget.categoryNames,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (storedAsync.hasError)
          const Text('Could not read the saved AI review.'),
        if (review != null)
          _StoredReview(
            review: review,
            changed: request != null && !review.isCurrentFor(request),
          ),
        if (request != null) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                icon: const Icon(Icons.auto_awesome),
                label: Text(
                  review == null ? 'Write a review with Gemini' : 'Write again',
                ),
                onPressed: _busy ? null : () => _write(client.value!),
              ),
              if (_sending)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _write(AiClient client) async {
    if (_busy) return;
    // The container outlives this widget, so the invalidations below still
    // work if the user changes month or leaves the tab during the call.
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _busy = true);
    var attempted = false;
    try {
      final service = await ref.read(aiMonthlyReviewServiceProvider.future);
      final request = service.prepare(
        widget.insights,
        categoryNames: widget.categoryNames,
      );
      if (request == null || !mounted) return;
      final send = await showAiPreviewDialog(
        context,
        systemInstruction: request.prompt.systemInstruction,
        payload: request.payload,
        notice:
            'Only insight types, percentages, counts and yes/no flags are '
            'sent. No amounts, names, dates or transactions leave this '
            'device.',
      );
      if (!send || !mounted) return;
      setState(() => _sending = true);
      final settings = (await container.read(reportServicesProvider.future))
          .settings;
      if (!mounted) return;
      attempted = true;
      await service.send(request, client, model: await settings.aiModel());
      container.invalidate(storedMonthlyReviewProvider(request.month));
    } on AiException catch (e) {
      _snack(aiReviewErrorText(e.code));
    } catch (_) {
      _snack('Could not write the review.');
    } finally {
      if (attempted) container.invalidate(aiCallsThisMonthProvider);
      if (mounted) {
        setState(() {
          _busy = false;
          _sending = false;
        });
      }
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}

class _StoredReview extends StatelessWidget {
  const _StoredReview({required this.review, required this.changed});

  final MonthlyReview review;
  final bool changed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text("Gemini's review", style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(review.summary),
        for (final line in review.lines)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(line.text),
          ),
        const SizedBox(height: 8),
        Text(
          'Written by Gemini (${review.model}) on '
          '${formatUtc(review.createdAt)}. The figures are calculated by the '
          'app.',
          style: theme.textTheme.bodySmall,
        ),
        if (changed)
          const Text('Your data changed after this review was written.'),
      ],
    );
  }
}
