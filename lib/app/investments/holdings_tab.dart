import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money_format.dart';
import '../../features/investments/services/valuation_service.dart';
import '../phase_d/phase_d_common.dart';
import '../reports/reports_providers.dart';
import 'holding_detail_screen.dart';
import 'holding_form_dialog.dart';
import 'instrument_form_dialog.dart';
import 'investment_labels.dart';
import 'investments_providers.dart';

/// Holdings: the portfolio total, totals by category, and one row per holding.
class HoldingsTab extends ConsumerWidget {
  const HoldingsTab({super.key});

  Future<void> _addInstrument(BuildContext context, WidgetRef ref) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await container.read(investmentServicesProvider.future);
    final lookups = await container.read(investmentLookupsProvider.future);
    if (!context.mounted) return;
    final input = await askInstrument(
      context,
      categories: [
        for (final c in lookups.categories)
          if (!c.archived) c,
      ],
    );
    if (input == null || !context.mounted) return;
    final saved = await investmentGuardedRun(
      context,
      () => services.investments.createInstrument(
        categoryId: input.categoryId,
        name: input.name,
        isin: input.isin,
        amfiCode: input.amfiCode,
        symbol: input.symbol,
        valuationMethod: input.method,
      ),
    );
    if (saved) container.invalidate(investmentLookupsProvider);
  }

  Future<void> _addHolding(BuildContext context, WidgetRef ref) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await container.read(investmentServicesProvider.future);
    final lookups = await container.read(investmentLookupsProvider.future);
    if (!context.mounted) return;
    final input = await askHolding(
      context,
      instruments: [
        for (final i in lookups.instruments)
          if (!i.archived) i,
      ],
      today: services.clock.today(),
    );
    if (input == null || !context.mounted) return;
    final saved = await investmentGuardedRun(
      context,
      () => services.investments.createHolding(
        instrumentId: input.instrumentId,
        accountRef: input.accountRef,
        openedOn: input.openedOn,
        rateBp: input.rateBp,
        compounding: input.compounding,
        payout: input.payout,
        maturityDate: input.maturityDate,
      ),
    );
    if (saved) {
      container
        ..invalidate(investmentLookupsProvider)
        ..invalidate(investmentPortfolioProvider)
        ..invalidate(reportServicesProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => asyncView(
    ref.watch(investmentPortfolioProvider),
    (view) => ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: () => _addInstrument(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Add instrument'),
            ),
            FilledButton.icon(
              onPressed: () => _addHolding(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Add holding'),
            ),
          ],
        ),
        ..._summary(context, view),
        const SectionTitle('Holdings'),
        if (view.valuation.holdings.isEmpty) const Text('No holdings yet.'),
        for (final item in view.valuation.holdings) _HoldingTile(item, view),
      ],
    ),
  );

  List<Widget> _summary(BuildContext context, PortfolioView view) {
    final total = view.valuation.total;
    final known = MoneyFormat.format(total.knownTotal);
    final theme = Theme.of(context);
    const mint = Color(0xFFCDEBE4);
    final soft = theme.textTheme.bodyMedium?.copyWith(color: mint);
    return [
      const SizedBox(height: 16),
      Card(
        clipBehavior: Clip.antiAlias,
        color: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF19524A), Color(0xFF246B61)],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Portfolio on ${view.today}',
                style: theme.textTheme.titleMedium?.copyWith(color: mint),
              ),
              const SizedBox(height: 4),
              Text(
                total.unknownCount == 0
                    ? 'Total $known'
                    : 'Known total $known · ${total.unknownCount} with unknown value',
                style: theme.textTheme.titleLarge?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (total.hasStale) Text('Includes stale values', style: soft),
              if (total.hasEstimate) Text('Includes estimates', style: soft),
              for (final line in categoryLines(view)) Text(line, style: soft),
            ],
          ),
        ),
      ),
    ];
  }
}

/// One line per category that has a holding, ordered by name then id.
List<String> categoryLines(PortfolioView view) {
  final total = view.valuation.total;
  final ids = {...total.byCategory.keys, ...total.categoriesWithUnknown};
  // A category whose every holding is unknown has no known amount to show.
  final hasKnown = {
    for (final h in view.valuation.holdings)
      if (h.value.value != null) h.instrument.categoryId,
  };
  String nameOf(String id) => view.categories[id]?.name ?? id;
  final ordered = ids.toList()
    ..sort((a, b) {
      final byName = nameOf(a).toLowerCase().compareTo(nameOf(b).toLowerCase());
      return byName != 0 ? byName : a.compareTo(b);
    });
  return [
    for (final id in ordered)
      if (!hasKnown.contains(id))
        '${nameOf(id)}: unknown'
      else
        '${nameOf(id)}: ${MoneyFormat.format(total.byCategory[id]!)}'
            '${total.categoriesWithUnknown.contains(id) ? ' + unknown' : ''}',
  ];
}

class _HoldingTile extends StatelessWidget {
  const _HoldingTile(this.item, this.view);
  final HoldingValuation item;
  final PortfolioView view;

  @override
  Widget build(BuildContext context) {
    final holding = item.holding;
    final categoryId = item.instrument.categoryId;
    final category = view.categories[categoryId]?.name ?? categoryId;
    final ref = holding.maskedAccountRef;
    final badges = valueBadges(item.value);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        onTap: () => Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => HoldingDetailScreen(holdingId: holding.id),
          ),
        ),
        title: Text(item.instrument.name),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ref.isEmpty ? category : '$category · $ref'),
            Text(valueLine(item.value)),
            if (holding.closedOn != null) Text('Closed ${holding.closedOn}'),
            if (badges.isNotEmpty)
              Wrap(
                spacing: 4,
                children: [for (final b in badges) Chip(label: Text(b))],
              ),
          ],
        ),
      ),
    );
  }
}
