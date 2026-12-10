part of 'import_review_screen.dart';

extension _ReviewRow on _ImportReviewScreenState {
  Widget _rowCard(
    ParsedRow row,
    RowDecision dec,
    bool staged,
    ImportSuggestions sug,
    OverviewSnapshot snap,
  ) {
    final dupId = sug.duplicates[row.ordinal],
        manualIds = sug.manualMatches[row.ordinal] ?? const <String>[],
        pair = sug.pairs.where((p) => p.ordinal == row.ordinal).firstOrNull;
    final dt = dec.correction?.date ?? row.date,
        amt = dec.correction?.amount ?? row.amount,
        dir = dec.correction?.direction ?? row.direction;
    final kinds = _allowedKinds(dir),
        selKind = kinds.contains(dec.kind)
            ? dec.kind
            : TransactionKind.unclassified;
    final cats = [
      for (final c in snap.categories)
        if ((!c.archived || c.id == dec.categoryId) &&
            categoryFitsKind(c, selKind))
          c,
    ];
    void save(RowDecision next) => _runBusy(
      () => ref
          .read(importActionsProvider)
          .setDecision(widget.batchId, row.ordinal, next),
      'Could not save row decision.',
    );
    return _card([
      Row(
        children: [
          Expanded(
            child: Text(
              '${dt?.toIso() ?? 'No date'} · ${amt == null ? '—' : MoneyFormat.format(amt)} · ${dir?.name ?? '—'}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          if (staged)
            _actionMenu(
              dec,
              dupId,
              manualIds,
              snap,
              save,
              _scheduleItems(
                dec,
                sug.scheduleOptions[row.ordinal] ?? const [],
                save,
              ),
            ),
        ],
      ),
      Text(row.narration),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (dupId != null) const Chip(label: Text('Duplicate')),
          if (manualIds.isNotEmpty) const Chip(label: Text('Manual match')),
          for (final i in row.issues) Chip(label: Text(i.code)),
        ],
      ),
      ..._ruleCaptions(dec, sug.ruleHints[row.ordinal], sug.ruleNames, snap),
      ..._scheduleCaptions(dec, sug.scheduleNames),
      if (staged && dec.action == RowAction.create) ...[
        if (dec.movement != null)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Linked to ${snap.accountName(dec.movement!.counterAccountId)} (${kindLabel(dec.movement!.kind)})',
              ),
              TextButton(
                onPressed: () => save(
                  RowDecision(
                    action: RowAction.create,
                    correction: dec.correction,
                  ),
                ),
                child: const Text('Unlink'),
              ),
            ],
          )
        else ...[
          _drop<TransactionKind>(
            ValueKey('kind-${row.ordinal}-$selKind'),
            'Kind',
            selKind,
            [for (final k in kinds) (k, kindLabel(k))],
            (next) {
              if (next == null) return;
              final keep =
                  next != TransactionKind.investment &&
                  dec.categoryId != null &&
                  snap.categories.any(
                    (c) => c.id == dec.categoryId && categoryFitsKind(c, next),
                  );
              save(
                RowDecision(
                  action: RowAction.create,
                  kind: next,
                  categoryId: keep ? dec.categoryId : null,
                  merchant: dec.merchant,
                  incomeSourceId: next == TransactionKind.income
                      ? dec.incomeSourceId
                      : null,
                  correction: dec.correction,
                  // Reclassifying keeps the schedule match (Lead, TASK-053).
                  scheduleId: dec.scheduleId,
                  scheduleMonth: dec.scheduleMonth,
                ),
              );
            },
          ),
          if (selKind != TransactionKind.investment)
            _drop<String>(
              ValueKey('cat-${row.ordinal}-$selKind-${dec.categoryId}'),
              'Category',
              cats.any((c) => c.id == dec.categoryId) ? dec.categoryId! : '',
              [
                ('', 'Uncategorized'),
                for (final c in cats) (c.id, categoryLabel(c, snap.categories)),
              ],
              (v) => save(
                RowDecision(
                  action: RowAction.create,
                  kind: selKind,
                  categoryId: v == null || v.isEmpty ? null : v,
                  merchant: dec.merchant,
                  incomeSourceId: selKind == TransactionKind.income
                      ? dec.incomeSourceId
                      : null,
                  correction: dec.correction,
                  // Reclassifying keeps the schedule match (Lead, TASK-053).
                  scheduleId: dec.scheduleId,
                  scheduleMonth: dec.scheduleMonth,
                ),
              ),
            ),
        ],
        if (dec.movement == null && pair != null)
          for (final c in pair.candidates)
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Pair suggestion: ${kindLabel(c.kind)} · ${snap.accountName(c.accountId)}',
                ),
                TextButton(
                  onPressed: () => save(
                    RowDecision(
                      action: RowAction.create,
                      kind: TransactionKind.unclassified,
                      correction: dec.correction,
                      movement: RowMovement(
                        kind: c.kind,
                        counterAccountId: c.accountId,
                        pairEntryId: c.entryId,
                      ),
                    ),
                  ),
                  child: Text('Link to ${snap.accountName(c.accountId)}'),
                ),
              ],
            ),
      ],
    ]);
  }

  Widget _actionMenu(
    RowDecision dec,
    String? dupId,
    List<String> manualIds,
    OverviewSnapshot snap,
    void Function(RowDecision) save,
    List<PopupMenuEntry<({RowAction action, String? matchedEntryId})>>
    scheduleItems,
  ) {
    final currentChoice = (
      action: dec.action,
      matchedEntryId: switch (dec.action) {
        RowAction.skipDuplicate ||
        RowAction.adoptExisting => dec.matchedEntryId,
        _ => null,
      },
    );
    String adoptLabel(String id) {
      final entry = snap.entries.where((e) => e.id == id).firstOrNull;
      if (entry == null) return 'Adopt existing: $id';
      return 'Adopt existing: ${entry.date.toIso()} · ${MoneyFormat.format(entry.amount)}';
    }

    return PopupMenuButton<({RowAction action, String? matchedEntryId})>(
      tooltip: 'Row action',
      initialValue: currentChoice,
      onSelected: (choice) => save(switch (choice.action) {
        RowAction.create => RowDecision(
          action: RowAction.create,
          correction: dec.correction,
        ),
        RowAction.skipDuplicate => RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: choice.matchedEntryId,
          correction: dec.correction,
        ),
        RowAction.adoptExisting => RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: choice.matchedEntryId,
          correction: dec.correction,
        ),
        RowAction.skipUser => RowDecision(
          action: RowAction.skipUser,
          correction: dec.correction,
        ),
      }),
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: (action: RowAction.create, matchedEntryId: null),
          child: Text('Create'),
        ),
        if (dupId != null)
          PopupMenuItem(
            value: (action: RowAction.skipDuplicate, matchedEntryId: dupId),
            child: const Text('Skip as duplicate'),
          ),
        if (manualIds.length == 1)
          PopupMenuItem(
            value: (
              action: RowAction.adoptExisting,
              matchedEntryId: manualIds.single,
            ),
            child: const Text('Adopt existing'),
          )
        else
          for (final id in manualIds)
            PopupMenuItem(
              value: (action: RowAction.adoptExisting, matchedEntryId: id),
              child: Text(adoptLabel(id)),
            ),
        const PopupMenuItem(
          value: (action: RowAction.skipUser, matchedEntryId: null),
          child: Text('Skip'),
        ),
        ...scheduleItems,
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(switch (dec.action) {
              RowAction.create => 'Create',
              RowAction.skipDuplicate => 'Skip duplicate',
              RowAction.adoptExisting => 'Adopt existing',
              RowAction.skipUser => 'Skip',
            }),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }

  Widget _card(List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: children,
      ),
    ),
  );

  Widget _drop<T>(
    Key key,
    String lbl,
    T val,
    List<(T, String)> items,
    ValueChanged<T?> fn,
  ) => DropdownButtonFormField<T>(
    key: key,
    initialValue: val,
    isExpanded: true,
    decoration: InputDecoration(labelText: lbl),
    items: [
      for (final (v, t) in items)
        DropdownMenuItem(
          value: v,
          child: Text(t, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: fn,
  );

  List<TransactionKind> _allowedKinds(EntryDirection? dir) => switch (dir) {
    EntryDirection.debit => const [
      TransactionKind.unclassified,
      TransactionKind.expense,
      TransactionKind.adjustment,
      TransactionKind.investment,
    ],
    EntryDirection.credit => const [
      TransactionKind.unclassified,
      TransactionKind.income,
      TransactionKind.refund,
      TransactionKind.reimbursement,
      TransactionKind.adjustment,
      TransactionKind.investment,
    ],
    null => const [TransactionKind.unclassified],
  };
}
