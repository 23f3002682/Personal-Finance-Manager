/// Money stored as an integer number of paise (1 rupee = 100 paise).
///
/// Never use `double` for currency. Amounts in the database are always
/// non-negative with a separate debit/credit direction; signed `Money` values
/// are used for balances and deltas. Arithmetic throws [RangeError] if the
/// result cannot be stored as a signed SQLite 64-bit integer.
extension type const Money(int paise) {
  static const Money zero = Money(0);

  static final BigInt _minimum = -(BigInt.one << 63);
  static final BigInt _maximum = (BigInt.one << 63) - BigInt.one;

  static Money _fromBigInt(BigInt value) {
    if (value < _minimum || value > _maximum) {
      throw RangeError('Money exceeds the signed SQLite 64-bit range');
    }
    return Money(value.toInt());
  }

  /// Builds a value from whole rupees and an optional paise part (0-99).
  factory Money.fromRupees(int rupees, [int paise = 0]) {
    if (paise < 0 || paise > 99) {
      throw RangeError.range(paise, 0, 99, 'paise');
    }
    final fraction = BigInt.from(rupees < 0 ? -paise : paise);
    return _fromBigInt(BigInt.from(rupees) * BigInt.from(100) + fraction);
  }

  Money operator +(Money other) =>
      _fromBigInt(BigInt.from(paise) + BigInt.from(other.paise));
  Money operator -(Money other) =>
      _fromBigInt(BigInt.from(paise) - BigInt.from(other.paise));
  Money operator -() => _fromBigInt(-BigInt.from(paise));
  Money operator *(int factor) =>
      _fromBigInt(BigInt.from(paise) * BigInt.from(factor));

  bool operator <(Money other) => paise < other.paise;
  bool operator <=(Money other) => paise <= other.paise;
  bool operator >(Money other) => paise > other.paise;
  bool operator >=(Money other) => paise >= other.paise;

  bool get isZero => paise == 0;
  bool get isNegative => paise < 0;
  bool get isPositive => paise > 0;

  Money abs() => _fromBigInt(BigInt.from(paise).abs());

  int compareTo(Money other) => paise.compareTo(other.paise);

  static Money min(Money a, Money b) => a <= b ? a : b;
  static Money max(Money a, Money b) => a >= b ? a : b;
}

extension MoneyIterableX on Iterable<Money> {
  /// Sum of all amounts (zero for an empty iterable).
  ///
  /// Only the final total must fit in the signed SQLite 64-bit range, so
  /// cancellation is exact even when intermediate sums exceed that range.
  Money get total {
    var sum = BigInt.zero;
    for (final m in this) {
      sum += BigInt.from(m.paise);
    }
    return Money._fromBigInt(sum);
  }
}
