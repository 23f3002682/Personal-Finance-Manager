import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../phase_d/phase_d_common.dart';
import 'holdings_tab.dart';
import 'investments_providers.dart';
import 'links_tab.dart';
import 'prices_tab.dart';

/// "Investments": the Phase E debug UI (design §13 card 14).
class InvestmentsScreen extends ConsumerWidget {
  const InvestmentsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => DefaultTabController(
    length: 3,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Investments'),
        bottom: const TabBar(
          tabs: [
            Tab(text: 'Holdings'),
            Tab(text: 'Prices'),
            Tab(text: 'Links'),
          ],
        ),
      ),
      body: asyncView(
        ref.watch(investmentServicesProvider),
        (_) => const TabBarView(
          children: [HoldingsTab(), PricesTab(), LinksTab()],
        ),
      ),
    ),
  );
}
