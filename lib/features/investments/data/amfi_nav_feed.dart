import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../../core/common/clock.dart';
import '../../../core/dates/local_date.dart';
import '../domain/price_feed.dart';
import '../domain/price_file.dart';
import '../parsing/amfi_nav_parser.dart';
import 'price_http.dart';

/// AMFI NAV feed (D-057 c).
final class AmfiNavFeed implements PriceFeed {
  /// Creates the feed; an injected [httpClient] is never closed.
  AmfiNavFeed({
    required Clock clock,
    http.Client? httpClient,
    Duration timeout = priceFeedTimeout,
  }) : _clock = clock,
       _httpClient = httpClient,
       _timeout = timeout;

  final Clock _clock;
  final http.Client? _httpClient;
  final Duration _timeout;

  /// https://portal.amfiindia.com/spages/NAVAll.txt
  static final Uri latestUrl = Uri.parse(
    'https://portal.amfiindia.com/spages/NAVAll.txt',
  );

  /// https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx?frmdt=DD-Mon-YYYY&todt=DD-Mon-YYYY (frmdt first)
  static Uri historyUrl(LocalDate from, LocalDate to) => Uri.parse(
    'https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx'
    '?frmdt=${amfiDateText(from)}&todt=${amfiDateText(to)}',
  );

  @override
  String get feedId => 'amfi';

  @override
  Future<List<PriceFile>> latest({Set<String> wantedIsins = const {}}) async {
    final bytes = await _fetch(latestUrl);
    final file = _parse(() => parseAmfiLatest(bytes));
    _requireValid(validatePriceFile(file, today: _clock.today()));
    return [file];
  }

  @override
  Future<List<PriceFile>> onOrBefore(
    LocalDate date, {
    Set<String> wantedIsins = const {},
  }) async {
    final today = _clock.today();
    if (date.isAfter(today)) {
      throw ArgumentError('Date is in the future.');
    }
    final from = date.addDays(-(priceLookbackDays - 1));
    final bytes = await _fetch(historyUrl(from, date));
    final file = _parse(() => parseAmfiHistory(bytes));
    _requireValid(validatePriceFile(file, today: today, from: from, to: date));
    return [latestRowPerScheme(file)];
  }

  Future<Uint8List> _fetch(Uri url) async {
    final ownsClient = _httpClient == null;
    final client = _httpClient ?? http.Client();
    try {
      return await fetchPriceBytes(client, url, timeout: _timeout);
    } finally {
      if (ownsClient) client.close();
    }
  }
}

/// Runs a parser, mapping its structural problems to feed errors.
PriceFile _parse(PriceFile Function() parse) {
  try {
    return parse();
  } on PriceFileException catch (error) {
    if (error.problem == PriceFileProblem.htmlBody) {
      throw const PriceFeedException(PriceFeedError.blocked);
    }
    throw PriceFeedException(PriceFeedError.invalid, problem: error.problem);
  }
}

void _requireValid(PriceFileProblem? problem) {
  if (problem != null) {
    throw PriceFeedException(PriceFeedError.invalid, problem: problem);
  }
}
