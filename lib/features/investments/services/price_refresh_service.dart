import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../../settings/data/settings_repository.dart';
import '../data/investment_repository.dart';
import '../data/price_repository.dart';
import '../domain/models.dart';
import '../domain/price_feed.dart';
import '../domain/price_file.dart';
import '../domain/price_refresh_plan.dart';
import '../domain/price_refresh_records.dart';

/// What happened to one feed's latest step in a run.
enum FeedRefreshOutcome { refreshed, skipped, nothingNeeded, failed }

/// One feed's result (codes and counts only).
final class FeedRefreshResult {
  const FeedRefreshResult({
    required this.feedId,
    required this.outcome,
    this.error,
    this.problem,
    required this.rowsWritten,
    required this.backfillDates,
    required this.codesFilled,
    required this.conflictIds,
  });

  final String feedId;
  final FeedRefreshOutcome outcome;

  /// Latest step, only when failed.
  final PriceFeedError? error;

  /// Only with error == invalid.
  final PriceFileProblem? problem;

  /// Latest + backfill rows upserted.
  final int rowsWritten;

  /// Month-ends fetched successfully (incl. notFound ones recorded as misses).
  final int backfillDates;
  final int codesFilled;

  /// Sorted, distinct.
  final List<String> conflictIds;
}

/// The result of one [PriceRefreshService.refresh] run.
final class PriceRefreshReport {
  const PriceRefreshReport({required this.feeds, required this.moves});

  /// In feed order.
  final List<FeedRefreshResult> feeds;

  /// Flagged > 20% moves of rows written this run, in write order.
  final List<PriceMove> moves;
}

/// Downloads end-of-day prices for held instruments and stores them (design §8.3). Never starts by itself.
final class PriceRefreshService {
  /// Stores its arguments only (D-034: nothing runs until [refresh] is called).
  PriceRefreshService({
    required InvestmentRepository investments,
    required PriceRepository prices,
    required SettingsRepository settings,
    required List<PriceFeed> feeds,
    required Clock clock,
  }) : _investments = investments,
       _prices = prices,
       _settings = settings,
       _feeds = List.unmodifiable(feeds),
       _clock = clock {
    if (!identical(prices.database, investments.database) ||
        !identical(settings.database, investments.database)) {
      throw ArgumentError('Repositories must share one database.');
    }
    final ids = <String>{};
    for (final feed in feeds) {
      final id = feed.feedId;
      if (id != amfiFeedId && id != exchangeFeedId) {
        throw ArgumentError('Unknown price feed.');
      }
      if (!ids.add(id)) throw ArgumentError('Duplicate price feed.');
    }
  }

  final InvestmentRepository _investments;
  final PriceRepository _prices;
  final SettingsRepository _settings;
  final List<PriceFeed> _feeds;
  final Clock _clock;
  Future<PriceRefreshReport>? _running;

  /// Runs one refresh; [force] ignores the skip rule only. A call while one is running returns that run's future.
  Future<PriceRefreshReport> refresh({bool force = false}) =>
      _running ??= _guarded(force);

  Future<PriceRefreshReport> _guarded(bool force) async {
    try {
      return await _run(force);
    } finally {
      _running = null;
    }
  }

  Future<PriceRefreshReport> _run(bool force) async {
    final today = _clock.today();
    final nowUtc = _clock.nowUtc();
    final instruments = await _investments.instruments();
    final holdings = <HoldingRecords>[
      for (final holding in await _investments.holdings())
        (holding: holding, txns: await _investments.transactions(holding.id)),
    ];
    final run = _Run(
      today: today,
      nowUtc: nowUtc,
      force: force,
      instruments: instruments,
      holdings: holdings,
    );
    // Feeds run one after another, in the given order.
    final results = [for (final feed in _feeds) await _refreshFeed(feed, run)];
    return PriceRefreshReport(
      feeds: List.unmodifiable(results),
      moves: List.unmodifiable(run.moves),
    );
  }

  Future<FeedRefreshResult> _refreshFeed(PriceFeed feed, _Run run) async {
    final feedId = feed.feedId;
    final neededNow = neededOn(
      feedId: feedId,
      instruments: run.instruments,
      holdings: run.holdings,
      date: run.today,
    );
    final held = heldMonthEnds(
      feedId: feedId,
      instruments: run.instruments,
      holdings: run.holdings,
      today: run.today,
    );
    final tally = _Tally();
    if (neededNow.isEmpty && held.isEmpty) {
      return tally.result(feedId, FeedRefreshOutcome.nothingNeeded);
    }
    var outcome = FeedRefreshOutcome.nothingNeeded;
    if (neededNow.isNotEmpty) {
      final latest = await _latest(feed, neededNow, run, tally);
      if (latest.failure case final failure?) {
        return tally.result(
          feedId,
          FeedRefreshOutcome.failed,
          error: failure.code,
          problem: failure.problem,
        );
      }
      outcome = latest.outcome;
    }
    await _backfill(feed, held, run, tally);
    return tally.result(feedId, outcome);
  }

  /// The latest step (§3 b); never throws a [PriceFeedException].
  Future<({FeedRefreshOutcome outcome, PriceFeedException? failure})> _latest(
    PriceFeed feed,
    List<Instrument> neededNow,
    _Run run,
    _Tally tally,
  ) async {
    final feedId = feed.feedId;
    final neededIds = [for (final i in neededNow) i.id]..sort();
    final lastOk = FeedSuccess.fromJson(
      await _settings.read(lastOkKey(feedId)),
    );
    if (!run.force &&
        shouldSkipLatest(
          lastOk: lastOk,
          nowUtc: run.nowUtc,
          today: run.today,
          neededNowIds: neededIds.toSet(),
        )) {
      return (outcome: FeedRefreshOutcome.skipped, failure: null);
    }
    final List<PriceFile> files;
    try {
      files = await feed.latest(wantedIsins: _isinsOf(neededNow));
    } on PriceFeedException catch (e) {
      final attempt = FeedAttempt(
        atUtc: run.nowUtc,
        result: e.code.name,
        problem: e.problem?.name,
        rowsWritten: 0,
      );
      await _settings.write(lastAttemptKey(feedId), attempt.toJson());
      return (outcome: FeedRefreshOutcome.failed, failure: e);
    }
    final fileDate = _newestFileDate(files);
    final written = await _writeFiles(feedId, files, neededNow, run, tally);
    final attempt = FeedAttempt(
      atUtc: run.nowUtc,
      result: 'ok',
      fileDate: fileDate,
      rowsWritten: written,
    );
    final success = FeedSuccess(
      atUtc: run.nowUtc,
      fileDate: fileDate,
      rowsWritten: written,
      instrumentIds: neededIds,
    );
    await _settings.database.transaction(() async {
      await _settings.write(lastAttemptKey(feedId), attempt.toJson());
      await _settings.write(lastOkKey(feedId), success.toJson());
    });
    return (outcome: FeedRefreshOutcome.refreshed, failure: null);
  }

  /// The backfill step (§3 c): newest month-ends first, at most the per-run limit.
  Future<void> _backfill(
    PriceFeed feed,
    List<HeldMonthEnd> held,
    _Run run,
    _Tally tally,
  ) async {
    if (held.isEmpty) return;
    final feedId = feed.feedId;
    final missesKey = backfillMissesKey(feedId);
    final misses = backfillMissesFromJson(await _settings.read(missesKey));
    final storedDates = await _prices.priceDates({
      for (final month in held) ...month.instrumentIds,
    });
    final targets = backfillTargets(
      held: held,
      storedDates: storedDates,
      misses: misses,
    );
    for (final target in targets) {
      final monthEnd = target.monthEnd;
      final wanted = [
        for (final id in target.instrumentIds) run.instrumentsById[id]!,
      ];
      final List<PriceFile> files;
      try {
        files = await feed.onOrBefore(monthEnd, wantedIsins: _isinsOf(wanted));
      } on PriceFeedException catch (e) {
        if (e.code != PriceFeedError.notFound) return;
        (misses[monthEnd] ??= {}).addAll(target.instrumentIds);
        await _settings.write(missesKey, backfillMissesToJson(misses));
        tally.backfillDates += 1;
        continue;
      }
      await _writeFiles(feedId, files, wanted, run, tally);
      // The same [M − 6, M] window as the targets: still unpriced → missed.
      final unpriced = backfillTargets(
        held: [target],
        storedDates: await _prices.priceDates(target.instrumentIds),
        misses: const {},
        limit: 1,
      );
      for (final left in unpriced) {
        (misses[monthEnd] ??= {}).addAll(left.instrumentIds);
      }
      await _settings.write(missesKey, backfillMissesToJson(misses));
      tally.backfillDates += 1;
    }
  }

  /// Writes [files] in order, one transaction per file (§4); returns the rows written.
  Future<int> _writeFiles(
    String feedId,
    List<PriceFile> files,
    List<Instrument> wanted,
    _Run run,
    _Tally tally,
  ) async {
    var remaining = wanted;
    var written = 0;
    for (final file in files) {
      if (remaining.isEmpty) break;
      final match = matchRows(feedId: feedId, wanted: remaining, files: [file]);
      // A matched or conflicting instrument is settled, as in matchRows.
      final settled = {
        for (final m in match.matches) m.instrumentId,
        ...match.conflictIds,
      };
      remaining = [
        for (final i in remaining)
          if (!settled.contains(i.id)) i,
      ];
      if (match.matches.isEmpty && match.codeFills.isEmpty) {
        tally.conflictIds.addAll(match.conflictIds);
        continue;
      }
      final fileMoves = <PriceMove>[];
      final filled = <({String instrumentId, String amfiCode})>[];
      await _investments.database.transaction(() async {
        for (final m in match.matches) {
          final row = m.row;
          final previous = await _prices.priceBefore(m.instrumentId, row.date);
          await _prices.upsertFeedPrice(
            instrumentId: m.instrumentId,
            date: row.date,
            price: row.price,
            source: m.source,
          );
          if (previous != null && isFlaggedMove(previous.price, row.price)) {
            fileMoves.add((
              instrumentId: m.instrumentId,
              fromDate: previous.date,
              from: previous.price,
              toDate: row.date,
              to: row.price,
            ));
          }
        }
        for (final fill in match.codeFills) {
          if (await _investments.fillAmfiCode(
            fill.instrumentId,
            fill.amfiCode,
          )) {
            filled.add(fill);
          }
        }
      });
      // Counted only once the file's transaction has committed.
      written += match.matches.length;
      tally.rowsWritten += match.matches.length;
      tally.codesFilled += filled.length;
      tally.conflictIds.addAll(match.conflictIds);
      run.moves.addAll(fileMoves);
      if (filled.isNotEmpty) {
        for (final fill in filled) {
          final current = run.instrumentsById[fill.instrumentId];
          if (current != null) {
            run.instrumentsById[fill.instrumentId] = _withAmfiCode(
              current,
              fill.amfiCode,
            );
          }
        }
        remaining = [for (final i in remaining) run.instrumentsById[i.id] ?? i];
      }
    }
    return written;
  }

  static Instrument _withAmfiCode(Instrument i, String amfiCode) => Instrument(
    id: i.id,
    categoryId: i.categoryId,
    name: i.name,
    isin: i.isin,
    amfiCode: amfiCode,
    symbol: i.symbol,
    valuationMethod: i.valuationMethod,
    archived: i.archived,
  );

  static Set<String> _isinsOf(List<Instrument> instruments) => {
    for (final i in instruments) ?i.isin,
  };

  /// The greatest row date over [files]; a feed never returns a file without rows.
  static LocalDate _newestFileDate(List<PriceFile> files) {
    LocalDate? newest;
    for (final file in files) {
      final date = file.fileDate;
      if (date != null && (newest == null || date.isAfter(newest))) {
        newest = date;
      }
    }
    if (newest == null) throw StateError('Price feed returned no rows.');
    return newest;
  }
}

/// The inputs of one run, read once, plus the moves written so far.
final class _Run {
  _Run({
    required this.today,
    required this.nowUtc,
    required this.force,
    required this.instruments,
    required this.holdings,
  }) : instrumentsById = {for (final i in instruments) i.id: i};

  final LocalDate today;
  final DateTime nowUtc;
  final bool force;
  final List<Instrument> instruments;
  final Map<String, Instrument> instrumentsById;
  final List<HoldingRecords> holdings;
  final List<PriceMove> moves = [];
}

/// One feed's counters; only committed files are counted.
final class _Tally {
  int rowsWritten = 0;
  int backfillDates = 0;
  int codesFilled = 0;
  final Set<String> conflictIds = {};

  FeedRefreshResult result(
    String feedId,
    FeedRefreshOutcome outcome, {
    PriceFeedError? error,
    PriceFileProblem? problem,
  }) => FeedRefreshResult(
    feedId: feedId,
    outcome: outcome,
    error: error,
    problem: problem,
    rowsWritten: rowsWritten,
    backfillDates: backfillDates,
    codesFilled: codesFilled,
    conflictIds: List.unmodifiable(conflictIds.toList()..sort()),
  );
}
