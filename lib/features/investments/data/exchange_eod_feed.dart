import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../domain/investment_codes.dart';
import '../domain/price_feed.dart';
import '../domain/price_file.dart';
import '../parsing/exchange_eod_parser.dart';
import 'price_http.dart';

/// NSE primary, BSE fallback UDiFF end-of-day feed (D-057 a, b).
final class ExchangeEodFeed implements PriceFeed {
  /// Creates the feed; an injected [httpClient] is never closed.
  ExchangeEodFeed({
    required Clock clock,
    http.Client? httpClient,
    Duration timeout = priceFeedTimeout,
  }) : _clock = clock,
       _httpClient = httpClient,
       _timeout = timeout;

  final Clock _clock;
  final http.Client? _httpClient;
  final Duration _timeout;

  /// https://nsearchives.nseindia.com/content/cm/BhavCopy_NSE_CM_0_0_0_YYYYMMDD_F_0000.csv.zip
  static Uri nseUrl(LocalDate date) => Uri.parse(
    'https://nsearchives.nseindia.com/content/cm/'
    'BhavCopy_NSE_CM_0_0_0_${_compact(date)}_F_0000.csv.zip',
  );

  /// https://www.bseindia.com/download/BhavCopy/Equity/BhavCopy_BSE_CM_0_0_0_YYYYMMDD_F_0000.CSV
  static Uri bseUrl(LocalDate date) => Uri.parse(
    'https://www.bseindia.com/download/BhavCopy/Equity/'
    'BhavCopy_BSE_CM_0_0_0_${_compact(date)}_F_0000.CSV',
  );

  @override
  String get feedId => 'exchange';

  @override
  Future<List<PriceFile>> latest({Set<String> wantedIsins = const {}}) =>
      onOrBefore(_clock.today(), wantedIsins: wantedIsins);

  @override
  Future<List<PriceFile>> onOrBefore(
    LocalDate date, {
    Set<String> wantedIsins = const {},
  }) async {
    final today = _clock.today();
    if (date.isAfter(today)) {
      throw ArgumentError('Date is in the future.');
    }
    final ownsClient = _httpClient == null;
    final client = _httpClient ?? http.Client();
    try {
      return await _stepBack(_Day(client, today, _timeout), date, wantedIsins);
    } finally {
      if (ownsClient) client.close();
    }
  }

  Future<List<PriceFile>> _stepBack(
    _Day day,
    LocalDate date,
    Set<String> wantedIsins,
  ) async {
    var useBse = false;
    for (var i = 0; i < priceLookbackDays; i++) {
      final d = date.addDays(-i);
      if (!useBse) {
        try {
          final nse = await day.nse(d);
          return [nse, ...await _supplement(day, d, nse, wantedIsins)];
        } on PriceFeedException catch (error) {
          switch (error.code) {
            case PriceFeedError.notFound:
              continue; // A holiday; BSE is not asked.
            case PriceFeedError.blocked:
            case PriceFeedError.timeout:
            case PriceFeedError.offline:
            case PriceFeedError.server:
              useBse = true; // BSE only from here on, starting with this d.
            case PriceFeedError.tooLarge:
            case PriceFeedError.badResponse:
            case PriceFeedError.invalid:
              rethrow; // D-057 a falls back only on the four above.
          }
        }
      }
      try {
        return [await day.bse(d)];
      } on PriceFeedException catch (error) {
        if (error.code == PriceFeedError.notFound) continue;
        rethrow;
      }
    }
    throw const PriceFeedException(PriceFeedError.notFound);
  }

  /// BSE rows for the wanted ISINs missing from [nse] on the same [d];
  /// best effort, so any failure gives none.
  Future<List<PriceFile>> _supplement(
    _Day day,
    LocalDate d,
    PriceFile nse,
    Set<String> wantedIsins,
  ) async {
    final present = {for (final row in nse.rows) row.isin};
    final missing = wantedIsins.difference(present);
    if (missing.isEmpty) return const [];
    final PriceFile bse;
    try {
      bse = await day.bse(d);
    } on PriceFeedException {
      return const [];
    }
    final kept = bse.retainWhere((row) => missing.contains(row.isin));
    return kept.rows.isEmpty ? const [] : [kept];
  }
}

/// Downloads and validates one exchange day with a shared client.
final class _Day {
  _Day(this.client, this.today, this.timeout);

  final http.Client client;
  final LocalDate today;
  final Duration timeout;

  Future<PriceFile> nse(LocalDate d) async {
    final bytes = await fetchPriceBytes(
      client,
      ExchangeEodFeed.nseUrl(d),
      timeout: timeout,
    );
    if (_firstNonWhitespaceIsAngle(bytes)) {
      throw const PriceFeedException(PriceFeedError.blocked);
    }
    if (!_hasZipSignature(bytes)) {
      throw const PriceFeedException(PriceFeedError.badResponse);
    }
    final csv = _singleCsv(bytes);
    final PriceFile file;
    try {
      file = parseExchangeEod(csv, source: PriceSource.nse);
    } on PriceFileException catch (error) {
      if (error.problem == PriceFileProblem.htmlBody) {
        throw const PriceFeedException(PriceFeedError.blocked);
      }
      throw PriceFeedException(PriceFeedError.invalid, problem: error.problem);
    }
    return _validated(file, d);
  }

  Future<PriceFile> bse(LocalDate d) async {
    final bytes = await fetchPriceBytes(
      client,
      ExchangeEodFeed.bseUrl(d),
      timeout: timeout,
    );
    final PriceFile file;
    try {
      file = parseExchangeEod(bytes, source: PriceSource.bse);
    } on PriceFileException {
      // BSE answers a non-trading day with HTTP 200 and its home page
      // (D-057 b), so every structural problem means "no file that day".
      throw const PriceFeedException(PriceFeedError.notFound);
    }
    return _validated(file, d);
  }

  PriceFile _validated(PriceFile file, LocalDate d) {
    final problem = validatePriceFile(file, today: today, from: d, to: d);
    if (problem != null) {
      throw PriceFeedException(PriceFeedError.invalid, problem: problem);
    }
    return file;
  }
}

String _compact(LocalDate date) =>
    '${date.year.toString().padLeft(4, '0')}'
    '${date.month.toString().padLeft(2, '0')}'
    '${date.day.toString().padLeft(2, '0')}';

bool _firstNonWhitespaceIsAngle(Uint8List bytes) {
  var i = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    i = 3;
  }
  for (; i < bytes.length; i++) {
    final byte = bytes[i];
    // Space, tab, LF, VT, FF, CR.
    if (byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)) continue;
    return byte == 0x3C; // '<'
  }
  return false;
}

bool _hasZipSignature(Uint8List bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x50 &&
    bytes[1] == 0x4B &&
    bytes[2] == 0x03 &&
    bytes[3] == 0x04;

const _badArchive = PriceFeedException(
  PriceFeedError.invalid,
  problem: PriceFileProblem.badArchive,
);
const _tooLarge = PriceFeedException(PriceFeedError.tooLarge);

bool _isUnixSymlink(ZipFileHeader header) =>
    (header.versionMadeBy >> 8) == 3 &&
    ((header.externalFileAttributes >> 16) & 0xf000) == 0xa000;

bool _isZipDirectory(ZipFileHeader header) =>
    header.filename.endsWith('/') || header.filename.endsWith('\\');

/// The bytes of the one `.csv` file entry, read under the size cap.
Uint8List _singleCsv(Uint8List zipBytes) {
  final directory = ZipDirectory();
  try {
    directory.read(InputMemoryStream(zipBytes));
  } on Object {
    throw _badArchive;
  }
  if (directory.filePosition < 0 || directory.fileHeaders.isEmpty) {
    throw _badArchive;
  }
  final fileHeaders = <ZipFileHeader>[];
  for (final header in directory.fileHeaders) {
    if (_isUnixSymlink(header)) throw _badArchive;
    if (_isZipDirectory(header)) continue;
    fileHeaders.add(header);
  }
  if (fileHeaders.length != 1) throw _badArchive;
  final header = fileHeaders.single;
  if (!header.filename.toLowerCase().endsWith('.csv')) throw _badArchive;

  final zipFile = header.file;
  if (zipFile == null || zipFile.filename.isEmpty) throw _badArchive;
  if ((header.generalPurposeBitFlag & 0x01) != 0 ||
      (zipFile.flags & 0x01) != 0) {
    throw _badArchive;
  }
  final method = header.compressionMethod;
  if (method != ZipFile.zipCompressionStore &&
      method != ZipFile.zipCompressionDeflate) {
    throw _badArchive;
  }
  if ((method == ZipFile.zipCompressionStore &&
          zipFile.compressionMethod != CompressionType.none) ||
      (method == ZipFile.zipCompressionDeflate &&
          zipFile.compressionMethod != CompressionType.deflate)) {
    throw _badArchive;
  }
  if (header.uncompressedSize < 0 ||
      header.uncompressedSize > maxPriceFileBytes ||
      zipFile.uncompressedSize < 0 ||
      zipFile.uncompressedSize > maxPriceFileBytes) {
    throw _tooLarge;
  }

  final raw = zipFile.getStream(decompress: false);
  if (method == ZipFile.zipCompressionStore) {
    if (raw.length > maxPriceFileBytes) throw _tooLarge;
    final bytes = raw.toUint8List();
    if (bytes.length > maxPriceFileBytes) throw _tooLarge;
    return bytes;
  }

  // The declared size may lie, so raw deflate output is capped synchronously
  // chunk-by-chunk before reading further compressed bytes.
  const chunkSize = 4096;
  final output = _CappedChunkSink(maxPriceFileBytes);
  try {
    final decoder = ZLibCodec(raw: true).decoder.startChunkedConversion(output);
    while (!raw.isEOS) {
      final chunk = raw.readBytes(chunkSize).toUint8List();
      if (chunk.isEmpty) break;
      decoder.add(chunk);
    }
    decoder.close();
  } on PriceFeedException {
    rethrow;
  } on Object {
    throw _badArchive;
  }
  return output.takeBytes();
}

/// A chunked sink that throws [_tooLarge] synchronously past [_maxBytes].
final class _CappedChunkSink implements ChunkedConversionSink<List<int>> {
  _CappedChunkSink(this._maxBytes);

  final int _maxBytes;
  final BytesBuilder _bytes = BytesBuilder(copy: false);
  var _total = 0;

  @override
  void add(List<int> chunk) {
    _total += chunk.length;
    if (_total > _maxBytes) throw _tooLarge;
    _bytes.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _bytes.takeBytes();
}
