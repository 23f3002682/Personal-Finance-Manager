import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_price_feed.dart';

PriceFile _emptyFile() => PriceFile(
  source: PriceSource.nse,
  kind: PriceFileKind.exchange,
  rows: const [],
  dataLines: 0,
  parsedLines: 0,
  naLines: 0,
  ambiguousLines: 0,
);

void main() {
  test('records method, date and wantedIsins in order', () async {
    final file = _emptyFile();
    final feed = FakePriceFeed(feedId: 'exchange', respond: (_) => [file]);
    expect(feed.feedId, 'exchange');

    expect(await feed.latest(wantedIsins: {'INE000000019'}), [file]);
    expect(await feed.onOrBefore(LocalDate(2026, 11, 20)), [file]);

    expect(feed.calls, hasLength(2));
    expect(feed.calls[0].method, 'latest');
    expect(feed.calls[0].date, isNull);
    expect(feed.calls[0].wantedIsins, {'INE000000019'});
    expect(feed.calls[1].method, 'onOrBefore');
    expect(feed.calls[1].date, LocalDate(2026, 11, 20));
    expect(feed.calls[1].wantedIsins, isEmpty);
  });

  test('respond sees the call and may answer asynchronously', () async {
    final feed = FakePriceFeed(
      feedId: 'amfi',
      respond: (call) async =>
          call.method == 'latest' ? [_emptyFile()] : const [],
    );
    expect(await feed.latest(), hasLength(1));
    expect(await feed.onOrBefore(LocalDate(2026, 11, 20)), isEmpty);
  });

  test('a thrown PriceFeedException propagates', () async {
    final feed = FakePriceFeed(
      feedId: 'amfi',
      respond: (_) => throw const PriceFeedException(PriceFeedError.blocked),
    );
    await expectLater(
      feed.latest(),
      throwsA(
        isA<PriceFeedException>().having(
          (e) => e.code,
          'code',
          PriceFeedError.blocked,
        ),
      ),
    );
    expect(feed.calls, hasLength(1));
  });

  test('mutating the caller set later does not change the record', () async {
    final feed = FakePriceFeed(feedId: 'exchange', respond: (_) => const []);
    final wanted = {'INE000000019'};
    await feed.onOrBefore(LocalDate(2026, 11, 20), wantedIsins: wanted);
    wanted.add('INE000000029');
    expect(feed.calls.single.wantedIsins, {'INE000000019'});
    expect(
      () => feed.calls.single.wantedIsins.add('x'),
      throwsUnsupportedError,
    );
  });

  test('PriceFeedException text is codes only', () {
    expect(
      const PriceFeedException(PriceFeedError.notFound).toString(),
      'PriceFeedException(notFound)',
    );
    expect(
      const PriceFeedException(
        PriceFeedError.invalid,
        problem: PriceFileProblem.badArchive,
      ).toString(),
      'PriceFeedException(invalid: badArchive)',
    );
    expect(priceLookbackDays, 7);
  });
}
