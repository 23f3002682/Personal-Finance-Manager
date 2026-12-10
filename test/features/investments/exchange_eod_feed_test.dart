import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/data/exchange_eod_feed.dart';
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

typedef _Route = FutureOr<http.StreamedResponse> Function();

/// Records requests; answers by full URL (unrouted → 404).
final class _Server {
  final Map<String, _Route> routes = {};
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

  void bytes(String url, List<int> body, {int status = 200}) =>
      routes[url] = () => http.StreamedResponse(Stream.value(body), status);

  void text(String url, String body, {int status = 200}) =>
      bytes(url, priceBytes(body), status: status);

  void status(String url, int status) => bytes(url, const [], status: status);

  void error(String url, Object error) => routes[url] = () => throw error;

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

/// Wed 2026-11-25.
final LocalDate _today = LocalDate(2026, 11, 25);

String _nse(LocalDate d) => ExchangeEodFeed.nseUrl(d).toString();
String _bse(LocalDate d) => ExchangeEodFeed.bseUrl(d).toString();

String _compact(LocalDate d) => d.toIso().replaceAll('-', '');

Uint8List _zip(Map<String, String> files, {List<String> dirs = const []}) {
  final archive = Archive();
  for (final dir in dirs) {
    archive.addFile(ArchiveFile.directory(dir));
  }
  files.forEach(
    (name, text) => archive.addFile(ArchiveFile.string(name, text)),
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _udiff(LocalDate d, String src, {int rows = 1000}) =>
    syntheticUdiffText(date: d, src: src, rows: rows);

Uint8List _nseZip(LocalDate d, {int rows = 1000, String? text}) => _zip({
  'BhavCopy_NSE_CM_0_0_0_${_compact(d)}_F_0000.csv':
      text ?? _udiff(d, 'NSE', rows: rows),
});

/// Sets the declared uncompressed size of the single entry in [zip] (local
/// header and central directory) without touching its data.
Uint8List _withDeclaredSize(Uint8List zip, int size) {
  final out = Uint8List.fromList(zip);
  final view = ByteData.sublistView(out);
  view.setUint32(22, size, Endian.little); // Local file header.
  for (var i = out.length - 4; i >= 0; i--) {
    if (out[i] == 0x50 &&
        out[i + 1] == 0x4B &&
        out[i + 2] == 0x01 &&
        out[i + 3] == 0x02) {
      view.setUint32(i + 24, size, Endian.little); // Central directory.
      return out;
    }
  }
  throw StateError('No central directory.');
}

/// Builds a single-entry ZIP directly so tests can set raw headers (deflate
/// bombs, Unix symlinks, stored entries, unsupported methods).
Uint8List _rawZip({
  required String name,
  required Uint8List compressed,
  required int method,
  required int declaredSize,
  int versionMadeBy = 20,
  int externalAttributes = 0,
}) {
  final nameBytes = utf8.encode(name);
  final localLen = 30 + nameBytes.length;
  final cdOffset = localLen + compressed.length;
  final cdLen = 46 + nameBytes.length;
  final out = Uint8List(cdOffset + cdLen + 22);
  final view = ByteData.sublistView(out);
  // Local file header.
  view
    ..setUint32(0, 0x04034b50, Endian.little)
    ..setUint16(4, 20, Endian.little)
    ..setUint16(8, method, Endian.little)
    ..setUint32(18, compressed.length, Endian.little)
    ..setUint32(22, declaredSize, Endian.little)
    ..setUint16(26, nameBytes.length, Endian.little);
  out.setRange(30, localLen, nameBytes);
  out.setRange(localLen, cdOffset, compressed);
  // Central directory header.
  view
    ..setUint32(cdOffset, 0x02014b50, Endian.little)
    ..setUint16(cdOffset + 4, versionMadeBy, Endian.little)
    ..setUint16(cdOffset + 6, 20, Endian.little)
    ..setUint16(cdOffset + 10, method, Endian.little)
    ..setUint32(cdOffset + 20, compressed.length, Endian.little)
    ..setUint32(cdOffset + 24, declaredSize, Endian.little)
    ..setUint16(cdOffset + 28, nameBytes.length, Endian.little)
    ..setUint32(cdOffset + 38, externalAttributes, Endian.little);
  out.setRange(cdOffset + 46, cdOffset + cdLen, nameBytes);
  // End of central directory.
  final eocd = cdOffset + cdLen;
  view
    ..setUint32(eocd, 0x06054b50, Endian.little)
    ..setUint16(eocd + 8, 1, Endian.little)
    ..setUint16(eocd + 10, 1, Endian.little)
    ..setUint32(eocd + 12, cdLen, Endian.little)
    ..setUint32(eocd + 16, cdOffset, Endian.little);
  return out;
}

/// Raw-deflate compresses [megabytes] MiB of zero bytes without holding them
/// all in memory at once.
Uint8List _deflateZerosMiB(int megabytes) {
  final out = BytesBuilder(copy: false);
  final sink = ByteConversionSink.withCallback(out.add);
  final encoder = ZLibCodec(raw: true).encoder.startChunkedConversion(sink);
  final zeroMiB = Uint8List(1024 * 1024);
  for (var i = 0; i < megabytes; i++) {
    encoder.add(zeroMiB);
  }
  encoder.close();
  return out.takeBytes();
}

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
  final secrets = <String>{};

  setUp(() {
    server = _Server();
    secrets.clear();
  });
  tearDown(() => server.expectPrivate(secrets));

  ExchangeEodFeed feed({LocalDate? today, Duration? timeout}) =>
      ExchangeEodFeed(
        clock: FixedClock(
          DateTime.utc(2026, 11, 25, 6),
          today: today ?? _today,
        ),
        httpClient: server.client,
        timeout: timeout ?? const Duration(seconds: 30),
      );

  final d = _today;
  final d1 = _today.addDays(-1);

  test('feedId and URL builders', () {
    expect(feed().feedId, 'exchange');
    expect(
      _nse(LocalDate(2026, 11, 25)),
      'https://nsearchives.nseindia.com/content/cm/'
      'BhavCopy_NSE_CM_0_0_0_20261125_F_0000.csv.zip',
    );
    expect(
      _bse(LocalDate(2026, 11, 25)),
      'https://www.bseindia.com/download/BhavCopy/Equity/'
      'BhavCopy_BSE_CM_0_0_0_20261125_F_0000.CSV',
    );
  });

  test('1. NSE 200 valid → [nse], one request, no BSE', () async {
    server.bytes(_nse(d), _nseZip(d));
    final files = await feed().onOrBefore(d);
    expect(files, hasLength(1));
    expect(files.single.source, PriceSource.nse);
    expect(files.single.kind, PriceFileKind.exchange);
    expect(files.single.rows, hasLength(1000));
    expect(files.single.fileDate, d);
    expect(server.urls, [_nse(d)]);
  });

  test('2. Sunday: NSE 404 for 22 and 21, valid Fri 20', () async {
    final fri = LocalDate(2026, 11, 20);
    server.bytes(_nse(fri), _nseZip(fri));
    final files = await feed().onOrBefore(LocalDate(2026, 11, 22));
    expect(files.single.fileDate, fri);
    expect(server.urls, [
      _nse(LocalDate(2026, 11, 22)),
      _nse(LocalDate(2026, 11, 21)),
      _nse(fri),
    ]);
  });

  test('3. NSE 404 on all 7 days → notFound, 7 NSE requests, no BSE', () async {
    final error = await _failure(feed().onOrBefore(d));
    expect(error.code, PriceFeedError.notFound);
    expect(server.urls, [for (var i = 0; i < 7; i++) _nse(d.addDays(-i))]);
    expect(priceLookbackDays, 7);
  });

  test('4. NSE 403 → BSE same day', () async {
    server.status(_nse(d), 403);
    server.text(_bse(d), _udiff(d, 'BSE'));
    final files = await feed().onOrBefore(d);
    expect(files.single.source, PriceSource.bse);
    expect(files.single.fileDate, d);
    expect(server.urls, [_nse(d), _bse(d)]);
  });

  test('5. NSE 503 → BSE soft-404 → BSE d−1; NSE never asked again', () async {
    server.status(_nse(d), 503);
    server.text(_bse(d), syntheticBseSoft404Html);
    server.bytes(_nse(d1), _nseZip(d1));
    server.text(_bse(d1), _udiff(d1, 'BSE'));
    final files = await feed().onOrBefore(d);
    expect(files.single.source, PriceSource.bse);
    expect(files.single.fileDate, d1);
    expect(server.urls, [_nse(d), _bse(d), _bse(d1)]);
  });

  test('BSE-only after the fallback: 7 days end in notFound', () async {
    server.status(_nse(d), 500);
    final error = await _failure(feed().onOrBefore(d));
    expect(error.code, PriceFeedError.notFound);
    expect(server.urls, [
      _nse(d),
      for (var i = 0; i < 7; i++) _bse(d.addDays(-i)),
    ]);
  });

  test(
    'BSE error other than notFound is rethrown (last request wins)',
    () async {
      server.status(_nse(d), 403);
      server.status(_bse(d), 429);
      expect(
        (await _failure(feed().onOrBefore(d))).code,
        PriceFeedError.blocked,
      );
      expect(server.urls, [_nse(d), _bse(d)]);
    },
  );

  test('6. NSE timeout → BSE SocketException → offline', () async {
    server.routes[_nse(d)] = () => Completer<http.StreamedResponse>().future;
    server.error(_bse(d), const SocketException('down'));
    final error = await _failure(
      feed(timeout: const Duration(milliseconds: 50)).onOrBefore(d),
    );
    expect(error.code, PriceFeedError.offline);
    expect(server.urls, [_nse(d), _bse(d)]);
  });

  test('NSE offline → BSE fallback', () async {
    server.error(_nse(d), http.ClientException('down'));
    server.text(_bse(d), _udiff(d, 'BSE'));
    expect((await feed().onOrBefore(d)).single.source, PriceSource.bse);
  });

  group('7. HTML from NSE', () {
    test('HTTP 200 + NSE 404 page → blocked → BSE used', () async {
      server.text(_nse(d), syntheticNse404Html);
      server.text(_bse(d), _udiff(d, 'BSE'));
      final files = await feed().onOrBefore(d);
      expect(files.single.source, PriceSource.bse);
      expect(server.urls, [_nse(d), _bse(d)]);
    });

    test('leading whitespace before < still counts as HTML', () async {
      server.text(_nse(d), '\r\n  \t$syntheticNse404Html');
      server.text(_bse(d), _udiff(d, 'BSE'));
      expect((await feed().onOrBefore(d)).single.source, PriceSource.bse);
    });

    test('UTF-8 BOM before HTML still counts as HTML → BSE used', () async {
      server.bytes(
        _nse(d),
        Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...priceBytes(' \r\n$syntheticNse404Html'),
        ]),
      );
      server.text(_bse(d), _udiff(d, 'BSE'));
      final files = await feed().onOrBefore(d);
      expect(files.single.source, PriceSource.bse);
      expect(server.urls, [_nse(d), _bse(d)]);
    });

    test('HTTP 404 + HTML → notFound (status first), no BSE', () async {
      for (var i = 0; i < 7; i++) {
        server.text(_nse(d.addDays(-i)), syntheticNse404Html, status: 404);
      }
      final error = await _failure(feed().onOrBefore(d));
      expect(error.code, PriceFeedError.notFound);
      expect(server.urls.where((u) => u.contains('bseindia')), isEmpty);
    });
  });

  group('8. which NSE failures fall back', () {
    test('429 → BSE', () async {
      server.status(_nse(d), 429);
      server.text(_bse(d), _udiff(d, 'BSE'));
      expect((await feed().onOrBefore(d)).single.source, PriceSource.bse);
    });

    test('418 → badResponse, no BSE', () async {
      server.status(_nse(d), 418);
      final error = await _failure(feed().onOrBefore(d));
      expect(error.code, PriceFeedError.badResponse);
      expect(server.urls, [_nse(d)]);
    });

    test('valid zip with 999 rows → invalid(tooFewRows), no BSE', () async {
      server.bytes(_nse(d), _nseZip(d, rows: 999));
      final error = await _failure(feed().onOrBefore(d));
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.tooFewRows);
      expect(server.urls, [_nse(d)]);
    });

    test('non-zip, non-HTML body → badResponse, no BSE', () async {
      server.text(_nse(d), _udiff(d, 'NSE'));
      final error = await _failure(feed().onOrBefore(d));
      expect(error.code, PriceFeedError.badResponse);
      expect(server.urls, [_nse(d)]);
    });

    test('empty body → badResponse, no BSE', () async {
      server.bytes(_nse(d), const []);
      expect(
        (await _failure(feed().onOrBefore(d))).code,
        PriceFeedError.badResponse,
      );
      expect(server.urls, [_nse(d)]);
    });

    test('zipped CSV with a bad header → invalid(badHeader), no BSE', () async {
      server.bytes(_nse(d), _nseZip(d, text: 'a,b,c\n1,2,3\n'));
      final error = await _failure(feed().onOrBefore(d));
      expect(error.problem, PriceFileProblem.badHeader);
      expect(server.urls, [_nse(d)]);
    });

    test('zipped HTML → blocked → BSE', () async {
      server.bytes(_nse(d), _nseZip(d, text: syntheticNse404Html));
      server.text(_bse(d), _udiff(d, 'BSE'));
      expect((await feed().onOrBefore(d)).single.source, PriceSource.bse);
    });
  });

  group('9. zip archive rules', () {
    Future<PriceFeedException> failWith(Uint8List zip) {
      server.bytes(_nse(d), zip);
      return _failure(feed().onOrBefore(d));
    }

    test('two .csv entries → invalid(badArchive)', () async {
      final error = await failWith(
        _zip({'a.csv': _udiff(d, 'NSE'), 'b.csv': _udiff(d, 'NSE')}),
      );
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.badArchive);
      expect(server.urls, [_nse(d)]);
    });

    test('one .txt entry → invalid(badArchive)', () async {
      final error = await failWith(_zip({'a.txt': _udiff(d, 'NSE')}));
      expect(error.problem, PriceFileProblem.badArchive);
    });

    test('corrupt bytes after PK\\x03\\x04 → invalid(badArchive)', () async {
      final error = await failWith(
        Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, ...List.filled(200, 7)]),
      );
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.badArchive);
    });

    test('a directory entry plus one .CSV entry → OK', () async {
      server.bytes(
        _nse(d),
        _zip({'data/BHAV.CSV': _udiff(d, 'NSE')}, dirs: ['data/']),
      );
      final files = await feed().onOrBefore(d);
      expect(files.single.rows, hasLength(1000));
    });

    test('an entry of 8,388,609 bytes → tooLarge', () async {
      final big = _zip({'a.csv': 'x' * 8388609});
      final error = await failWith(big);
      expect(error.code, PriceFeedError.tooLarge);
      expect(server.urls, [_nse(d)]);
    });

    test('a declared size of 8,388,609 is refused before reading', () async {
      // The data is a valid small CSV; only the declared size is too big.
      final lying = _withDeclaredSize(_nseZip(d), 8388609);
      final error = await failWith(lying);
      expect(error.code, PriceFeedError.tooLarge);
    });

    test('data longer than the cap behind a small declared size → '
        'tooLarge', () async {
      final lying = _withDeclaredSize(_zip({'a.csv': 'x' * 8388609}), 100);
      final error = await failWith(lying);
      expect(error.code, PriceFeedError.tooLarge);
    });

    test('64 MiB compressed zip bomb behind small declared size → '
        'tooLarge synchronously without buffering 64 MiB', () async {
      final compressed = _deflateZerosMiB(64);
      expect(compressed.length, lessThan(100 * 1024));
      final bomb = _rawZip(
        name: 'bomb.csv',
        compressed: compressed,
        method: ZipFile.zipCompressionDeflate,
        declaredSize: 100,
      );
      final error = await failWith(bomb);
      expect(error.code, PriceFeedError.tooLarge);
      expect(server.urls, [_nse(d)]);
    });

    test(
      'Unix symlink entry → invalid(badArchive) without decompressing',
      () async {
        // Corrupt deflate payload: any attempt to decompress would fail or blow up.
        final symlinkZip = _rawZip(
          name: 'link.csv',
          compressed: Uint8List.fromList([0xff, 0xff, 0xff]),
          method: ZipFile.zipCompressionDeflate,
          declaredSize: 10,
          versionMadeBy: (3 << 8) | 20,
          externalAttributes: 0xa1ff << 16,
        );
        final error = await failWith(symlinkZip);
        expect(error.code, PriceFeedError.invalid);
        expect(error.problem, PriceFileProblem.badArchive);
        expect(server.urls, [_nse(d)]);
      },
    );

    test('extra non-.csv file alongside .csv → invalid(badArchive)', () async {
      final error = await failWith(
        _zip({'a.csv': _udiff(d, 'NSE'), 'readme.txt': 'extra'}),
      );
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.badArchive);
      expect(server.urls, [_nse(d)]);
    });

    test('stored (uncompressed) .csv entry → OK', () async {
      final csvBytes = priceBytes(_udiff(d, 'NSE'));
      final stored = _rawZip(
        name: 'stored.csv',
        compressed: csvBytes,
        method: ZipFile.zipCompressionStore,
        declaredSize: csvBytes.length,
      );
      server.bytes(_nse(d), stored);
      final files = await feed().onOrBefore(d);
      expect(files.single.rows, hasLength(1000));
    });

    test('unsupported compression method → invalid(badArchive)', () async {
      final bzip = _rawZip(
        name: 'a.csv',
        compressed: Uint8List.fromList([1, 2, 3]),
        method: ZipFile.zipCompressionBZip2,
        declaredSize: 3,
      );
      final error = await failWith(bzip);
      expect(error.code, PriceFeedError.invalid);
      expect(error.problem, PriceFileProblem.badArchive);
    });
  });

  group('10. NSE file contents', () {
    test('TradDt before the requested day → invalid(beforeRange)', () async {
      server.bytes(_nse(d), _nseZip(d1));
      final error = await _failure(feed().onOrBefore(d));
      expect(error.problem, PriceFileProblem.beforeRange);
      expect(server.urls, [_nse(d)]);
    });

    test('TradDt after the requested day → invalid(afterRange)', () async {
      server.bytes(_nse(d1), _nseZip(d));
      final error = await _failure(feed().onOrBefore(d1));
      expect(error.problem, PriceFileProblem.afterRange);
    });

    test('rows with Src BSE in the NSE file count as failed lines', () async {
      final bseLines = _udiff(
        d,
        'BSE',
        rows: 60,
      ).trim().split('\n').skip(1).toList();
      server.bytes(
        _nse(d),
        _nseZip(
          d,
          text: syntheticUdiffText(
            date: d,
            src: 'NSE',
            rows: 1000,
            extraLines: bseLines,
          ),
        ),
      );
      final error = await _failure(feed().onOrBefore(d));
      expect(error.problem, PriceFileProblem.lowParseRate);
    });
  });

  group('11. BSE soft 404s', () {
    test('random non-HTML text → notFound, then steps back', () async {
      server.status(_nse(d), 403);
      server.text(_bse(d), 'Sorry, nothing here today.');
      server.text(_bse(d1), _udiff(d1, 'BSE'));
      final files = await feed().onOrBefore(d);
      expect(files.single.fileDate, d1);
      expect(server.urls, [_nse(d), _bse(d), _bse(d1)]);
    });

    test('empty 200 → notFound, then steps back', () async {
      server.status(_nse(d), 403);
      server.text(_bse(d), '');
      server.text(_bse(d1), _udiff(d1, 'BSE'));
      expect((await feed().onOrBefore(d)).single.fileDate, d1);
    });

    test('a BSE validation problem → invalid, no stepping back', () async {
      server.status(_nse(d), 403);
      server.text(_bse(d), _udiff(d, 'BSE', rows: 10));
      final error = await _failure(feed().onOrBefore(d));
      expect(error.problem, PriceFileProblem.tooFewRows);
      expect(server.urls, [_nse(d), _bse(d)]);
    });
  });

  group('12. BSE supplement', () {
    final inNse = syntheticExchangeIsin(1);
    final onlyBse = syntheticExchangeIsin(1001);
    final inNeither = syntheticExchangeIsin(5000);

    test('only the missing wanted ISIN comes from BSE, same day', () async {
      secrets.addAll({inNse, onlyBse, inNeither});
      server.bytes(_nse(d), _nseZip(d));
      server.text(_bse(d), _udiff(d, 'BSE', rows: 1001));
      final files = await feed().onOrBefore(d, wantedIsins: {...secrets});
      expect(files, hasLength(2));
      expect(files[0].source, PriceSource.nse);
      expect(files[0].rows, hasLength(1000));
      expect(files[1].source, PriceSource.bse);
      expect([for (final r in files[1].rows) r.isin], [onlyBse]);
      expect(server.urls, [_nse(d), _bse(d)]);
    });

    test('a supplement for a step-back day uses that day', () async {
      secrets.add(onlyBse);
      server.bytes(_nse(d1), _nseZip(d1));
      server.text(_bse(d1), _udiff(d1, 'BSE', rows: 1001));
      final files = await feed().onOrBefore(d, wantedIsins: {...secrets});
      expect(files, hasLength(2));
      expect(files[1].rows.single.date, d1);
      expect(server.urls, [_nse(d), _nse(d1), _bse(d1)]);
    });

    test('all wanted ISINs in NSE → no BSE request', () async {
      secrets.addAll({inNse, syntheticExchangeIsin(1000)});
      server.bytes(_nse(d), _nseZip(d));
      final files = await feed().onOrBefore(d, wantedIsins: {...secrets});
      expect(files, hasLength(1));
      expect(server.urls, [_nse(d)]);
    });

    for (final failure in ['403', 'soft-404']) {
      test('supplement BSE $failure → [nse] only', () async {
        secrets.add(onlyBse);
        server.bytes(_nse(d), _nseZip(d));
        if (failure == '403') {
          server.status(_bse(d), 403);
        } else {
          server.text(_bse(d), syntheticBseSoft404Html);
        }
        final files = await feed().onOrBefore(d, wantedIsins: {...secrets});
        expect(files.single.source, PriceSource.nse);
        expect(server.urls, [_nse(d), _bse(d)]);
      });
    }

    test('supplement BSE without any missing ISIN → [nse] only', () async {
      secrets.add(inNeither);
      server.bytes(_nse(d), _nseZip(d));
      server.text(_bse(d), _udiff(d, 'BSE', rows: 1001));
      final files = await feed().onOrBefore(d, wantedIsins: {...secrets});
      expect(files.single.source, PriceSource.nse);
      expect(server.urls, [_nse(d), _bse(d)]);
    });

    test('latest() passes wantedIsins on', () async {
      secrets.add(onlyBse);
      server.bytes(_nse(d), _nseZip(d));
      server.text(_bse(d), _udiff(d, 'BSE', rows: 1001));
      final files = await feed().latest(wantedIsins: {...secrets});
      expect(files, hasLength(2));
    });
  });

  group('13. dates', () {
    test('latest() uses clock.today()', () async {
      server.bytes(_nse(d), _nseZip(d));
      await feed().latest();
      expect(server.urls, [_nse(d)]);
    });

    test('onOrBefore(today + 1) → ArgumentError, zero requests', () async {
      await expectLater(
        feed().onOrBefore(d.addDays(1)),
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

    test('steps across a month and year end', () async {
      final newYear = LocalDate(2027, 1, 1);
      final eve = LocalDate(2026, 12, 31);
      server.bytes(_nse(eve), _nseZip(eve));
      final files = await feed(today: newYear).onOrBefore(newYear);
      expect(files.single.fileDate, eve);
      expect(server.urls, hasLength(2));
      expect(server.urls[0], contains('_20270101_'));
      expect(server.urls[1], contains('_20261231_'));
    });
  });

  test('an injected client is never closed', () async {
    server.status(_nse(d), 403);
    server.text(_bse(d), _udiff(d, 'BSE'));
    await feed().onOrBefore(d);
    await _failure(feed().onOrBefore(d1));
    expect(server.closed, isFalse);
  });
}
