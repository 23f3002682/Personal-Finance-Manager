part of 'import_review_screen.dart';

extension _RuleCaption on _ImportReviewScreenState {
  /// Captions naming the rule behind a row's default and any rule hint.
  List<Widget> _ruleCaptions(
    RowDecision dec,
    RuleHint? hint,
    Map<String, String> ruleNames,
    OverviewSnapshot snap,
  ) {
    final style = Theme.of(context).textTheme.bodySmall;
    final ruleId = dec.ruleId;
    return [
      if (ruleId != null)
        Text('Rule: ${ruleNames[ruleId] ?? '(deleted)'}', style: style),
      if (hint != null && dec.movement == null)
        Text(_hintText(hint, ruleNames, snap), style: style),
    ];
  }

  String _hintText(
    RuleHint hint,
    Map<String, String> ruleNames,
    OverviewSnapshot snap,
  ) {
    final name = ruleNames[hint.ruleId] ?? '(deleted)';
    final what = hint.kind == TransactionKind.cardPayment
        ? 'a card payment'
        : 'a transfer';
    final counterId = hint.counterAccountId;
    final counter = counterId == null
        ? null
        : snap.accounts.where((a) => a.id == counterId).firstOrNull;
    return 'Rule $name suggests $what'
        '${counter == null ? '' : ' to ${counter.name}'}';
  }
}
