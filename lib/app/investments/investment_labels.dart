/// Pure text helpers of the investments debug UI. No Flutter import.
library;

import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../core/money/quantity.dart';
import '../../features/investments/domain/investment_codes.dart';
import '../../features/investments/domain/link_suggestions.dart';
import '../../features/investments/domain/models.dart';
import '../../features/investments/domain/valuation.dart';
import '../../features/investments/domain/xirr.dart';
import '../../features/personal/domain/models.dart';

/// How a value was obtained, in words.
String basisLabel(ValueBasis basis) => switch (basis) {
  ValueBasis.nav => 'NAV',
  ValueBasis.price => 'market price',
  ValueBasis.manual => 'manual valuation',
  ValueBasis.accrual => 'accrual estimate',
  ValueBasis.principal => 'principal',
  ValueBasis.lastTransaction => 'last transaction',
  ValueBasis.unknown => 'unknown',
  ValueBasis.notHeld => 'not held',
};

/// One line for a holding's value: the amount with its as-of date and basis.
/// An unknown value is never shown as an amount.
String valueLine(HoldingValue v) {
  if (v.basis == ValueBasis.notHeld) return 'Not held';
  final value = v.value;
  if (value == null) return 'Value unknown';
  final asOf = v.asOf == null ? 'no as-of date' : 'as of ${v.asOf}';
  return '${MoneyFormat.format(value)} · $asOf · ${basisLabel(v.basis)}';
}

/// Badges of a value, in a fixed order.
List<String> valueBadges(HoldingValue v) => [
  if (v.stale) 'Stale',
  if (v.estimate) 'Estimate',
  if (v.pastMaturity) 'Maturity passed',
];

final RegExp _rateShape = RegExp(r'^\d{1,3}(\.\d{1,2})?$');

/// A percentage such as `7.25` in basis points (725), or null when it is not
/// up to three digits with at most two decimals. The range stays the
/// repository's rule.
int? parseRateBp(String text) {
  final trimmed = text.trim();
  if (!_rateShape.hasMatch(trimmed)) return null;
  final parts = trimmed.split('.');
  final fraction = parts.length == 1 ? '00' : parts[1].padRight(2, '0');
  return int.parse(parts[0]) * 100 + int.parse(fraction);
}

/// Basis points as a percentage: 725 → `7.25%`.
String formatBp(int bp) {
  final abs = bp.abs();
  final sign = bp < 0 ? '-' : '';
  return '$sign${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}%';
}

/// The Invested and Gain lines of a holding (INV-1). The return % is over all
/// money paid in, while Invested is net of money received back; when the two
/// differ both lines name their base, so the figures can be checked by hand.
({String invested, String? gain}) investedGainLines({
  required Money? invested,
  required Money? gain,
  required int? returnBp,
  required Money? paidIn,
}) {
  if (invested == null) {
    return (invested: 'Invested: not available (cost unknown)', gain: null);
  }
  final net = paidIn != null && paidIn.compareTo(invested) != 0;
  final investedLine = net
      ? 'Net invested ${MoneyFormat.format(invested)} '
            '(paid in less money received back)'
      : 'Invested ${MoneyFormat.format(invested)}';
  if (gain == null) return (invested: investedLine, gain: null);
  final percent = returnBp == null
      ? ''
      : net
      ? ' (${formatBp(returnBp)} of ${MoneyFormat.format(paidIn)} paid in)'
      : ' (${formatBp(returnBp)})';
  return (
    invested: investedLine,
    gain: 'Gain ${MoneyFormat.format(gain)}$percent',
  );
}

/// `YYYY-MM-DD HH:MM UTC`.
String formatUtc(DateTime time) {
  final t = time.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)} UTC';
}

/// Name of a price feed for the screen.
String feedLabel(String feedId) => switch (feedId) {
  'amfi' => 'Mutual funds (AMFI)',
  'exchange' => 'Stocks and ETFs (NSE/BSE)',
  _ => feedId,
};

/// A unit price in rupees with at least two decimals.
String priceText(UnitPrice p) => '₹${p.toDecimalString(minFractionDigits: 2)}';

/// One line for an XIRR result: the rate, or why there is none.
String xirrLine(XirrResult r) => switch (r) {
  XirrRate(:final basisPoints, :final shortPeriod) =>
    'XIRR ${formatBp(basisPoints)}'
        '${shortPeriod ? ' (annualised; held under a year)' : ''}',
  XirrNotAvailable(:final reason) =>
    'XIRR not available (${switch (reason) {
      XirrReason.noFlows => 'no cash flows',
      XirrReason.sameSign => 'money only went one way',
      XirrReason.singleDate => 'all on one date',
      XirrReason.costUnknown => 'cost unknown',
      XirrReason.valueUnknown => 'value unknown',
      XirrReason.notConverged => 'could not be calculated',
    }})',
};

/// One line for a transaction, parts joined by ` · `.
String txnLine(InvestmentTxn t) {
  final units = t.units;
  final price = t.price;
  final amount = t.amount;
  return [
    '${t.date}',
    t.type.wire,
    if (units != null) '${units.toDecimalString()} units',
    if (price != null) '@ ${priceText(price)}',
    if (amount != null) MoneyFormat.format(amount),
    if (t.type == InvestmentTxnType.opening && amount == null) 'cost unknown',
    if (t.source == TxnSource.cas) 'imported',
  ].join(' · ');
}

/// The interest terms of a holding in words, or null when it has none.
String? termsLine(Holding h) {
  final rateBp = h.rateBp;
  if (rateBp == null) return null;
  final compounding = h.compounding;
  final payout = h.payout;
  return [
    'Rate ${formatBp(rateBp)}',
    if (compounding != null) compounding.wire,
    if (payout != null) payout.wire,
  ].join(' · ');
}

/// Direction of a bank entry in plain words.
String directionWord(EntryDirection d) => switch (d) {
  EntryDirection.debit => 'paid',
  EntryDirection.credit => 'received',
};

/// Holding display name with its masked reference when present.
String holdingLabel(Instrument instrument, Holding holding) {
  final masked = holding.maskedAccountRef;
  return masked.isEmpty ? instrument.name : '${instrument.name} · $masked';
}

/// One-line summary of a ledger entry with its account name.
String entryLine(LedgerTransaction e, String accountName) =>
    '${e.date} · ${MoneyFormat.format(e.amount)} ${directionWord(e.direction)}'
    ' · $accountName';

/// Merchant when non-blank, else trimmed narration when non-empty, else null.
String? entryDetail(LedgerTransaction e) {
  final merchant = e.merchant;
  if (merchant != null && merchant.trim().isNotEmpty) return merchant;
  final narration = e.narration.trim();
  return narration.isEmpty ? null : narration;
}

/// One-line summary of a suggested link group.
String suggestionLine(LinkSuggestion s) =>
    '${s.date} · ${MoneyFormat.format(s.amount)} ${directionWord(s.direction)}'
    '${s.kind == TransactionKind.income ? ' · income' : ''}';
