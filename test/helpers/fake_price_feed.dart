import 'dart:async';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/price_feed.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';

/// One recorded call on a [FakePriceFeed].
typedef FakePriceFeedCall = ({
  String method,
  LocalDate? date,
  Set<String> wantedIsins,
}); // method: 'latest' | 'onOrBefore'

/// Scriptable [PriceFeed] for service tests: records every call, then asks
/// [respond].
final class FakePriceFeed implements PriceFeed {
  FakePriceFeed({required this.feedId, required this.respond});

  @override
  final String feedId;

  /// Returns the files, or throws a PriceFeedException.
  final FutureOr<List<PriceFile>> Function(FakePriceFeedCall call) respond;

  /// Every call so far, in order.
  final List<FakePriceFeedCall> calls = [];

  @override
  Future<List<PriceFile>> latest({Set<String> wantedIsins = const {}}) =>
      _record((method: 'latest', date: null, wantedIsins: _copy(wantedIsins)));

  @override
  Future<List<PriceFile>> onOrBefore(
    LocalDate date, {
    Set<String> wantedIsins = const {},
  }) => _record((
    method: 'onOrBefore',
    date: date,
    wantedIsins: _copy(wantedIsins),
  ));

  Future<List<PriceFile>> _record(FakePriceFeedCall call) async {
    calls.add(call);
    return respond(call);
  }

  static Set<String> _copy(Set<String> isins) => Set.unmodifiable(isins);
}
