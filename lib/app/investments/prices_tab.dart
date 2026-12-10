import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/investments/domain/price_refresh_records.dart';
import '../../features/investments/services/price_refresh_service.dart';
import '../phase_d/phase_d_common.dart';
import '../reports/reports_providers.dart';
import 'investment_labels.dart';
import 'investments_providers.dart';

/// Prices: refresh buttons, each feed's last attempt and success, the last
/// run's result codes and flagged moves.
class PricesTab extends ConsumerStatefulWidget {
  const PricesTab({super.key});

  @override
  ConsumerState<PricesTab> createState() => _PricesTabState();
}

class _PricesTabState extends ConsumerState<PricesTab> {
  bool _running = false;

  /// Result of the last run in this screen; not stored.
  PriceRefreshReport? _report;

  /// Names of instruments by id, read when a run ends (for the moves).
  Map<String, String> _names = const {};

  Future<void> _refresh({required bool force}) async {
    // The tab may be disposed (the user opened Holdings) while a run is in
    // progress; the container outlives it, so the invalidation always happens.
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _running = true);
    PriceRefreshReport? report;
    Map<String, String>? names;
    try {
      final services = await container.read(investmentServicesProvider.future);
      if (!mounted) return;
      report = await investmentGuarded(
        context,
        () => services.refresh.refresh(force: force),
      );
    } finally {
      container
        ..invalidate(investmentPortfolioProvider)
        ..invalidate(investmentPriceStatusProvider)
        ..invalidate(investmentLookupsProvider)
        ..invalidate(reportServicesProvider);
    }
    try {
      final lookups = await container.read(investmentLookupsProvider.future);
      names = {for (final i in lookups.instruments) i.id: i.name};
    } catch (_) {
      // Moves then show instrument ids; the run itself already succeeded.
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _report = report ?? _report;
          _names = names ?? _names;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => asyncView(
    ref.watch(investmentPriceStatusProvider),
    (statuses) => ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: _running ? null : () => _refresh(force: false),
              child: const Text('Refresh prices'),
            ),
            OutlinedButton(
              onPressed: _running ? null : () => _refresh(force: true),
              child: const Text('Force refresh'),
            ),
          ],
        ),
        if (_running) ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
        ],
        for (final status in statuses) ..._feedSection(status),
        ..._lastRun(),
      ],
    ),
  );

  List<Widget> _feedSection(FeedStatus status) {
    final attempt = status.attempt;
    final success = status.success;
    return [
      SectionTitle(feedLabel(status.feedId)),
      Text(attempt == null ? 'Never refreshed' : _attemptLine(attempt)),
      Text(
        success == null
            ? 'No successful refresh yet'
            : 'Last success ${formatUtc(success.atUtc)} · '
                  'prices dated ${success.fileDate}',
      ),
      if (attempt != null && attempt.result != 'ok')
        Text(
          'Prices not refreshed (${attempt.result}). '
          'Values use stored prices.',
        ),
    ];
  }

  String _attemptLine(FeedAttempt a) =>
      'Last attempt ${formatUtc(a.atUtc)} · ${a.result}'
      '${a.problem == null ? '' : ' (${a.problem})'}'
      '${a.fileDate == null ? '' : ' · prices dated ${a.fileDate}'}'
      ' · ${a.rowsWritten} rows';

  List<Widget> _lastRun() {
    final report = _report;
    if (report == null) return const [];
    return [
      const SectionTitle('Last run'),
      for (final f in report.feeds) Text(_resultLine(f)),
      if (report.moves.isNotEmpty) ...[
        const SectionTitle('Flagged moves'),
        for (final m in report.moves)
          Text(
            '${_names[m.instrumentId] ?? m.instrumentId}: '
            '${priceText(m.from)} on ${m.fromDate} → '
            '${priceText(m.to)} on ${m.toDate}',
          ),
        const Text(
          'Moves above 20% are stored; check for a dividend, split or '
          'bad data.',
        ),
      ],
    ];
  }

  String _resultLine(FeedRefreshResult f) {
    final head = '${f.feedId}: ${f.outcome.name}';
    final conflicts = f.conflictIds.isEmpty
        ? ''
        : ' · ${f.conflictIds.length} conflicts';
    if (f.outcome == FeedRefreshOutcome.failed) {
      return '$head · ${f.error?.name}'
          '${f.problem == null ? '' : ' (${f.problem!.name})'}$conflicts';
    }
    return '$head · ${f.rowsWritten} rows · ${f.backfillDates} back-fill '
        'dates · ${f.codesFilled} codes filled$conflicts';
  }
}
