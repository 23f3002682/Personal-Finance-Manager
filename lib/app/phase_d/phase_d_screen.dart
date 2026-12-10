import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/rules/services/learning_service.dart';
import 'expected_tab.dart';
import 'income_tab.dart';
import 'phase_d_common.dart';
import 'phase_d_providers.dart';
import 'rules_tab.dart';
import 'schedules_tab.dart';
import 'suggestions_tab.dart';

/// "Rules & recurring": the Phase D debug UI (design §11 card 11).
class PhaseDScreen extends ConsumerStatefulWidget {
  const PhaseDScreen({super.key});

  @override
  ConsumerState<PhaseDScreen> createState() => _PhaseDScreenState();
}

class _PhaseDScreenState extends ConsumerState<PhaseDScreen> {
  /// One per open screen, so "No" to a learning question lasts as long as it.
  LearningService? _learning;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 5,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Rules & recurring'),
        bottom: const TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: [
            Tab(text: 'Rules'),
            Tab(text: 'Income'),
            Tab(text: 'Schedules'),
            Tab(text: 'Expected'),
            Tab(text: 'Suggestions'),
          ],
        ),
      ),
      body: asyncView(ref.watch(phaseDServicesProvider), (services) {
        final learning = _learning ??= services.newLearning();
        return TabBarView(
          children: [
            const RulesTab(),
            const IncomeTab(),
            const SchedulesTab(),
            const ExpectedTab(),
            SuggestionsTab(learning: learning),
          ],
        );
      }),
    ),
  );
}
