/// Row ↔ model mapping for the investment tables (TASK-071). Library-level
/// functions so the repository stays short. No I/O.
library;

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../../core/money/quantity.dart';
import '../domain/investment_codes.dart';
import '../domain/models.dart';

/// Builds a category model from its row.
InstrumentCategory categoryFromRow(InstrumentCategoryRow row) =>
    InstrumentCategory(
      id: row.id,
      name: row.name,
      assetClass: AssetClass.fromWire(row.assetClass),
      archived: row.archived,
    );

/// Builds an instrument model from its row.
Instrument instrumentFromRow(InstrumentRow row) => Instrument(
  id: row.id,
  categoryId: row.categoryId,
  name: row.name,
  isin: row.isin,
  amfiCode: row.amfiCode,
  symbol: row.symbol,
  valuationMethod: ValuationMethod.fromWire(row.valuationMethod),
  archived: row.archived,
);

/// Builds a holding model from its row.
Holding holdingFromRow(HoldingRow row) {
  final closedOn = row.closedOn;
  final maturityDate = row.maturityDate;
  final compounding = row.compounding;
  final payout = row.payout;
  return Holding(
    id: row.id,
    instrumentId: row.instrumentId,
    accountRef: row.accountRef,
    openedOn: LocalDate.parse(row.openedOn),
    closedOn: closedOn == null ? null : LocalDate.parse(closedOn),
    rateBp: row.rateBp,
    compounding: compounding == null ? null : Compounding.fromWire(compounding),
    payout: payout == null ? null : FdPayout.fromWire(payout),
    maturityDate: maturityDate == null ? null : LocalDate.parse(maturityDate),
  );
}

/// Builds a transaction model from its row.
InvestmentTxn txnFromRow(InvestmentTxnRow row) {
  final units = row.unitsMicro;
  final price = row.priceMicro;
  final amount = row.amountPaise;
  return InvestmentTxn(
    id: row.id,
    holdingId: row.holdingId,
    date: LocalDate.parse(row.date),
    type: InvestmentTxnType.fromWire(row.type),
    units: units == null ? null : Units(units),
    price: price == null ? null : UnitPrice(price),
    amount: amount == null ? null : Money(amount),
    source: TxnSource.fromWire(row.source),
    casBatchId: row.casBatchId,
    ledgerEntryId: row.ledgerEntryId,
    note: row.note,
  );
}

/// Builds a valuation model from its row.
Valuation valuationFromRow(ValuationRow row) => Valuation(
  id: row.id,
  holdingId: row.holdingId,
  date: LocalDate.parse(row.date),
  value: Money(row.valuePaise),
  note: row.note,
);
