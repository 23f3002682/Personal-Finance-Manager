import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money.dart';
import '../../core/money/money_format.dart';
import '../ledger_forms.dart';
import '../phase_d/phase_d_common.dart';
import 'budgets_tab.dart';
import 'reports_providers.dart';

/// Edits the monthly template used by "Create from template".
class BudgetTemplateScreen extends ConsumerWidget {
  const BudgetTemplateScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text('Budget template')),
    body: asyncView(
      ref.watch(budgetTemplateProvider),
      (view) => _TemplateForm(view: view),
    ),
  );
}

class _TemplateForm extends ConsumerStatefulWidget {
  const _TemplateForm({required this.view});

  final BudgetTemplateView view;

  @override
  ConsumerState<_TemplateForm> createState() => _TemplateFormState();
}

class _TemplateFormState extends ConsumerState<_TemplateForm> {
  late final Map<String, TextEditingController> _controllers = {
    for (final c in widget.view.categories)
      c.id: TextEditingController(
        text: widget.view.amounts[c.id] == null
            ? ''
            : MoneyFormat.format(widget.view.amounts[c.id]!),
      ),
  };
  final Map<String, String> _errors = {};
  bool _busy = false;

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final changes = <String, Money?>{};
    final errors = <String, String>{};
    for (final category in widget.view.categories) {
      final text = _controllers[category.id]!.text.trim();
      final stored = widget.view.amounts[category.id];
      if (text.isEmpty) {
        if (stored != null) changes[category.id] = null;
        continue;
      }
      final amount = parseBudgetAmount(text);
      if (amount == null) {
        errors[category.id] = budgetAmountError;
      } else if (amount != stored) {
        changes[category.id] = amount;
      }
    }
    setState(() {
      _errors
        ..clear()
        ..addAll(errors);
    });
    if (errors.isNotEmpty) return;
    if (changes.isEmpty) {
      Navigator.of(context).pop(false);
      return;
    }
    setState(() => _busy = true);
    try {
      final s = await ref.read(reportServicesProvider.future);
      await saveBudgetTemplate(s, changes);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showMessage(context, budgetErrorMessage(e));
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final list = ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const Text(
            'Used by "Create from template" for new months. Changing it does '
            'not change months that already have budgets.',
          ),
          const SizedBox(height: 12),
          for (final category in widget.view.categories)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: TextFormField(
                controller: _controllers[category.id],
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: category.name,
                  errorText: _errors[category.id],
                ),
              ),
            ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: _busy ? null : _save,
              child: const Text('Save template'),
            ),
          ),
        ],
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
}
