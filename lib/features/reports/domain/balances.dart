import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';
import 'facts.dart';
import 'period.dart';

/// One account's balance immediately before and at the end of a period.
///
/// Same meaning as `LedgerCalculator.accountBalances(from:, to:)`: the
/// configured opening counts once the account has opened by that date.
final class PeriodBalance {
  /// Creates a balance row.
  const PeriodBalance({
    required this.accountId,
    required this.accountType,
    required this.openingDate,
    required this.configuredOpening,
    required this.opening,
    required this.closing,
  });

  /// The account.
  final String accountId;

  /// The account's type.
  final AccountType accountType;

  /// The account's opening date.
  final LocalDate openingDate;

  /// The account's configured opening balance (`opening_paise`).
  final Money configuredOpening;

  /// Balance immediately before the period's first day.
  final Money opening;

  /// Balance at the end of the period's last day.
  final Money closing;

  /// `closing − opening`, exact; throws [ReportException] outside 64-bit.
  Money get change => reportSum([closing, ...negatedSummands(opening)]);
}

/// Configured openings of accounts opened after `period.from` and on or
/// before `period.to` (an account opened on `from` is already in `opening`).
Money openingAdded(Iterable<PeriodBalance> balances, ReportPeriod period) =>
    reportSum([
      for (final balance in balances)
        if (balance.openingDate.isAfter(period.from) &&
            !balance.openingDate.isAfter(period.to))
          balance.configuredOpening,
    ]);
