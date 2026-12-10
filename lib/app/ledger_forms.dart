import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/dates/local_date.dart';
import '../core/money/money.dart';
import '../core/money/money_format.dart';
import '../features/personal/domain/models.dart';
import 'app_services.dart';

Future<bool> confirmAction(BuildContext context, String message) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Please confirm'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    ) ??
    false;

/// `Parent › Child` for a child category, otherwise just the name.
String categoryLabel(Category category, Iterable<Category> all) {
  final parent = category.parentId == null
      ? null
      : all.where((c) => c.id == category.parentId).firstOrNull;
  return parent == null ? category.name : '${parent.name} › ${category.name}';
}

/// Income entries use income categories; spending and returns use expense ones.
/// Other kinds accept any category.
bool categoryFitsKind(Category category, TransactionKind kind) =>
    switch (kind) {
      TransactionKind.income => category.type == CategoryType.income,
      TransactionKind.expense ||
      TransactionKind.refund ||
      TransactionKind.reimbursement => category.type == CategoryType.expense,
      _ => true,
    };

void showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

class AccountForm extends StatefulWidget {
  const AccountForm({super.key, required this.services, this.account});
  final AppServices services;
  final Account? account;
  @override
  State<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<AccountForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.account?.name ?? '');
  late final _opening = TextEditingController(
    text: MoneyFormat.format(
      widget.account?.openingBalance ?? Money.zero,
      symbol: false,
    ),
  );
  late final _date = TextEditingController(
    text: (widget.account?.openingDate ?? widget.services.clock.today())
        .toIso(),
  );
  late final _last4 = TextEditingController(
    text: widget.account?.numberLast4 ?? '',
  );
  late AccountType _type = widget.account?.type ?? AccountType.bank;
  late AccountTracking _tracking =
      widget.account?.tracking ?? AccountTracking.manual;
  late bool _archived = widget.account?.archived ?? false;
  bool _saving = false;
  String? _error;
  @override
  void dispose() {
    _name.dispose();
    _opening.dispose();
    _date.dispose();
    _last4.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final rawLast4 = _last4.text.trim();
      final last4 = rawLast4.isEmpty ? null : rawLast4;
      final existing = widget.account;
      if (existing == null) {
        await widget.services.personal.createAccount(
          name: _name.text,
          type: _type,
          openingDate: LocalDate.parse(_date.text.trim()),
          openingBalance: MoneyFormat.tryParse(_opening.text)!,
          numberLast4: last4,
          tracking: _tracking,
        );
      } else {
        await widget.services.personal.editAccount(
          id: existing.id,
          name: _name.text,
          openingDate: LocalDate.parse(_date.text.trim()),
          openingBalance: MoneyFormat.tryParse(_opening.text)!,
          archived: _archived,
          importDetails: (numberLast4: last4, tracking: _tracking),
        );
      }
      if (mounted) Navigator.pop(context, true);
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on ArgumentError catch (e) {
      if (mounted) {
        setState(() => _error = e.message?.toString() ?? 'Could not save.');
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not save. Opening date must not exclude existing entries.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.account == null ? 'Add account' : 'Edit account'),
    ),
    body: Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextFormField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Account name'),
            validator: (s) =>
                s == null || s.trim().isEmpty ? 'Enter a name' : null,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<AccountType>(
            initialValue: _type,
            decoration: const InputDecoration(labelText: 'Account type'),
            items: AccountType.values
                .map(
                  (t) => DropdownMenuItem(
                    value: t,
                    child: Text(accountTypeLabel(t)),
                  ),
                )
                .toList(),
            onChanged: widget.account == null
                ? (t) => setState(() => _type = t!)
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _opening,
            decoration: const InputDecoration(
              labelText: 'Opening balance (INR)',
              helperText:
                  'Use a negative balance for credit-card or loan debt.',
            ),
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            validator: (s) => MoneyFormat.tryParse(s ?? '') == null
                ? 'Enter a valid amount (at most 2 decimals)'
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _date,
            decoration: const InputDecoration(
              labelText: 'Opening date (YYYY-MM-DD)',
            ),
            validator: (s) => LocalDate.tryParse(s?.trim() ?? '') == null
                ? 'Enter a valid date'
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _last4,
            decoration: const InputDecoration(
              labelText: 'Last 4 digits (optional)',
              counterText: '',
            ),
            keyboardType: TextInputType.number,
            maxLength: 4,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<AccountTracking>(
            initialValue: _tracking,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Balance comes from'),
            items: const [
              DropdownMenuItem(
                value: AccountTracking.manual,
                child: Text('Manual entries'),
              ),
              DropdownMenuItem(
                value: AccountTracking.statement,
                child: Text('Imported statements'),
              ),
            ],
            onChanged: (v) => setState(() => _tracking = v!),
          ),
          if (widget.account != null)
            SwitchListTile(
              title: const Text('Archived'),
              value: _archived,
              onChanged: (v) => setState(() => _archived = v),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(_error!),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Saving…' : 'Save account'),
          ),
        ],
      ),
    ),
  );
}

class TransactionForm extends StatefulWidget {
  const TransactionForm({
    super.key,
    required this.services,
    required this.snapshot,
    this.entry,
  });
  final AppServices services;
  final OverviewSnapshot snapshot;
  final LedgerTransaction? entry;
  @override
  State<TransactionForm> createState() => _TransactionFormState();
}

class _TransactionFormState extends State<TransactionForm> {
  final _form = GlobalKey<FormState>();
  late final _amount = TextEditingController(
    text: widget.entry == null
        ? ''
        : MoneyFormat.format(widget.entry!.amount, symbol: false),
  );
  late final _date = TextEditingController(
    text: (widget.entry?.date ?? widget.services.clock.today()).toIso(),
  );
  late final _note = TextEditingController(text: widget.entry?.narration ?? '');
  late TransactionKind _kind = widget.entry?.kind ?? TransactionKind.expense;
  late String? _accountId =
      widget.entry?.accountId ?? _availableAccounts.firstOrNull?.id;
  String? _targetId;
  late String? _categoryId = widget.entry?.categoryId;
  late String? _originalId = widget.entry?.originalTransactionId;
  late EntryDirection _direction =
      widget.entry?.direction ?? EntryDirection.debit;
  bool _saving = false;
  String? _error;
  List<Account> get _availableAccounts =>
      widget.snapshot.accounts.where((a) => !a.archived).toList();
  bool get _movement =>
      _kind == TransactionKind.transfer || _kind == TransactionKind.cardPayment;
  bool get _return =>
      _kind == TransactionKind.refund || _kind == TransactionKind.reimbursement;
  @override
  void dispose() {
    _amount.dispose();
    _date.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final amount = MoneyFormat.tryParse(_amount.text)!;
    final date = LocalDate.parse(_date.text.trim());
    final account = widget.snapshot.accounts.firstWhere(
      (a) => a.id == _accountId,
    );
    if (date.isBefore(account.openingDate)) {
      setState(() => _error = 'Date must not predate account opening.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_movement) {
        await widget.services.personal.move(
          fromAccountId: _accountId!,
          toAccountId: _targetId!,
          date: date,
          amount: amount,
          kind: _kind,
          narration: _note.text,
        );
      } else {
        final direction = switch (_kind) {
          TransactionKind.income ||
          TransactionKind.refund ||
          TransactionKind.reimbursement => EntryDirection.credit,
          TransactionKind.expense => EntryDirection.debit,
          _ => _direction,
        };
        if (widget.entry == null) {
          await widget.services.personal.addManual(
            accountId: _accountId!,
            date: date,
            amount: amount,
            direction: direction,
            kind: _kind,
            categoryId: _kind == TransactionKind.investment
                ? null
                : _categoryId,
            originalTransactionId: _return ? _originalId : null,
            narration: _note.text,
          );
        } else {
          await widget.services.personal.editManual(
            id: widget.entry!.id,
            accountId: _accountId!,
            date: date,
            amount: amount,
            direction: direction,
            kind: _kind,
            categoryId: _kind == TransactionKind.investment
                ? null
                : _categoryId,
            originalTransactionId: _return ? _originalId : null,
            narration: _note.text,
            merchant: widget.entry!.merchant,
            note: widget.entry!.note,
            incomeSourceId: widget.entry!.incomeSourceId,
          );
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not save. Check account types, dates, and linked refund amounts.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = widget.snapshot.accounts
        .where((a) => !a.archived || a.id == _accountId)
        .toList();
    final kinds = TransactionKind.values
        .where(
          (k) =>
              widget.entry == null ||
              (k != TransactionKind.transfer &&
                  k != TransactionKind.cardPayment),
        )
        .toList();
    final originals = widget.snapshot.entries
        .where(
          (t) => t.kind == TransactionKind.expense && t.id != widget.entry?.id,
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.entry == null ? 'Add transaction' : 'Edit transaction',
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            DropdownButtonFormField<TransactionKind>(
              initialValue: _kind,
              decoration: const InputDecoration(labelText: 'Transaction type'),
              items: kinds
                  .map(
                    (k) =>
                        DropdownMenuItem(value: k, child: Text(kindLabel(k))),
                  )
                  .toList(),
              onChanged: (k) => setState(() {
                _kind = k!;
                _targetId = null;
                _error = null;
                final selected = widget.snapshot.categories
                    .where((c) => c.id == _categoryId)
                    .firstOrNull;
                if (selected != null && !categoryFitsKind(selected, _kind)) {
                  _categoryId = null;
                }
              }),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _accountId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _movement ? 'From account' : 'Account',
              ),
              items: accounts
                  .map(
                    (a) => DropdownMenuItem(value: a.id, child: Text(a.name)),
                  )
                  .toList(),
              onChanged: (v) => setState(() {
                _accountId = v;
                _targetId = null;
              }),
              validator: (v) => v == null ? 'Create an account first' : null,
            ),
            if (_movement) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                key: ValueKey('target-$_kind-$_accountId'),
                initialValue: _targetId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'To account'),
                items: _availableAccounts
                    .where(
                      (a) =>
                          a.id != _accountId &&
                          (_kind == TransactionKind.cardPayment
                              ? a.type == AccountType.creditCard
                              : a.type != AccountType.creditCard),
                    )
                    .map(
                      (a) => DropdownMenuItem(value: a.id, child: Text(a.name)),
                    )
                    .toList(),
                onChanged: (v) => setState(() => _targetId = v),
                validator: (v) =>
                    v == null ? 'Choose a different destination account' : null,
              ),
            ],
            const SizedBox(height: 16),
            TextFormField(
              controller: _amount,
              decoration: const InputDecoration(labelText: 'Amount (INR)'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              validator: (s) {
                final m = MoneyFormat.tryParse(s ?? '');
                return m == null || !m.isPositive
                    ? 'Enter a positive amount (at most 2 decimals)'
                    : null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _date,
              decoration: const InputDecoration(labelText: 'Date (YYYY-MM-DD)'),
              validator: (s) => LocalDate.tryParse(s?.trim() ?? '') == null
                  ? 'Enter a valid date'
                  : null,
            ),
            if (!_movement && _kind != TransactionKind.investment) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                // The item list depends on the kind, so rebuild the field.
                key: ValueKey('category-$_kind'),
                initialValue: _categoryId ?? '',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Category'),
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('Uncategorized'),
                  ),
                  ...widget.snapshot.categories
                      .where(
                        (c) =>
                            (!c.archived || c.id == _categoryId) &&
                            categoryFitsKind(c, _kind),
                      )
                      .map(
                        (c) => DropdownMenuItem(
                          value: c.id,
                          child: Text(
                            categoryLabel(c, widget.snapshot.categories),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                ],
                onChanged: (v) =>
                    setState(() => _categoryId = v == '' ? null : v),
              ),
            ],
            if (_return && originals.isNotEmpty) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: _originalId ?? '',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Original expense (optional)',
                ),
                items: [
                  const DropdownMenuItem(value: '', child: Text('Not linked')),
                  ...originals.map(
                    (t) => DropdownMenuItem(
                      value: t.id,
                      child: Text(
                        '${t.date} · ${MoneyFormat.format(t.amount)} · ${t.narration}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
                onChanged: (v) =>
                    setState(() => _originalId = v == '' ? null : v),
              ),
            ],
            if (_kind == TransactionKind.adjustment ||
                _kind == TransactionKind.investment ||
                _kind == TransactionKind.unclassified)
              DropdownButtonFormField<EntryDirection>(
                initialValue: _direction,
                decoration: const InputDecoration(labelText: 'Direction'),
                items: EntryDirection.values
                    .map((d) => DropdownMenuItem(value: d, child: Text(d.name)))
                    .toList(),
                onChanged: (v) => setState(() => _direction = v!),
              ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(labelText: 'Note / payee'),
              maxLines: 2,
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!),
              ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save transaction'),
            ),
          ],
        ),
      ),
    );
  }
}

/// User-facing name of an account type (never the raw enum name).
String accountTypeLabel(AccountType type) => switch (type) {
  AccountType.bank => 'Bank',
  AccountType.cash => 'Cash',
  AccountType.wallet => 'Wallet',
  AccountType.creditCard => 'Credit card',
  AccountType.loan => 'Loan',
};

String kindLabel(TransactionKind kind) => switch (kind) {
  TransactionKind.cardPayment => 'Card payment',
  TransactionKind.unclassified => 'Needs classification',
  _ => '${kind.name[0].toUpperCase()}${kind.name.substring(1)}',
};
