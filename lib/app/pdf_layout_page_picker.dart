/// Page picker and header-line list for the PDF layout editor (TASK-061).
library;

import 'package:flutter/material.dart';

import '../features/imports/services/intake_result.dart';

/// Previous/next page switcher; nothing at all for a single-page PDF.
class PdfLayoutPagePicker extends StatelessWidget {
  const PdfLayoutPagePicker({
    super.key,
    required this.pages,
    required this.pageNumber,
    required this.enabled,
    required this.onChanged,
  });

  final List<IntakePdfPage> pages;
  final int pageNumber;
  final bool enabled;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    if (pages.length == 1) return const SizedBox.shrink();
    final position = pages.indexWhere((p) => p.pageNumber == pageNumber);
    final hasPrev = enabled && position > 0;
    final hasNext = enabled && position >= 0 && position < pages.length - 1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                key: const Key('pdfLayoutPrevPage'),
                tooltip: 'Previous page',
                icon: const Icon(Icons.chevron_left),
                onPressed: hasPrev
                    ? () => onChanged(pages[position - 1].pageNumber)
                    : null,
              ),
              Expanded(
                child: Text(
                  'Page $pageNumber of ${pages.length}',
                  key: const Key('pdfLayoutPageLabel'),
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                key: const Key('pdfLayoutNextPage'),
                tooltip: 'Next page',
                icon: const Icon(Icons.chevron_right),
                onPressed: hasNext
                    ? () => onChanged(pages[position + 1].pageNumber)
                    : null,
              ),
            ],
          ),
          const Text(
            'Choose the page where the transaction table starts, then tap '
            'its column-heading line.',
          ),
        ],
      ),
    );
  }
}

/// The lines of one page; tapping a line picks it as the column headings.
class PdfLayoutHeaderLines extends StatelessWidget {
  const PdfLayoutHeaderLines({
    super.key,
    required this.lines,
    required this.selectedIndex,
    required this.enabled,
    required this.onSelected,
  });

  final List<String> lines;
  final int? selectedIndex;
  final bool enabled;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final border = Theme.of(context).colorScheme.outlineVariant;
    final selectedBg = Theme.of(context).colorScheme.primaryContainer;
    return Container(
      height: 200,
      decoration: BoxDecoration(
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: lines.isEmpty
          ? const Center(child: Text('This page has no text.'))
          : ListView.builder(
              itemCount: lines.length,
              itemBuilder: (context, index) {
                final selected = selectedIndex == index;
                return InkWell(
                  onTap: enabled ? () => onSelected(index) : null,
                  child: Container(
                    color: selected ? selectedBg : null,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Text(
                        lines[index],
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}
