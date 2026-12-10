/// AI settings line: calls sent this month and the G-01 debug screen link.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ai_category_suggestions_screen.dart';
import 'ai_services.dart';

/// Shows how many AI calls were sent this month (all AI features).
class AiUsageTile extends ConsumerWidget {
  /// Creates the usage tile.
  const AiUsageTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref
        .watch(aiCallsThisMonthProvider)
        .when(
          data: (n) => '$n',
          loading: () => '…',
          error: (_, _) => 'unavailable',
        );
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text('AI calls this month: $count'),
      // Capped so the label wraps instead of filling a phone-width tile.
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 180),
        child: TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const AiCategorySuggestionsScreen(),
            ),
          ),
          child: const Text(
            'Category suggestions',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
