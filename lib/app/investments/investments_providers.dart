import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/common/clock.dart';
import '../../core/common/id_generator.dart';
import '../../core/database/app_database.dart';
import '../../core/dates/local_date.dart';
import '../../features/investments/data/amfi_nav_feed.dart';
import '../../features/investments/data/exchange_eod_feed.dart';
import '../../features/investments/data/investment_repository.dart';
import '../../features/investments/data/price_repository.dart';
import '../../features/investments/domain/investment_errors.dart';
import '../../features/investments/domain/ledger_links.dart' show LinkProblem;
import '../../features/investments/domain/models.dart';
import '../../features/investments/domain/price_feed.dart';
import '../../features/investments/domain/price_refresh_plan.dart';
import '../../features/investments/domain/price_refresh_records.dart';
import '../../features/investments/services/investment_link_service.dart';
import '../../features/investments/services/price_refresh_service.dart';
import '../../features/investments/services/valuation_service.dart';
import '../../features/personal/data/imported_ledger_writer.dart';
import '../../features/settings/data/settings_repository.dart';
import '../app_services.dart';
import '../ledger_forms.dart';
import '../phase_d/phase_d_providers.dart';

/// Id generator for investment writes: the app's [UuidGenerator]; tests override.
final investmentIdsProvider = Provider<IdGenerator>(
  (ref) => const UuidGenerator(),
);

/// Builds the price feeds (AMFI, then exchange) for a clock. Tests always
/// override this with fakes: nothing in a test touches the network.
final investmentPriceFeedsProvider =
    Provider<List<PriceFeed> Function(Clock clock)>(
      (ref) =>
          (clock) => [AmfiNavFeed(clock: clock), ExchangeEodFeed(clock: clock)],
    );

/// Investment repositories and services over the app's database and clock.
final class InvestmentServices {
  /// Builds every investment service from [app] with [ids] and [feeds].
  InvestmentServices(
    AppServices app, {
    required IdGenerator ids,
    required List<PriceFeed> Function(Clock clock) feeds,
  }) : database = app.database,
       clock = app.clock,
       settings = app.settings,
       investments = InvestmentRepository(
         database: app.database,
         clock: app.clock,
         ids: ids,
       ),
       prices = PriceRepository(app.database) {
    valuation = ValuationService(investments: investments, prices: prices);
    refresh = PriceRefreshService(
      investments: investments,
      prices: prices,
      settings: settings,
      feeds: feeds(app.clock),
      clock: app.clock,
    );
    links = InvestmentLinkService(
      db: app.database,
      investments: investments,
      writer: ImportedLedgerWriter(app.database, clock: app.clock, ids: ids),
    );
  }

  final AppDatabase database;
  final Clock clock;
  final SettingsRepository settings;
  final InvestmentRepository investments;
  final PriceRepository prices;
  late final ValuationService valuation;
  late final PriceRefreshService refresh;
  late final InvestmentLinkService links;
}

/// One instance per app run: a second refresh tap during a run joins the
/// running one only because this is never invalidated.
final investmentServicesProvider = FutureProvider<InvestmentServices>((
  ref,
) async {
  final app = await ref.watch(servicesProvider.future);
  return InvestmentServices(
    app,
    ids: ref.watch(investmentIdsProvider),
    feeds: ref.watch(investmentPriceFeedsProvider),
  );
});

/// Categories and instruments, archived included, in repository order.
typedef InvestmentLookups = ({
  List<InstrumentCategory> categories,
  List<Instrument> instruments,
});

final investmentLookupsProvider = FutureProvider<InvestmentLookups>((
  ref,
) async {
  final s = await ref.watch(investmentServicesProvider.future);
  return (
    categories: await s.investments.categories(),
    instruments: await s.investments.instruments(),
  );
});

/// The portfolio valued today, with the categories by id.
typedef PortfolioView = ({
  LocalDate today,
  PortfolioValuation valuation,
  Map<String, InstrumentCategory> categories,
});

final investmentPortfolioProvider = FutureProvider<PortfolioView>((ref) async {
  final s = await ref.watch(investmentServicesProvider.future);
  final today = s.clock.today();
  return (
    today: today,
    valuation: await s.valuation.portfolioOn(today),
    categories: {for (final c in await s.investments.categories()) c.id: c},
  );
});

/// The stored last-attempt and last-success records of one price feed.
typedef FeedStatus = ({
  String feedId,
  FeedAttempt? attempt,
  FeedSuccess? success,
});

final investmentPriceStatusProvider = FutureProvider<List<FeedStatus>>((
  ref,
) async {
  final s = await ref.watch(investmentServicesProvider.future);
  return [
    for (final id in [amfiFeedId, exchangeFeedId])
      (
        feedId: id,
        attempt: FeedAttempt.fromJson(
          await s.settings.read(lastAttemptKey(id)),
        ),
        success: FeedSuccess.fromJson(await s.settings.read(lastOkKey(id))),
      ),
  ];
});

/// A fixed, data-free reason for a refused ledger link (D-062).
String linkProblemText(LinkProblem? p) => switch (p) {
  null => 'the link rule was not met',
  LinkProblem.noTransactions => 'no investment transaction was chosen',
  LinkProblem.accountType =>
    'the bank entry must be on a bank, cash or wallet account',
  LinkProblem.entryKind =>
    "the bank entry's type does not match the transactions",
  LinkProblem.txnType => 'this transaction type can never be linked',
  LinkProblem.missingAmount => 'a transaction has no amount',
  LinkProblem.dateWindow => 'the dates are more than 7 days apart',
  LinkProblem.zeroTotal => 'the transactions add up to zero',
  LinkProblem.direction => 'the money moves the other way',
  LinkProblem.amount => 'the amounts do not match exactly',
};

/// A fixed, data-free message for [error].
String investmentErrorMessage(Object error) => switch (error) {
  InvestmentException(
    :final problem,
    :final date,
    :final shape,
    :final terms,
    :final link,
  ) =>
    switch (problem) {
      InvestmentProblem.dateBeforeOpened =>
        'Date is before the holding was opened.',
      InvestmentProblem.unitsNegative =>
        date == null
            ? 'Units would go negative.'
            : 'Units would go negative on $date.',
      InvestmentProblem.duplicateValuationDate =>
        'There is already a valuation on that date.',
      InvestmentProblem.casRowReadOnly =>
        'Imported rows cannot be changed here.',
      InvestmentProblem.holdingHasRecords =>
        'Delete its transactions and valuations first.',
      InvestmentProblem.duplicateHolding => 'This holding already exists.',
      InvestmentProblem.invalidTxnShape =>
        'Not allowed for this holding (${shape?.name}).',
      InvestmentProblem.invalidTerms => 'Terms not valid (${terms?.name}).',
      InvestmentProblem.txnLinked => 'This transaction is linked to a bank entry, so it cannot be changed or deleted here.',
      InvestmentProblem.entryLinked => 'This bank entry is linked to an investment transaction, so it cannot be changed here.',
      InvestmentProblem.ledgerLink =>
        'These cannot be linked: ${linkProblemText(link)}.',
      _ => 'Refused: ${problem.name}.',
    },
  PriceFeedException(:final code) => 'Prices not refreshed (${code.name}).',
  _ => phaseDErrorMessage(error),
};

/// Runs [action]; returns its value, or null after showing the failure as a
/// SnackBar ([investmentErrorMessage]).
Future<T?> investmentGuarded<T extends Object>(
  BuildContext context,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } catch (error) {
    if (context.mounted) showMessage(context, investmentErrorMessage(error));
    return null;
  }
}

/// Like [investmentGuarded] for actions without a value; true when it succeeded.
Future<bool> investmentGuardedRun(
  BuildContext context,
  Future<void> Function() action,
) async =>
    await investmentGuarded(context, () async {
      await action();
      return true;
    }) ??
    false;
