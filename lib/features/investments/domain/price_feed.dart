import '../../../core/dates/local_date.dart';
import 'price_file.dart';

/// Looks back over date, date − 1, …, date − 6 (D-057 b/c).
const int priceLookbackDays = 7;

/// Why a download produced no usable file. Codes only.
enum PriceFeedError {
  offline,
  timeout,
  blocked,
  tooLarge,
  notFound,
  server,
  badResponse,
  invalid,
}

/// Thrown by a [PriceFeed]; carries a code (and a file problem for
/// [PriceFeedError.invalid]), never a URL, header or body.
final class PriceFeedException implements Exception {
  const PriceFeedException(this.code, {this.problem});

  final PriceFeedError code;

  /// Set only when [code] is [PriceFeedError.invalid].
  final PriceFileProblem? problem;

  @override
  String toString() => problem == null
      ? 'PriceFeedException(${code.name})'
      : 'PriceFeedException(${code.name}: ${problem!.name})';
}

/// A source of end-of-day bulk price files (design §8.2, amended: returns a
/// list, takes local ISIN hints).
abstract interface class PriceFeed {
  /// 'amfi' or 'exchange'.
  String get feedId;

  /// Newest validated file(s); never empty. Throws [PriceFeedException].
  Future<List<PriceFile>> latest({Set<String> wantedIsins = const {}});

  /// Validated file(s) dated on or before [date] (looking back
  /// [priceLookbackDays]); never empty. [date] after the clock's today →
  /// ArgumentError('Date is in the future.'). Throws [PriceFeedException].
  Future<List<PriceFile>> onOrBefore(
    LocalDate date, {
    Set<String> wantedIsins = const {},
  });
}
