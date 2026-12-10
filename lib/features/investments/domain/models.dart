/// Phase E value types. Each constructor refuses what the SQL schema refuses
/// (method-independent parts; TASK-069 §2) with an [InvestmentException].
/// Pure Dart: no Flutter, Drift or I/O.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import 'investment_codes.dart';
import 'investment_errors.dart';

// Longest holding account reference, in runes (SQLite length()); TASK-069 §2.
const int _maxAccountRefRunes = 40;

final RegExp _isinShape = RegExp(r'^[A-Z]{2}[A-Z0-9]{9}[0-9]$');
final RegExp _amfiShape = RegExp(r'^[0-9]{1,10}$');

void _requireId(String id) {
  if (id.trim().isEmpty) {
    throw const InvestmentException(InvestmentProblem.blankId);
  }
}

String _requireName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    throw const InvestmentException(InvestmentProblem.blankName);
  }
  return trimmed;
}

/// A user-visible group of instruments with a broad asset class.
final class InstrumentCategory {
  InstrumentCategory({
    required this.id,
    required String name,
    required this.assetClass,
    this.archived = false,
  }) : name = name.trim() {
    _requireId(id);
    _requireName(name);
  }

  final String id;

  /// Trimmed; never empty.
  final String name;
  final AssetClass assetClass;
  final bool archived;
}

/// Something that can be held: a fund, share, deposit, loan or other asset.
final class Instrument {
  Instrument({
    required this.id,
    required this.categoryId,
    required String name,
    this.isin,
    this.amfiCode,
    this.symbol,
    required this.valuationMethod,
    this.archived = false,
  }) : name = name.trim() {
    _requireId(id);
    _requireId(categoryId);
    _requireName(name);
    final isin = this.isin;
    if (isin != null && !_isinShape.hasMatch(isin)) {
      throw const InvestmentException(InvestmentProblem.invalidIsin);
    }
    final amfiCode = this.amfiCode;
    if (amfiCode != null && !_amfiShape.hasMatch(amfiCode)) {
      throw const InvestmentException(InvestmentProblem.invalidAmfiCode);
    }
    final symbol = this.symbol;
    if (symbol != null && (symbol.isEmpty || symbol != symbol.trim())) {
      throw const InvestmentException(InvestmentProblem.invalidSymbol);
    }
  }

  final String id;
  final String categoryId;

  /// Trimmed; never empty.
  final String name;

  /// Shape-checked only (no check digit).
  final String? isin;
  final String? amfiCode;
  final String? symbol;
  final ValuationMethod valuationMethod;
  final bool archived;
}

/// One position in an instrument under one account reference.
final class Holding {
  Holding({
    required this.id,
    required this.instrumentId,
    required this.accountRef,
    required this.openedOn,
    this.closedOn,
    this.rateBp,
    this.compounding,
    this.payout,
    this.maturityDate,
  }) {
    _requireId(id);
    _requireId(instrumentId);
    if (accountRef != accountRef.trim() ||
        accountRef.runes.length > _maxAccountRefRunes) {
      throw const InvestmentException(InvestmentProblem.invalidAccountRef);
    }
    final closedOn = this.closedOn;
    if (closedOn != null && closedOn.isBefore(openedOn)) {
      throw const InvestmentException(InvestmentProblem.closedBeforeOpened);
    }
    final maturityDate = this.maturityDate;
    if (maturityDate != null && !maturityDate.isAfter(openedOn)) {
      throw const InvestmentException(InvestmentProblem.maturityNotAfterOpened);
    }
    final rateBp = this.rateBp;
    final anyTerms = rateBp != null || compounding != null || payout != null;
    final allTerms = rateBp != null && compounding != null && payout != null;
    if (anyTerms && !allTerms) {
      throw const InvestmentException(
        InvestmentProblem.invalidTerms,
        terms: HoldingTermsProblem.partialTerms,
      );
    }
    if (rateBp != null && (rateBp < 1 || rateBp > 10000)) {
      throw const InvestmentException(
        InvestmentProblem.invalidTerms,
        terms: HoldingTermsProblem.rateOutOfRange,
      );
    }
    // Method-dependent term rules are in checkHoldingRecords.
  }

  final String id;
  final String instrumentId;

  /// Folio, demat id or deposit number; '' = none. Sensitive (D-055 h).
  final String accountRef;
  final LocalDate openedOn;
  final LocalDate? closedOn;

  /// Interest rate in basis points (1–10000), with [compounding] and [payout].
  final int? rateBp;
  final Compounding? compounding;
  final FdPayout? payout;

  /// Independent of the three terms (D-055 c).
  final LocalDate? maturityDate;

  /// Whether the holding has interest terms.
  bool get hasTerms => rateBp != null;

  /// The reference for display (D-055 h): '' → ''; <= 4 runes → unchanged; else '••••' + last 4 runes.
  String get maskedAccountRef {
    final runes = accountRef.runes.toList();
    if (runes.length <= 4) return accountRef;
    return '••••${String.fromCharCodes(runes.sublist(runes.length - 4))}';
  }
}

/// One dated investment transaction of a holding.
final class InvestmentTxn {
  InvestmentTxn({
    required this.id,
    required this.holdingId,
    required this.date,
    required this.type,
    this.units,
    this.price,
    this.amount,
    required this.source,
    this.casBatchId,
    this.ledgerEntryId,
    this.note = '',
  }) {
    _requireId(id);
    _requireId(holdingId);
    final units = this.units;
    if (units != null && !units.isPositive) {
      throw _shape(TxnShapeProblem.unitsNotPositive);
    }
    final price = this.price;
    if (price != null && price.micro <= 0) {
      throw _shape(TxnShapeProblem.priceNotPositive);
    }
    if (price != null && units == null) {
      throw _shape(TxnShapeProblem.priceNotAllowed);
    }
    final amount = this.amount;
    if (amount != null && amount.isNegative) {
      throw _shape(TxnShapeProblem.amountNegative);
    }
    final casBatchId = this.casBatchId;
    if ((source == TxnSource.cas) != (casBatchId != null)) {
      throw const InvestmentException(InvestmentProblem.invalidSource);
    }
    if (casBatchId != null) _requireId(casBatchId);
    final ledgerEntryId = this.ledgerEntryId;
    if (ledgerEntryId != null) _requireId(ledgerEntryId);
  }

  InvestmentException _shape(TxnShapeProblem shape) => InvestmentException(
    InvestmentProblem.invalidTxnShape,
    shape: shape,
    date: date,
  );

  final String id;
  final String holdingId;
  final LocalDate date;
  final InvestmentTxnType type;

  /// Always positive when set; the type gives the sign.
  final Units? units;
  final UnitPrice? price;

  /// Never negative when set; the type gives the direction.
  final Money? amount;
  final TxnSource source;

  /// Set exactly when [source] is cas.
  final String? casBatchId;
  final String? ledgerEntryId;

  /// Free user text, stored as given.
  final String note;
}

/// A user-entered value of a manually valued holding on a date.
final class Valuation {
  Valuation({
    required this.id,
    required this.holdingId,
    required this.date,
    required this.value,
    this.note = '',
  }) {
    _requireId(id);
    _requireId(holdingId);
    if (value.isNegative) {
      throw const InvestmentException(InvestmentProblem.negativeValue);
    }
  }

  final String id;
  final String holdingId;
  final LocalDate date;
  final Money value;

  /// Free user text, stored as given.
  final String note;
}
