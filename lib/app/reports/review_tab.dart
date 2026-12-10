import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../features/reports/domain/insights.dart';
import '../../features/reports/domain/period.dart';
import '../phase_d/phase_d_common.dart';
import 'ai_review_section.dart';
import 'insight_wording.dart';
import 'monthly_review_providers.dart';
import 'report_widgets.dart';
import 'reports_providers.dart';

/// Which month the Review tab shows, or why it shows none.
sealed class ReviewTarget {
  const ReviewTarget();
}

/// The review of [month]; [note] explains a step back to the previous month.
final class ReviewOf extends ReviewTarget {
  const ReviewOf(this.month, {this.note});

  final YearMonth month;
  final String? note;
}

/// No review for the selected period.
final class ReviewUnavailable extends ReviewTarget {
  const ReviewUnavailable(this.message);

  final String message;
}

/// The month to review for [period] on [today]; only finished months have
/// insights, so the current month falls back to the previous one.
ReviewTarget reviewTarget(ReportPeriod period, LocalDate today) {
  if (period.kind != ReportPeriodKind.month) {
    return const ReviewUnavailable(
      'The review covers one month. Choose Month in the period bar.',
    );
  }
  final m = period.from.yearMonth;
  // Insights need year 2 or later, so the earliest months have no review.
  const tooEarly = ReviewUnavailable(
    'No earlier finished month is available to review.',
  );
  if (!m.lastDay.isAfter(today)) return m.year < 2 ? tooEarly : ReviewOf(m);
  if (m.contains(today)) {
    if (m.year < 2 || (m.year == 2 && m.month == 1)) return tooEarly;
    return ReviewOf(
      m.previous,
      note:
          '${m.toIso()} is not over yet, so this is the review of '
          '${m.previous.toIso()}.',
    );
  }
  return const ReviewUnavailable('This month has not happened yet.');
}

/// The insights of a finished month in plain words, then the optional AI
/// review. Reads providers only.
class ReviewTab extends ConsumerWidget {
  const ReviewTab({super.key, required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(reportSetupProvider),
    (setup) => switch (reviewTarget(period, setup.today)) {
      ReviewUnavailable(:final message) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(message, textAlign: TextAlign.center),
        ),
      ),
      ReviewOf(:final month, :final note) => _MonthReview(
        month: month,
        note: note,
      ),
    },
  );
}

class _MonthReview extends ConsumerWidget {
  const _MonthReview({required this.month, required this.note});

  final YearMonth month;
  final String? note;

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(monthlyInsightsProvider(month)),
    (insights) => asyncView(ref.watch(reportLookupsProvider), (lookups) {
      final names = lookups.categories;
      final insightList = _insightWidgets(context, insights, names);
      final ai = AiReviewSection(
        key: ValueKey(month),
        month: month,
        insights: insights,
        categoryNames: names,
      );
      return LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth >= 900) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: insightList,
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [ai],
                  ),
                ),
              ],
            );
          }
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [...insightList, const SizedBox(height: 12), ai],
          );
        },
      );
    }),
  );

  List<Widget> _insightWidgets(
    BuildContext context,
    MonthlyInsights insights,
    Map<String, String> names,
  ) {
    final clean = insights.flags.isClean;
    return [
      Text(
        'Review of ${month.toIso()}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      if (note != null) Text(note!),
      if (!clean) ReportFlagsBanner(insights.flags),
      if (insights.shown.isNotEmpty)
        ReportCard(
          child: Column(
            children: [
              for (final (i, insight) in insights.shown.indexed) ...[
                if (i > 0) const Divider(height: 1),
                _InsightTile(
                  text: insightText(insight, categoryNames: names),
                  provisional: !clean,
                ),
              ],
            ],
          ),
        ),
      if (insights.hiddenCount > 0)
        Text('${insights.hiddenCount} more not shown'),
    ];
  }
}

class _InsightTile extends StatelessWidget {
  const _InsightTile({required this.text, required this.provisional});

  final ({String title, String detail}) text;
  final bool provisional;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(text.title),
    subtitle: Text(
      provisional ? '${text.detail} · figures may change' : text.detail,
    ),
  );
}
