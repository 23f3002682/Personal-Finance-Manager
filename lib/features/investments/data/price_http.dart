/// The one guarded HTTPS GET used by the price feeds (D-057 e).
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../domain/price_feed.dart';

/// The only hosts a price feed may contact, including every redirect hop.
const Set<String> priceFeedHosts = {
  'portal.amfiindia.com',
  'www.amfiindia.com',
  'nsearchives.nseindia.com',
  'www.bseindia.com',
};

/// Largest accepted body (decoded bytes); exactly this many is allowed.
const int maxPriceFileBytes = 8 * 1024 * 1024;

/// Whole-call limit (all redirect hops plus the body).
const Duration priceFeedTimeout = Duration(seconds: 30);

/// Generic user agent; no other header is set by us.
const String priceFeedUserAgent = 'PFM/1.0';

/// Most redirects followed in one call.
const int maxPriceFeedRedirects = 3;

const Set<int> _redirectStatuses = {301, 302, 303, 307, 308};

/// GETs [url] under the D-057 e rules and returns the HTTP 200 body, or
/// throws [PriceFeedException].
Future<Uint8List> fetchPriceBytes(
  http.Client client,
  Uri url, {
  Duration timeout = priceFeedTimeout,
}) async {
  final call = _Call();
  try {
    return await _follow(client, url, call).timeout(timeout);
  } on PriceFeedException {
    rethrow;
  } on TimeoutException {
    throw const PriceFeedException(PriceFeedError.timeout);
  } on SocketException {
    throw const PriceFeedException(PriceFeedError.offline);
  } on HandshakeException {
    throw const PriceFeedException(PriceFeedError.offline);
  } on http.ClientException {
    throw const PriceFeedException(PriceFeedError.offline);
  } catch (_) {
    throw const PriceFeedException(PriceFeedError.badResponse);
  } finally {
    // Stops a stalled body after a timeout; a no-op after a normal finish.
    call.cancelBody();
  }
}

/// The body subscription of the running call, so a timeout can stop it.
final class _Call {
  bool cancelled = false;
  StreamSubscription<List<int>>? _body;

  void cancelBody() {
    cancelled = true;
    final body = _body;
    _body = null;
    body?.cancel().ignore();
  }
}

Future<Uint8List> _follow(http.Client client, Uri url, _Call call) async {
  var current = url;
  var redirects = 0;
  while (true) {
    _requireAllowed(current);
    final request = http.Request('GET', current)
      ..followRedirects = false
      ..headers['user-agent'] = priceFeedUserAgent;
    final response = await client.send(request);
    if (call.cancelled) {
      _discard(response.stream);
      return Uint8List(0);
    }
    final status = response.statusCode;

    if (_redirectStatuses.contains(status)) {
      _discard(response.stream);
      final location = response.headers['location']?.trim();
      if (location == null || location.isEmpty) {
        throw const PriceFeedException(PriceFeedError.badResponse);
      }
      final target = current.resolve(location);
      _requireAllowed(target);
      redirects++;
      if (redirects > maxPriceFeedRedirects) {
        throw const PriceFeedException(PriceFeedError.badResponse);
      }
      current = target;
      continue;
    }

    if (status == 200) {
      final length = response.contentLength;
      if (length != null && length > maxPriceFileBytes) {
        throw const PriceFeedException(PriceFeedError.tooLarge);
      }
      return _readCapped(response.stream, call);
    }

    _discard(response.stream);
    throw PriceFeedException(_statusError(status));
  }
}

/// Throws [PriceFeedError.blocked] unless [url] is https to an allow-listed
/// host with no user info and no port other than 443.
void _requireAllowed(Uri url) {
  final allowed =
      url.scheme == 'https' &&
      priceFeedHosts.contains(url.host) &&
      url.userInfo.isEmpty &&
      (!url.hasPort || url.port == 443);
  if (!allowed) throw const PriceFeedException(PriceFeedError.blocked);
}

PriceFeedError _statusError(int status) {
  if (status == 401 || status == 403 || status == 429) {
    return PriceFeedError.blocked;
  }
  if (status == 404) return PriceFeedError.notFound;
  if (status >= 500 && status <= 599) return PriceFeedError.server;
  return PriceFeedError.badResponse;
}

/// Drops a body we will not use without buffering it.
void _discard(Stream<List<int>> stream) {
  stream.listen(null).cancel().ignore();
}

Future<Uint8List> _readCapped(Stream<List<int>> stream, _Call call) {
  if (call.cancelled) {
    _discard(stream);
    return Future.value(Uint8List(0));
  }
  final done = Completer<Uint8List>();
  final bytes = BytesBuilder(copy: false);
  var total = 0;
  late final StreamSubscription<List<int>> subscription;
  subscription = stream.listen(
    (chunk) {
      if (done.isCompleted) return;
      total += chunk.length;
      if (total > maxPriceFileBytes) {
        subscription.cancel().ignore();
        done.completeError(const PriceFeedException(PriceFeedError.tooLarge));
        return;
      }
      bytes.add(chunk);
    },
    onError: (Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    },
    onDone: () {
      if (!done.isCompleted) done.complete(bytes.takeBytes());
    },
    cancelOnError: true,
  );
  call._body = subscription;
  return done.future;
}
