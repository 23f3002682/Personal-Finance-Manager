import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../../features/budgets/domain/budget.dart';
import '../../features/budgets/domain/budget_month.dart';
import '../../features/budgets/domain/budget_status.dart';
import '../../features/personal/domain/models.dart';
import '../../features/reports/domain/period.dart';
import '../app_services.dart';
import '../investments/investment_labels.dart';
import '../ledger_forms.dart';
import '../phase_d/phase_d_common.dart';
import 'budget_template_screen.dart';
import 'report_widgets.dart';
import 'reports_providers.dart';

/// The budgets and spending of one month; never writes (D-065 b).
final budgetMonthProvider = FutureProvider.autoDispose
    .family<BudgetMonthView, YearMonth>((ref, month) async {
      final s = await ref.watch(reportServicesProvider.future);
      return s.budgets.month(month);
    });

/// The template editor's input: top-level expense categories and amounts.
typedef BudgetTemplateView = ({
  List<Category> categories,
  Map<String, Money> amounts,
});

final budgetTemplateProvider = FutureProvider.autoDispose<BudgetTemplateView>((
  ref,
) async {
  final s = await ref.watch(reportServicesProvider.future);
  final app = await ref.watch(servicesProvider.future);
  final categories = await app.categories.categories(includeArchived: false);
  return (
    categories: [
      for (final c in categories)
        if (c.parentId == null && c.type == CategoryType.expense) c,
    ],
    amounts: {
      for (final t in await s.budgetRepository.templates())
        t.categoryId: t.amount,
    },
  );
});

/// Copies the template into [m]; call only from a button (D-065 b).
Future<int> createMonthFromTemplate(ReportServices s, YearMonth m) =>
    s.budgets.ensureMonth(m);

/// Applies [changes] (null removes the template row) in one transaction, in
/// category id order; one failure leaves every row unchanged.
Future<void> saveBudgetTemplate(
  ReportServices s,
  Map<String, Money?> changes,
) => s.budgetRepository.database.transaction(() async {
  for (final id in changes.keys.toList()..sort()) {
    final amount = changes[id];
    if (amount == null) {
      await s.budgetRepository.removeTemplate(id);
    } else {
      await s.budgetRepository.setTemplate(id, amount);
    }
  }
});

/// Fixed copy for a failed budget write; never carries ids or amounts.
String budgetErrorMessage(Object e) => switch (e) {
  BudgetException(problem: BudgetProblem.categoryNotFound) =>
    'That category no longer exists.',
  BudgetException(problem: BudgetProblem.notTopLevelExpense) =>
    'Budgets are only for top-level expense categories.',
  BudgetException(problem: BudgetProblem.archivedCategory) =>
    'That category is archived.',
  BudgetException(problem: BudgetProblem.negativeAmount) =>
    'Amounts cannot be negative.',
  _ => 'Could not save the budget.',
};

/// The bar fill for [usedBp] (display only), clamped to 0..1; null without a
/// plan.
double? budgetProgress(int? usedBp) =>
    usedBp == null ? null : usedBp.clamp(0, 10000) / 10000;

/// The badge text of a status; null when none is shown.
String? budgetBadge(BudgetStatus s) => switch (s) {
  BudgetStatus.warning => '80%+ used',
  BudgetStatus.over => 'Over budget',
  BudgetStatus.ok || BudgetStatus.none => null,
};

/// An amount of 0 or more, or null when [text] is not one.
Money? parseBudgetAmount(String text) {
  final amount = MoneyFormat.tryParse(text);
  return amount == null || amount.isNegative ? null : amount;
}

const String budgetAmountError = 'Enter 0 or more, like 1500 or 1,500.00.';

/// Planned against actual spending for the selected month.
class BudgetsTab extends ConsumerWidget {
  const BudgetsTab({super.key, required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (period.kind != ReportPeriodKind.month) {
      return const Center(
        child: Text('Budgets are monthly. Choose Month above.'),
      );
    }
    final month = period.from.yearMonth;
    final lookups = ref.watch(reportLookupsProvider);
    final lookupsError = lookups.error;
    if (lookups.value == null && lookupsError != null) {
      return Center(child: Text(reportErrorMessage(lookupsError)));
    }
    return ref
        .watch(budgetMonthProvider(month))
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text(reportErrorMessage(e))),
          data: (view) {
            final names = lookups.value;
            if (names == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final children = <Widget>[
              ReportFlagsBanner(view.flags),
              if (!view.exists)
                _CreateCard(month: month)
              else
                ReportCard(
                  child: Column(
                    children: [
                      MoneyRow(
                        label: 'Planned',
                        amount: view.planned,
                        bold: true,
                      ),
                      MoneyRow(label: 'Spent', amount: view.actual, bold: true),
                      for (final line in view.lines) ...[
                        const Divider(height: 1),
                        _LineTile(
                          line: line,
                          name: names.category(line.categoryId),
                          onTap: () => _editPlan(
                            context,
                            month,
                            line,
                            names.category(line.categoryId),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              if (view.unbudgeted.isNotEmpty) ...[
                const SectionTitle('Not budgeted'),
                ReportCard(
                  child: Column(
                    children: [
                      for (final line in view.unbudgeted)
                        MoneyRow(
                          label: names.category(line.categoryId),
                          amount: line.actual,
                        ),
                      MoneyRow(
                        label: 'Total not budgeted',
                        amount: view.unbudgetedActual,
                        bold: true,
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.edit_note),
                  label: const Text('Edit template'),
                  onPressed: () async {
                    final container = ProviderScope.containerOf(
                      context,
                      listen: false,
                    );
                    final changed = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => const BudgetTemplateScreen(),
                      ),
                    );
                    if (changed == true) {
                      container.invalidate(budgetMonthProvider(month));
                    }
                  },
                ),
              ),
            ];
            return LayoutBuilder(
              builder: (context, box) {
                final list = ListView(
                  padding: const EdgeInsets.all(12),
                  children: children,
                );
                if (box.maxWidth < 1000) return list;
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 840),
                    child: list,
                  ),
                );
              },
            );
          },
        );
  }
}

Future<void> _editPlan(
  BuildContext context,
  YearMonth month,
  BudgetLine line,
  String name,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final amount = await showDialog<Money>(
    context: context,
    builder: (_) => _PlanDialog(
      title: 'Plan for $name in ${month.toIso()}',
      initial: MoneyFormat.format(line.planned),
    ),
  );
  if (amount == null) return;
  try {
    final s = await container.read(reportServicesProvider.future);
    await s.budgetRepository.setPlanned(month, line.categoryId, amount);
    container.invalidate(budgetMonthProvider(month));
  } catch (e) {
    if (context.mounted) showMessage(context, budgetErrorMessage(e));
  }
}

class _PlanDialog extends StatefulWidget {
  const _PlanDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends State<_PlanDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final amount = parseBudgetAmount(_controller.text);
    if (amount == null) {
      setState(() => _error = budgetAmountError);
      return;
    }
    Navigator.pop(context, amount);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: 'Planned amount',
        errorText: _error,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}

class _LineTile extends StatelessWidget {
  const _LineTile({
    required this.line,
    required this.name,
    required this.onTap,
  });

  final BudgetLine line;
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bp = line.usedBp;
    final progress = budgetProgress(bp);
    final badge = budgetBadge(line.status);
    final color = switch (line.status) {
      BudgetStatus.over => scheme.error,
      BudgetStatus.warning => scheme.tertiary,
      BudgetStatus.ok || BudgetStatus.none => scheme.primary,
    };
    final chipColor = switch (line.status) {
      BudgetStatus.over => scheme.errorContainer,
      BudgetStatus.warning => scheme.tertiaryContainer,
      BudgetStatus.ok || BudgetStatus.none => null,
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: onTap,
      title: Text(name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${MoneyFormat.format(line.actual)} of '
            '${MoneyFormat.format(line.planned)}'
            '${bp == null ? '' : ' · ${formatBp(bp)}'}',
          ),
          if (progress == null)
            const Text('No amount planned')
          else
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(value: progress, color: color),
            ),
        ],
      ),
      trailing: badge == null
          ? null
          : Chip(label: Text(badge), backgroundColor: chipColor),
    );
  }
}

class _CreateCard extends ConsumerStatefulWidget {
  const _CreateCard({required this.month});

  final YearMonth month;

  @override
  ConsumerState<_CreateCard> createState() => _CreateCardState();
}

class _CreateCardState extends ConsumerState<_CreateCard> {
  bool _busy = false;

  Future<void> _create() async {
    setState(() => _busy = true);
    String message;
    try {
      final s = await ref.read(reportServicesProvider.future);
      final n = await createMonthFromTemplate(s, widget.month);
      message = n == 0
          ? 'The template is empty. Set amounts with Edit template first.'
          : 'Added $n budget lines.';
    } catch (e) {
      message = budgetErrorMessage(e);
    }
    if (!mounted) return;
    showMessage(context, message);
    setState(() => _busy = false);
    ref.invalidate(budgetMonthProvider(widget.month));
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('No budget for ${widget.month.toIso()} yet.'),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy ? null : _create,
            child: const Text('Create from template'),
          ),
        ],
      ),
    ),
  );
}
