import 'package:flutter/material.dart';

import '../../features/reports/data/export_writers.dart';
import 'report_export.dart';

/// Asks which report and format to export; null when cancelled.
Future<ExportChoice?> showExportReportDialog(BuildContext context) =>
    showDialog<ExportChoice>(
      context: context,
      builder: (_) => const _ExportDialog(),
    );

class _ExportDialog extends StatefulWidget {
  const _ExportDialog();

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  ExportReport _report = ExportReport.incomeExpenditure;
  ExportFormat _format = ExportFormat.csv;

  @override
  Widget build(BuildContext context) {
    final labelStyle = Theme.of(context).textTheme.titleSmall;
    return AlertDialog(
      title: const Text('Export report'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_open),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'This file is not encrypted. Anyone who can open it can '
                    'read these figures. Share it only with apps and people '
                    'you trust.',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Report', style: labelStyle),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final r in ExportReport.values)
                  ChoiceChip(
                    label: Text(r.label),
                    selected: r == _report,
                    onSelected: (_) => setState(() => _report = r),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Format', style: labelStyle),
            const SizedBox(height: 8),
            SegmentedButton<ExportFormat>(
              segments: const [
                ButtonSegment(value: ExportFormat.csv, label: Text('CSV')),
                ButtonSegment(value: ExportFormat.xlsx, label: Text('XLSX')),
              ],
              selected: {_format},
              onSelectionChanged: (s) => setState(() => _format = s.first),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, (report: _report, format: _format)),
          child: const Text('Export'),
        ),
      ],
    );
  }
}
