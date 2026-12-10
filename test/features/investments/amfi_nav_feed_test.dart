import 'dart:async';

import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/data/amfi_nav_feed.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/synthetic_price_files.dart';

/// The only four URL shapes a price feed may request (privacy, card §14).
final List<RegExp> _allowedUrlShapes = [
  RegExp(r'^https://portal\.amfiindia\.com/spages/NAVAll\.txt$'),
  RegExp(
    r'^https://portal\.amfiindia\.com/DownloadNAVHistoryReport_Po\.aspx'
    r'\?frmdt=\d{2}-[A-Z][a-z]{2}-\d{4}&todt=\d{2}-[A-Z][a-z]{2}-\d{4}$',
  ),
  RegExp(
    r'^https://nsearchives\.nseindia\.com/content/cm/'
    r'BhavCopy_NSE_CM_0_0_0_\d{8}_F_0000\.csv\.zip$',
  ),
  RegExp(
    r'^https://www\.bseindia\.com/download/BhavCopy/Equity/'
    r'BhavCopy_BSE_CM_0_0_0_\d{8}_F_0000\.CSV$',
  ),
];

/// Records requests; answers by full URL (unrouted → 404).
final class _Server {
  final Map<String, FutureOr<http.StreamedResponse> Function()> routes = {};
  final List<http.BaseRequest> requests = [];
  final List<List<int>> bodies = [];
  bool closed = false;

  late final http.Client client = _ClosingRecorder(
    MockClient.streaming((request, body) async {
      requests.add(request);
      bodies.add(await body.toBytes());
      final route = routes[request.url.toString()];
      if (route == null) {
        return http.StreamedResponse(const Stream.empty(), 404);
      }
      return route();
    }),
    () => closed = true,
  );

  List<String> get urls => [for (final r in requests) r.url.toString()];

  void ok(String url, String text) =>
      routes[url] = () =>
          http.StreamedResponse(Stream.value(priceBytes(text)), 200);

  /// Every request matched one of the four shapes; none carried [secrets].
  void expectPrivate(Set<String> secrets) {
    for (var i = 0; i < requests.length; i++) {
      final request = requests[i];
      final url = request.url.toString();
      expect(
        _allowedUrlShapes.any((shape) => shape.hasMatch(url)),
        isTrue,
        reason: url,
      );
      final carried = [
        url,
        ...request.headers.keys,
        ...request.headers.values,
        String.fromCharCodes(bodies[i]),
      ].join('\n');
      for (final secret in secrets) {
        expect(carried.contains(secret), isFalse);
      }
    }
  }
}

final class _ClosingRecorder extends http.BaseClient {
  _ClosingRecorder(this._inner, this._onClose);

  final http.Client _inner;
  final void Function() _onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() => _onClose();
}

const String _latestUrl = 'https://portal.amfiindia.com/spages/NAVAll.txt';
const String _historyBase =
    'https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx';

final LocalDate _today = LocalDate(2026, 11, 25);

FixedClock _clockAt(LocalDate today) => FixedClock(
  DateTime.utc(today.year, today.month, today.day, 6),
  today: today,
);

String _historyUrl(String from, String to) =>
    '$_historyBase?frmdt=$from&todt=$to';

Future<PriceFeedException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on PriceFeedException catch (error) {
    return error;
  }
  fail('Expected a PriceFeedException.');
}

void main() {
  late _Server server;
  // ISIN hints passed in some calls; must never leave the device.
  final secrets = {syntheticAmfiIsin(1), syntheticAmfiIsin(2), '100001'};

  setUp(() => server = _Server());
  tearDown(() => server.expectPrivate(secrets));

  AmfiNavFeed feed({LocalDate? today}) =>
      AmfiNavFeed(clock: _clockAt(today ?? _today), httpClient: server.client);

  test('feedId and URL builders', () {
    expect(feed().feedId, 'amfi');
    expect(AmfiNavFeed.latestUrl.toString(), _latestUrl);
    expect(
      AmfiNavFeed.historyUrl(
        LocalDate(2028, 2, 24),
        LocalDate(2028, 3, 1),
      ).toString(),
      _historyUrl('24-Feb-2028', '01-Mar-2028'),
    );
  });

  group('latest()', () {
    test(
      'requests exactly NAVAll.txt and returns one amfiLatest file',
      () async {
        server.ok(
          _latestUrl,
          syntheticAmfiLatestText(date: _today.addDays(-1), rows: 5000),
        );
        final files = await feed().latest(wantedIsins: secrets);
        expect(server.urls, [_latestUrl]);
        expect(files, hasLength(1));
        expect(files.single.kind, PriceFileKind.amfiLatest);
        expect(files.single.source, PriceSource.amfi);
        expect(files.single.rows, hasLength(5000));
        expect(files.single.fileDate, _today.addDays(-1));
      },
    );

    test('HTML body → blocked', () async {
      server.ok(_latestUrl, '  <html><body>Access denied</body></html>');
      final error = await _failure(feed().latest());
      expect(error.code, PriceFeedError.blocked);
      expect(error.problem, isNull);
    });

    test('wrong header → invalid(badHeader)', () async {
      server.ok(_latestUrl, 'Code;Name;NAV\r\n1;x;10.0\r\n');
      final error = await _failure(feed().latest());
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.badHeader);
    });

    test('empty body → invalid(empty)', () async {
      server.ok(_latestUrl, '  \r\n ');
      final error = await _failure(feed().latest());
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.empty);
    });

    test('4,999 rows → invalid(tooFewRows)', () async {
      server.ok(_latestUrl, syntheticAmfiLatestText(date: _today, rows: 4999));
      final error = await _failure(feed().latest());
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.tooFewRows);
    });

    test('a row dated tomorrow → invalid(futureDate)', () async {
      server.ok(
        _latestUrl,
        syntheticAmfiLatestText(date: _today.addDays(1), rows: 5000),
      );
      final error = await _failure(feed().latest());
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.futureDate);
    });

    test('404 → notFound', () async {
      final error = await _failure(feed().latest());
      expect(error.code, PriceFeedError.notFound);
      expect(server.urls, [_latestUrl]);
    });
  });

  group('onOrBefore()', () {
    test('leap day: one request frmdt=24-Feb-2028&todt=01-Mar-2028', () async {
      final url = _historyUrl('24-Feb-2028', '01-Mar-2028');
      server.ok(
        url,
        syntheticAmfiHistoryText(
          from: LocalDate(2028, 2, 24),
          to: LocalDate(2028, 3, 1),
          schemes: 800,
        ),
      );
      final files = await feed(today: LocalDate(2028, 3, 2))
          .onOrBefore(LocalDate(2028, 3, 1), wantedIsins: secrets);
      expect(server.urls, [url]);
      expect(files, hasLength(1));
      expect(files.single.kind, PriceFileKind.amfiHistory);
      expect(files.single.rows, hasLength(800));
      expect(
        files.single.rows.every((r) => r.date == LocalDate(2028, 3, 1)),
        isTrue,
      );
    });

    test('year end: frmdt=27-Dec-2026&todt=02-Jan-2027', () async {
      final url = _historyUrl('27-Dec-2026', '02-Jan-2027');
      server.ok(
        url,
        syntheticAmfiHistoryText(
          from: LocalDate(2026, 12, 27),
          to: LocalDate(2027, 1, 2),
          schemes: 800,
        ),
      );
      await feed(today: LocalDate(2027, 1, 2))
          .onOrBefore(LocalDate(2027, 1, 2));
      expect(server.urls, [url]);
    });

    test('one row per scheme with its greatest date; a scheme missing on '
        'the last days keeps its older row', () async {
      final from = _today.addDays(-6);
      final url = _historyUrl('19-Nov-2026', '25-Nov-2026');
      server.ok(
        url,
        syntheticAmfiHistoryText(
          from: from,
          to: _today,
          schemes: 900,
          // A holiday: nobody has a NAV on the last day.
          skipDates: {_today},
          extraLines: [
            '199999;Old Scheme;Direct Plan;GROWTH;INF999999999;;11.5000;'
                '19-Nov-2026',
            '199999;Old Scheme;Direct Plan;GROWTH;INF999999999;;12.2500;'
                '21-Nov-2026',
          ],
        ),
      );
      final file = (await feed().onOrBefore(_today)).single;
      expect(file.rows, hasLength(901));
      final byCode = {for (final r in file.rows) r.amfiCode: r};
      expect(byCode.length, 901);
      expect(byCode['100001']!.date, _today.addDays(-1));
      expect(byCode['100900']!.date, _today.addDays(-1));
      expect(byCode['199999']!.date, LocalDate(2026, 11, 21));
      expect(byCode['199999']!.price.micro, 12250000);
    });

    test('a history row one day before frmdt → invalid(beforeRange)', () async {
      final url = _historyUrl('19-Nov-2026', '25-Nov-2026');
      server.ok(
        url,
        syntheticAmfiHistoryText(
          from: _today.addDays(-6),
          to: _today,
          schemes: 800,
          extraLines: [
            '199999;Old Scheme;Direct Plan;GROWTH;INF999999999;;11.5000;'
                '18-Nov-2026',
          ],
        ),
      );
      final error = await _failure(feed().onOrBefore(_today));
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.beforeRange);
    });

    test('a history row after todt → invalid(afterRange)', () async {
      final date = _today.addDays(-2);
      final url = _historyUrl('17-Nov-2026', '23-Nov-2026');
      server.ok(
        url,
        syntheticAmfiHistoryText(
          from: date.addDays(-6),
          to: date.addDays(1),
          schemes: 800,
        ),
      );
      final error = await _failure(feed().onOrBefore(date));
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.afterRange);
    });

    test('HTML body → blocked; 404 → notFound', () async {
      final url = _historyUrl('19-Nov-2026', '25-Nov-2026');
      server.ok(url, '<!DOCTYPE html><html></html>');
      expect(
        (await _failure(feed().onOrBefore(_today))).code,
        PriceFeedError.blocked,
      );
      server.routes.remove(url);
      expect(
        (await _failure(feed().onOrBefore(_today))).code,
        PriceFeedError.notFound,
      );
      expect(server.urls, [url, url]);
    });

    test('future date → ArgumentError, zero requests', () async {
      await expectLater(
        feed().onOrBefore(_today.addDays(1)),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Date is in the future.',
          ),
        ),
      );
      expect(server.requests, isEmpty);
    });

    test('today itself is allowed', () async {
      final url = _historyUrl('19-Nov-2026', '25-Nov-2026');
      server.ok(
        url,
        syntheticAmfiHistoryText(
          from: _today.addDays(-6),
          to: _today,
          schemes: 800,
        ),
      );
      expect(await feed().onOrBefore(_today), hasLength(1));
    });
  });

  test('an injected client is never closed', () async {
    server.ok(_latestUrl, syntheticAmfiLatestText(date: _today, rows: 5000));
    await feed().latest();
    await _failure(feed().onOrBefore(_today));
    expect(server.closed, isFalse);
  });
}
