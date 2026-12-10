import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/features/investments/data/price_http.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

typedef _Reply = FutureOr<http.StreamedResponse> Function();

/// A MockClient that records every request and answers from [replies] in
/// order (the last reply repeats).
final class _Server {
  _Server(this.replies);

  final List<_Reply> replies;
  final List<http.BaseRequest> requests = [];

  late final http.Client client = MockClient.streaming((request, body) async {
    requests.add(request);
    final index = requests.length - 1;
    return replies[index < replies.length ? index : replies.length - 1]();
  });

  List<String> get urls => [for (final r in requests) r.url.toString()];
}

_Reply _bytes(List<int> body, {int status = 200}) =>
    () => http.StreamedResponse(Stream.value(body), status);

_Reply _status(int status, {Map<String, String> headers = const {}}) =>
    () => http.StreamedResponse(
      Stream.value(const [1, 2, 3]),
      status,
      headers: headers,
    );

_Reply _redirect(String location, {int status = 301}) =>
    _status(status, headers: {'location': location});

final Uri _latest = Uri.parse('https://portal.amfiindia.com/spages/NAVAll.txt');

Future<PriceFeedError> _errorOf(Future<Object?> future) async {
  try {
    await future;
  } on PriceFeedException catch (error) {
    return error.code;
  }
  fail('Expected a PriceFeedException.');
}

void main() {
  group('request shape', () {
    test('GET, no redirects, only the generic user agent', () async {
      final server = _Server([
        _bytes(const [65]),
      ]);
      final bytes = await fetchPriceBytes(server.client, _latest);
      expect(bytes, [65]);
      expect(server.requests, hasLength(1));
      final request = server.requests.single;
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.headers['user-agent'], 'PFM/1.0');
      expect(request.headers.containsKey('cookie'), isFalse);
      expect(request.headers.containsKey('referer'), isFalse);
      expect(request.headers.keys.toSet(), {'user-agent'});
      expect(request.url, _latest);
    });

    test('every allow-listed host is accepted, explicit :443 too', () async {
      for (final url in [
        'https://portal.amfiindia.com/a',
        'https://www.amfiindia.com/a',
        'https://nsearchives.nseindia.com/a',
        'https://www.bseindia.com/a',
        'https://www.bseindia.com:443/a',
      ]) {
        final server = _Server([
          _bytes(const [1]),
        ]);
        await fetchPriceBytes(server.client, Uri.parse(url));
        expect(server.requests, hasLength(1), reason: url);
      }
    });
  });

  group('URL check before any request', () {
    for (final url in [
      'http://portal.amfiindia.com/spages/NAVAll.txt',
      'https://amfiindia.com.evil.example/spages/NAVAll.txt',
      'https://nseindia.com/content/cm/x.zip',
      'https://amfiindia.com/spages/NAVAll.txt',
      'https://user:secret@portal.amfiindia.com/spages/NAVAll.txt',
      'https://user@portal.amfiindia.com/spages/NAVAll.txt',
      'https://portal.amfiindia.com:8443/spages/NAVAll.txt',
      'ftp://portal.amfiindia.com/spages/NAVAll.txt',
    ]) {
      test('$url → blocked, zero requests', () async {
        final server = _Server([
          _bytes(const [1]),
        ]);
        expect(
          await _errorOf(fetchPriceBytes(server.client, Uri.parse(url))),
          PriceFeedError.blocked,
        );
        expect(server.requests, isEmpty);
      });
    }
  });

  group('redirects', () {
    test('301 www.amfiindia.com → portal.amfiindia.com is followed', () async {
      final server = _Server([
        _redirect('https://portal.amfiindia.com/spages/NAVAll.txt'),
        _bytes(const [7]),
      ]);
      final bytes = await fetchPriceBytes(
        server.client,
        Uri.parse('https://www.amfiindia.com/spages/NAVAll.txt'),
      );
      expect(bytes, [7]);
      expect(server.urls, [
        'https://www.amfiindia.com/spages/NAVAll.txt',
        'https://portal.amfiindia.com/spages/NAVAll.txt',
      ]);
      for (final request in server.requests) {
        expect(request.followRedirects, isFalse);
        expect(request.headers.keys.toSet(), {'user-agent'});
      }
    });

    test('a relative location resolves against the current host', () async {
      final server = _Server([
        _redirect('/spages/NAVAll.txt', status: 302),
        _bytes(const [7]),
      ]);
      await fetchPriceBytes(
        server.client,
        Uri.parse('https://www.amfiindia.com/old/path'),
      );
      expect(server.urls.last, 'https://www.amfiindia.com/spages/NAVAll.txt');
    });

    for (final status in [303, 307, 308]) {
      test('$status is a redirect', () async {
        final server = _Server([
          _redirect('https://www.amfiindia.com/x', status: status),
          _bytes(const [7]),
        ]);
        expect(await fetchPriceBytes(server.client, _latest), [7]);
        expect(server.requests, hasLength(2));
      });
    }

    for (final target in [
      'http://portal.amfiindia.com/spages/NAVAll.txt',
      'https://evil.example/spages/NAVAll.txt',
      'https://portal.amfiindia.com:8443/spages/NAVAll.txt',
    ]) {
      test('redirect to $target → blocked, target never requested', () async {
        final server = _Server([
          _redirect(target),
          _bytes(const [7]),
        ]);
        expect(
          await _errorOf(fetchPriceBytes(server.client, _latest)),
          PriceFeedError.blocked,
        );
        expect(server.urls, [_latest.toString()]);
      });
    }

    test('missing or blank location → badResponse', () async {
      for (final reply in [_status(301), _redirect('   ')]) {
        final server = _Server([
          reply,
          _bytes(const [7]),
        ]);
        expect(
          await _errorOf(fetchPriceBytes(server.client, _latest)),
          PriceFeedError.badResponse,
        );
        expect(server.requests, hasLength(1));
      }
    });

    test('exactly 3 redirects then 200 → OK', () async {
      final server = _Server([
        _redirect('https://www.amfiindia.com/1'),
        _redirect('https://www.amfiindia.com/2'),
        _redirect('https://www.amfiindia.com/3'),
        _bytes(const [9]),
      ]);
      expect(await fetchPriceBytes(server.client, _latest), [9]);
      expect(server.requests, hasLength(4));
    });

    test('4 redirects → badResponse, the 4th target never requested', () async {
      final server = _Server([
        _redirect('https://www.amfiindia.com/1'),
        _redirect('https://www.amfiindia.com/2'),
        _redirect('https://www.amfiindia.com/3'),
        _redirect('https://www.amfiindia.com/4'),
        _bytes(const [9]),
      ]);
      expect(
        await _errorOf(fetchPriceBytes(server.client, _latest)),
        PriceFeedError.badResponse,
      );
      expect(server.requests, hasLength(4));
    });

    test('a redirect body is never buffered', () async {
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      body.add(const [1, 2, 3]);
      final server = _Server([
        () => http.StreamedResponse(
          body.stream,
          301,
          headers: {'location': 'https://www.amfiindia.com/x'},
        ),
        _bytes(const [9]),
      ]);
      expect(await fetchPriceBytes(server.client, _latest), [9]);
      expect(cancelled, isTrue);
      expect(body.hasListener, isFalse);
      unawaited(body.close());
    });
  });

  group('status mapping', () {
    final expected = <int, PriceFeedError>{
      401: PriceFeedError.blocked,
      403: PriceFeedError.blocked,
      429: PriceFeedError.blocked,
      404: PriceFeedError.notFound,
      500: PriceFeedError.server,
      503: PriceFeedError.server,
      599: PriceFeedError.server,
      100: PriceFeedError.badResponse,
      204: PriceFeedError.badResponse,
      300: PriceFeedError.badResponse,
      304: PriceFeedError.badResponse,
      410: PriceFeedError.badResponse,
      418: PriceFeedError.badResponse,
    };
    expected.forEach((status, code) {
      test('$status → ${code.name}', () async {
        final server = _Server([
          _status(status),
          _bytes(const [9]),
        ]);
        expect(await _errorOf(fetchPriceBytes(server.client, _latest)), code);
        expect(server.requests, hasLength(1));
      });
    });
  });

  group('size cap', () {
    test('a body of exactly 8,388,608 bytes is returned', () async {
      final server = _Server([_bytes(Uint8List(8388608))]);
      final bytes = await fetchPriceBytes(server.client, _latest);
      expect(bytes.length, 8388608);
      expect(maxPriceFileBytes, 8388608);
    });

    test('8,388,609 bytes streamed in chunks → tooLarge', () async {
      Stream<List<int>> chunks() async* {
        for (var i = 0; i < 8; i++) {
          yield Uint8List(1024 * 1024);
        }
        yield Uint8List(1);
      }

      final server = _Server([() => http.StreamedResponse(chunks(), 200)]);
      expect(
        await _errorOf(fetchPriceBytes(server.client, _latest)),
        PriceFeedError.tooLarge,
      );
    });

    test('contentLength 9,000,000 → tooLarge, stream never listened', () async {
      final body = StreamController<List<int>>();
      final server = _Server([
        () => http.StreamedResponse(body.stream, 200, contentLength: 9000000),
      ]);
      expect(
        await _errorOf(fetchPriceBytes(server.client, _latest)),
        PriceFeedError.tooLarge,
      );
      expect(body.hasListener, isFalse);
      unawaited(body.close());
    });
  });

  group('timeout', () {
    const short = Duration(milliseconds: 50);

    test('a handler that never answers → timeout', () async {
      final server = _Server([() => Completer<http.StreamedResponse>().future]);
      expect(
        await _errorOf(fetchPriceBytes(server.client, _latest, timeout: short)),
        PriceFeedError.timeout,
      );
    });

    test('a body that stalls after the first chunk → timeout', () async {
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      body.add(const [1, 2, 3]);
      final server = _Server([() => http.StreamedResponse(body.stream, 200)]);
      expect(
        await _errorOf(fetchPriceBytes(server.client, _latest, timeout: short)),
        PriceFeedError.timeout,
      );
      expect(cancelled, isTrue);
      unawaited(body.close());
    });

    test('the redirect chain counts against the same timeout', () async {
      Future<http.StreamedResponse> slowRedirect() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return http.StreamedResponse(
          const Stream.empty(),
          301,
          headers: {'location': 'https://www.amfiindia.com/next'},
        );
      }

      final server = _Server([
        slowRedirect,
        slowRedirect,
        _bytes(const [1]),
      ]);
      expect(
        await _errorOf(
          fetchPriceBytes(
            server.client,
            _latest,
            timeout: const Duration(milliseconds: 50),
          ),
        ),
        PriceFeedError.timeout,
      );
      expect(server.requests.length, lessThanOrEqualTo(2));
    });

    test(
      'delayed 301 resolving after timeout triggers zero follow-up requests',
      () async {
        final reply = Completer<http.StreamedResponse>();
        var cancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        final server = _Server([
          () => reply.future,
          _bytes(const [9]),
        ]);
        expect(
          await _errorOf(
            fetchPriceBytes(server.client, _latest, timeout: short),
          ),
          PriceFeedError.timeout,
        );
        expect(server.requests, hasLength(1));

        reply.complete(
          http.StreamedResponse(
            body.stream,
            301,
            headers: {'location': 'https://www.amfiindia.com/next'},
          ),
        );
        await pumpEventQueue();
        expect(server.requests, hasLength(1));
        expect(cancelled, isTrue);
        unawaited(body.close());
      },
    );

    test(
      'delayed 200 resolving after timeout cancels its body stream immediately',
      () async {
        final reply = Completer<http.StreamedResponse>();
        var cancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        final server = _Server([() => reply.future]);
        expect(
          await _errorOf(
            fetchPriceBytes(server.client, _latest, timeout: short),
          ),
          PriceFeedError.timeout,
        );

        reply.complete(http.StreamedResponse(body.stream, 200));
        await pumpEventQueue();
        expect(cancelled, isTrue);
        expect(body.hasListener, isFalse);
        unawaited(body.close());
      },
    );
  });

  group('thrown errors', () {
    final expected = <Object, PriceFeedError>{
      const SocketException('down'): PriceFeedError.offline,
      const HandshakeException('tls'): PriceFeedError.offline,
      http.ClientException('gone'): PriceFeedError.offline,
      StateError('odd'): PriceFeedError.badResponse,
      const PriceFeedException(PriceFeedError.notFound):
          PriceFeedError.notFound,
    };
    expected.forEach((thrown, code) {
      test('${thrown.runtimeType} → ${code.name}', () async {
        final server = _Server([() => throw thrown]);
        expect(await _errorOf(fetchPriceBytes(server.client, _latest)), code);
      });
    });

    test('a body stream error → mapped like a send error', () async {
      final server = _Server([
        () => http.StreamedResponse(
          Stream<List<int>>.error(const SocketException('reset')),
          200,
        ),
      ]);
      expect(
        await _errorOf(fetchPriceBytes(server.client, _latest)),
        PriceFeedError.offline,
      );
    });
  });

  test('exception text contains no part of the URL', () async {
    final url = Uri.parse(
      'https://www.bseindia.com/download/BhavCopy/Equity/'
      'BhavCopy_BSE_CM_0_0_0_20261125_F_0000.CSV',
    );
    final replies = <_Reply>[
      _status(404),
      _status(403),
      _status(503),
      _redirect('https://evil.example/x'),
      () => throw const SocketException('www.bseindia.com refused'),
      () => throw StateError('www.bseindia.com'),
    ];
    for (final reply in replies) {
      final server = _Server([reply]);
      try {
        await fetchPriceBytes(server.client, url);
        fail('Expected a PriceFeedException.');
      } on PriceFeedException catch (error) {
        final text = error.toString();
        expect(text, matches(RegExp(r'^PriceFeedException\(\w+\)$')));
        for (final part in [
          'bseindia',
          'evil',
          'BhavCopy',
          '20261125',
          'download',
          'https',
        ]) {
          expect(text.contains(part), isFalse, reason: text);
        }
      }
    }
  });
}
