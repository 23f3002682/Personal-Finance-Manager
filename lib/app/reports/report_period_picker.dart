import 'package:flutter/material.dart';

import '../../core/dates/local_date.dart';
import '../../features/reports/domain/period.dart';

/// The period shapes the Reports screen offers.
enum ReportPeriodMode { month, financialYear, calendarYear }

/// The period of [mode] that contains [today].
ReportPeriod currentPeriod(
  ReportPeriodMode mode, {
  required LocalDate today,
  required int fyStartMonth,
}) => switch (mode) {
  ReportPeriodMode.month => ReportPeriod.month(today.yearMonth),
  ReportPeriodMode.financialYear => ReportPeriod.financialYear(
    FinancialYear.containing(today, startMonth: fyStartMonth),
  ),
  ReportPeriodMode.calendarYear => ReportPeriod.calendarYear(today.year),
};

/// The period before [p]; null before year 1.
ReportPeriod? previousPeriod(ReportPeriod p) => p.previous();

/// The period after [p]; null when it would start after [today] or pass
/// year 9999. Only month, financial-year and calendar-year periods.
ReportPeriod? nextPeriod(ReportPeriod p, {required LocalDate today}) {
  final ReportPeriod? next;
  switch (p.kind) {
    case ReportPeriodKind.month:
      final month = p.from.yearMonth;
      if (month.year == 9999 && month.month == 12) return null;
      next = ReportPeriod.month(month.next);
    case ReportPeriodKind.financialYear:
      final startMonth = p.startMonth!;
      final startYear = p.from.year + 1;
      if (startYear > (startMonth == 1 ? 9999 : 9998)) return null;
      next = ReportPeriod.financialYear(
        FinancialYear(startYear: startYear, startMonth: startMonth),
      );
    case ReportPeriodKind.calendarYear:
      if (p.from.year >= 9999) return null;
      next = ReportPeriod.calendarYear(p.from.year + 1);
    case ReportPeriodKind.quarter || ReportPeriodKind.custom:
      throw ArgumentError.value(p, 'p', 'Not a picker period');
  }
  return next.from.isAfter(today) ? null : next;
}

/// `2026-04`, `FY 2025-26` (`FY 2026` when the year starts in January) or
/// `Year 2026`.
String periodLabel(ReportPeriod p) => switch (p.kind) {
  ReportPeriodKind.month => p.from.yearMonth.toIso(),
  ReportPeriodKind.financialYear =>
    p.startMonth == 1
        ? 'FY ${p.from.year}'
        : 'FY ${p.from.year}-'
              '${((p.from.year + 1) % 100).toString().padLeft(2, '0')}',
  ReportPeriodKind.calendarYear => 'Year ${p.from.year}',
  _ => '${p.from}..${p.to}',
};

/// The date of the balance sheet of [p]: its last day, or [today] while it
/// is still running (D-064 a).
LocalDate statementDate(ReportPeriod p, {required LocalDate today}) =>
    p.to.isAfter(today) ? today : p.to;

/// [p], or its elapsed part `from..today` while it is still running.
ReportPeriod elapsedPeriod(ReportPeriod p, {required LocalDate today}) {
  if (p.from.isAfter(today)) {
    throw ArgumentError.value(p, 'p', 'Must not start after today');
  }
  return p.to.isAfter(today) ? ReportPeriod.custom(p.from, today) : p;
}

/// Month / FY / Year switch with previous and next buttons.
class ReportPeriodBar extends StatelessWidget {
  const ReportPeriodBar({
    super.key,
    required this.mode,
    required this.period,
    required this.today,
    required this.onModeChanged,
    required this.onPeriodChanged,
  });

  final ReportPeriodMode mode;
  final ReportPeriod period;
  final LocalDate today;
  final ValueChanged<ReportPeriodMode> onModeChanged;
  final ValueChanged<ReportPeriod> onPeriodChanged;

  @override
  Widget build(BuildContext context) {
    final previous = previousPeriod(period);
    final next = nextPeriod(period, today: today);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        children: [
          SegmentedButton<ReportPeriodMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: ReportPeriodMode.month,
                label: Text('Month'),
              ),
              ButtonSegment(
                value: ReportPeriodMode.financialYear,
                label: Text('FY'),
              ),
              ButtonSegment(
                value: ReportPeriodMode.calendarYear,
                label: Text('Year'),
              ),
            ],
            selected: {mode},
            onSelectionChanged: (s) => onModeChanged(s.first),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Previous period',
                icon: const Icon(Icons.chevron_left),
                onPressed: previous == null
                    ? null
                    : () => onPeriodChanged(previous),
              ),
              Text(
                periodLabel(period),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              IconButton(
                tooltip: 'Next period',
                icon: const Icon(Icons.chevron_right),
                onPressed: next == null ? null : () => onPeriodChanged(next),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
