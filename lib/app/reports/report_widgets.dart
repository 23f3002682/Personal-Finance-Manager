import 'package:flutter/material.dart';

import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../features/reports/domain/flags.dart';

/// The warning lines of [f], in a fixed order; empty when it is clean.
List<String> flagLines(ReportFlags f) => [
  if (f.provisional)
    'Provisional: ${f.unclassifiedCount} entries need a category.',
  if (f.incompleteStatements)
    '${f.incompleteStatementMonths} statement month(s) accepted as incomplete.',
  if (f.missingStatements)
    '${f.missingStatementMonths} statement month(s) missing.',
  if (f.unknownValues)
    'Some holding values are unknown; totals show the known part.',
  if (f.staleValues) 'Some prices are out of date.',
  if (f.estimatedValues) 'Some values are estimates.',
  if (f.inTransit) 'Some money is in transit between accounts.',
];

/// The flags of a report figure as a compact bordered notice; nothing when
/// there are none.
class ReportFlagsBanner extends StatelessWidget {
  const ReportFlagsBanner(this.flags, {super.key});

  final ReportFlags flags;

  @override
  Widget build(BuildContext context) {
    final lines = flagLines(flags);
    if (lines.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: scheme.onTertiaryContainer);
    return Card(
      color: scheme.tertiaryContainer.withValues(alpha: 0.6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.tertiary.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline,
              size: 18,
              color: scheme.onTertiaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [for (final line in lines) Text(line, style: style)],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A white bordered card with even padding: the block that groups one report
/// section so tablet layouts read as structured panels.
class ReportCard extends StatelessWidget {
  const ReportCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

/// A label on the left and a money amount on the right.
class MoneyRow extends StatelessWidget {
  const MoneyRow({
    super.key,
    required this.label,
    required this.amount,
    this.bold = false,
  });

  final String label;
  final Money amount;
  final bool bold;

  @override
  Widget build(BuildContext context) =>
      TextRow(label: label, value: MoneyFormat.format(amount), bold: bold);
}

/// A label on the left and a non-money value on the right.
class TextRow extends StatelessWidget {
  const TextRow({
    super.key,
    required this.label,
    required this.value,
    this.bold = false,
  });

  final String label;
  final String value;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    const figures = [FontFeature.tabularFigures()];
    final labelStyle = bold
        ? const TextStyle(fontWeight: FontWeight.bold)
        : null;
    final valueStyle = TextStyle(
      fontWeight: bold ? FontWeight.bold : null,
      fontFeatures: figures,
    );
    return Column(
      children: [
        // A hairline sets bold totals apart from the lines they add up.
        if (bold) const Divider(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(label, style: labelStyle)),
              const SizedBox(width: 12),
              Text(value, style: valueStyle),
            ],
          ),
        ),
      ],
    );
  }
}
