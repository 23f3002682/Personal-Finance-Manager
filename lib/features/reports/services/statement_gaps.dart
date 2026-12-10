import '../../../core/dates/local_date.dart';
import '../../imports/services/coverage.dart';

/// Counts the incomplete and missing statement cells of [grid] that matter
/// on [today]; an account without an entry in [openingDates] throws
/// [StateError].
({int incomplete, int missing}) statementGaps({
  required CoverageGrid grid,
  required Map<String, LocalDate> openingDates,
  required LocalDate today,
}) {
  var incomplete = 0;
  var missing = 0;
  for (final accountId in grid.accountIds) {
    final openingDate = openingDates[accountId];
    if (openingDate == null) throw StateError('Invalid report row');
    for (final month in grid.months) {
      // Only a month that began with the account open and has ended can
      // have a full statement; others must not raise a false flag.
      if (openingDate.isAfter(month.firstDay)) continue;
      if (!month.lastDay.isBefore(today)) continue;
      switch (grid.statusFor(accountId, month)) {
        case CoverageStatus.reconciled:
          break;
        case CoverageStatus.incomplete:
          incomplete++;
        case CoverageStatus.missing:
          missing++;
      }
    }
  }
  return (incomplete: incomplete, missing: missing);
}
