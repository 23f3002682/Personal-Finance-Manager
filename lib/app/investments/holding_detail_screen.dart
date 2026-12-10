import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money_format.dart';
import '../../features/investments/domain/investment_codes.dart';
import '../../features/investments/domain/models.dart';
import '../ledger_forms.dart';
import '../phase_d/phase_d_common.dart';
import '../reports/reports_providers.dart';
import 'holding_detail_providers.dart';
import 'investment_labels.dart';
import 'investments_providers.dart';
import 'links_providers.dart';
import 'txn_form_dialog.dart';
import 'valuation_form_dialog.dart';

/// One holding: its value, return, transactions and valuations, with manual
/// entry, close and delete. A debug screen; the real UI comes later.
class HoldingDetailScreen extends ConsumerWidget {
  const HoldingDetailScreen({super.key, required this.holdingId});
  final String holdingId;

  Future<bool> _confirmDelete(BuildContext context, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      ) ??
      false;

  void _refresh(ProviderContainer container) => container
    ..invalidate(holdingDetailProvider(holdingId))
    ..invalidate(investmentLinksProvider)
    ..invalidate(investmentPortfolioProvider)
    ..invalidate(reportServicesProvider);

  Future<void> _addTxn(
    BuildContext context,
    WidgetRef ref,
    HoldingDetail d,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    final input = await askTxn(
      context,
      today: d.today,
      usesUnits: d.instrument.valuationMethod.usesUnits,
    );
    if (input == null || !context.mounted) return;
    final saved = await investmentGuardedRun(
      context,
      () => services.investments.addTransaction(
        holdingId: holdingId,
        date: input.date,
        type: input.type,
        units: input.units,
        price: input.price,
        amount: input.amount,
        note: input.note,
      ),
    );
    if (saved) _refresh(container);
  }

  Future<void> _addValuation(
    BuildContext context,
    WidgetRef ref,
    HoldingDetail d,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    final input = await askValuation(context, today: d.today);
    if (input == null || !context.mounted) return;
    final saved = await investmentGuardedRun(
      context,
      () => services.investments.addValuation(
        holdingId: holdingId,
        date: input.date,
        value: input.value,
        note: input.note,
      ),
    );
    if (saved) _refresh(container);
  }

  Future<void> _deleteTxn(
    BuildContext context,
    WidgetRef ref,
    InvestmentTxn txn,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    if (!await _confirmDelete(context, 'Delete this transaction?')) return;
    if (!context.mounted) return;
    final done = await investmentGuardedRun(
      context,
      () => services.investments.deleteTransaction(txn.id),
    );
    if (done) _refresh(container);
  }

  Future<void> _unlink(
    BuildContext context,
    WidgetRef ref,
    InvestmentTxn t,
  ) async {
    final entryId = t.ledgerEntryId;
    if (entryId == null) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            content: const Text(
              'Unlink from the bank entry? Every transaction linked to that '
              'bank entry is unlinked. The bank entry itself is not changed.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Unlink'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !context.mounted) return;
    final done = await investmentGuardedRun(
      context,
      () => services.investments.unlinkLedgerEntry(entryId),
    );
    if (!done) return;
    if (context.mounted) showMessage(context, 'Unlinked.');
    _refresh(container);
  }

  Future<void> _deleteValuation(
    BuildContext context,
    WidgetRef ref,
    Valuation valuation,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    if (!await _confirmDelete(context, 'Delete this valuation?')) return;
    if (!context.mounted) return;
    final done = await investmentGuardedRun(
      context,
      () => services.investments.deleteValuation(valuation.id),
    );
    if (done) _refresh(container);
  }

  Future<void> _close(
    BuildContext context,
    WidgetRef ref,
    HoldingDetail d,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    final text = await askText(
      context,
      title: 'Close holding',
      label: 'Closed on (YYYY-MM-DD)',
      initial: '${d.today}',
    );
    if (text == null || !context.mounted) return;
    final date = LocalDate.tryParse(text.trim());
    if (date == null) {
      showMessage(context, 'Use YYYY-MM-DD.');
      return;
    }
    final h = d.holding;
    final done = await investmentGuardedRun(
      context,
      () => services.investments.updateHolding(
        Holding(
          id: h.id,
          instrumentId: h.instrumentId,
          accountRef: h.accountRef,
          openedOn: h.openedOn,
          closedOn: date,
          rateBp: h.rateBp,
          compounding: h.compounding,
          payout: h.payout,
          maturityDate: h.maturityDate,
        ),
      ),
    );
    if (done) _refresh(container);
  }

  Future<void> _deleteHolding(BuildContext context, WidgetRef ref) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final services = await ref.read(investmentServicesProvider.future);
    if (!context.mounted) return;
    if (!await _confirmDelete(context, 'Delete this holding?')) return;
    if (!context.mounted) return;
    final done = await investmentGuardedRun(
      context,
      () => services.investments.deleteHolding(holdingId),
    );
    if (!done) return;
    container
      ..invalidate(investmentPortfolioProvider)
      ..invalidate(reportServicesProvider);
    if (context.mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(holdingDetailProvider(holdingId));
    return Scaffold(
      appBar: AppBar(title: Text(detail.value?.instrument.name ?? 'Holding')),
      body: asyncView(
        detail,
        (d) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ..._header(d),
            const SectionTitle('Value'),
            ..._valueLines(d),
            const SectionTitle('Transactions'),
            if (d.txns.isEmpty) const Text('No transactions yet.'),
            for (final t in d.txns) _txnTile(context, ref, t),
            if (_isManual(d)) ...[
              const SectionTitle('Valuations'),
              if (d.valuations.isEmpty) const Text('No valuations yet.'),
              for (final v in d.valuations) _valuationTile(context, ref, v),
            ],
            const SizedBox(height: 16),
            _buttons(context, ref, d),
          ],
        ),
      ),
    );
  }

  bool _isManual(HoldingDetail d) =>
      d.instrument.valuationMethod == ValuationMethod.manual;

  List<Widget> _header(HoldingDetail d) {
    final h = d.holding;
    final terms = termsLine(h);
    final masked = h.maskedAccountRef;
    final closed = h.closedOn;
    final maturity = h.maturityDate;
    return [
      Text('Category: ${d.category?.name ?? d.instrument.categoryId}'),
      if (masked.isNotEmpty) Text('Account: $masked'),
      Text('Opened ${h.openedOn}${closed == null ? '' : ' · closed $closed'}'),
      if (terms != null) Text(terms),
      if (maturity != null) Text('Maturity $maturity'),
    ];
  }

  List<Widget> _valueLines(HoldingDetail d) {
    final units = d.units;
    final lines = investedGainLines(
      invested: d.invested,
      gain: d.gain,
      returnBp: d.absoluteReturnBp,
      paidIn: d.paidIn,
    );
    final gainLine = lines.gain;
    final badges = valueBadges(d.value);
    return [
      Text(valueLine(d.value)),
      if (badges.isNotEmpty)
        Wrap(
          spacing: 4,
          children: [for (final b in badges) Chip(label: Text(b))],
        ),
      if (units != null) Text('Units held: ${units.toDecimalString()}'),
      Text(lines.invested),
      if (gainLine != null) Text(gainLine),
      Text(xirrLine(d.xirr)),
    ];
  }

  Widget _txnTile(BuildContext context, WidgetRef ref, InvestmentTxn t) {
    final linked = t.ledgerEntryId != null;
    final subtitle = linked
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (t.note.isNotEmpty) Text(t.note),
              Chip(
                key: ValueKey('linked-${t.id}'),
                avatar: const Icon(Icons.link, size: 16),
                label: const Text('Linked'),
              ),
            ],
          )
        : (t.note.isEmpty ? null : Text(t.note));
    final trailing = linked
        ? IconButton(
            tooltip: 'Unlink from bank entry',
            icon: const Icon(Icons.link_off),
            onPressed: () => _unlink(context, ref, t),
          )
        : (t.source == TxnSource.cas
              ? null
              : IconButton(
                  tooltip: 'Delete transaction',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteTxn(context, ref, t),
                ));
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(txnLine(t)),
      subtitle: subtitle,
      trailing: trailing,
    );
  }

  Widget _valuationTile(BuildContext context, WidgetRef ref, Valuation v) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('${v.date} · ${MoneyFormat.format(v.value)}'),
        subtitle: v.note.isEmpty ? null : Text(v.note),
        trailing: IconButton(
          tooltip: 'Delete valuation',
          icon: const Icon(Icons.delete_outline),
          onPressed: () => _deleteValuation(context, ref, v),
        ),
      );

  Widget _buttons(BuildContext context, WidgetRef ref, HoldingDetail d) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      FilledButton.icon(
        onPressed: () => _addTxn(context, ref, d),
        icon: const Icon(Icons.add),
        label: const Text('Add transaction'),
      ),
      if (_isManual(d))
        FilledButton.icon(
          onPressed: () => _addValuation(context, ref, d),
          icon: const Icon(Icons.add),
          label: const Text('Add valuation'),
        ),
      if (d.holding.closedOn == null)
        OutlinedButton(
          onPressed: () => _close(context, ref, d),
          child: const Text('Close holding'),
        ),
      OutlinedButton(
        onPressed: () => _deleteHolding(context, ref),
        child: const Text('Delete holding'),
      ),
    ],
  );
}
