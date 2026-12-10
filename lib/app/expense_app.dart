import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/database/app_database.dart' show Attachment;
import '../core/dates/local_date.dart';
import '../core/money/money_format.dart';
import '../features/personal/domain/models.dart';
import 'app_services.dart';
import 'app_theme.dart';
import 'import_screen.dart';
import 'incoming_files.dart';
import 'investments/investments_screen.dart';
import 'ledger_forms.dart';
import 'overview_screen.dart';
import 'reports/report_export.dart';
import 'reports/reports_screen.dart';
import 'settings_screen.dart';

export 'overview_screen.dart';

class ExpenseApp extends ConsumerWidget {
  const ExpenseApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
    title: 'Personal Finance Manager',
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(),
    home: ref
        .watch(servicesProvider)
        .when(
          loading: () =>
              const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (_, _) => Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Your local data could not be opened. No data or keys were reset. Restore access to device storage before retrying.',
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => ref.invalidate(servicesProvider),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ),
          data: (services) => _Shell(services: services),
        ),
  );
}

class _Shell extends ConsumerStatefulWidget {
  const _Shell({required this.services});
  final AppServices services;
  @override
  ConsumerState<_Shell> createState() => _ShellState();
}

class _ShellState extends ConsumerState<_Shell> {
  int _destination = 0;
  StreamSubscription<void>? _arrivals;
  int _takeSeq = 0; // Only the newest Open-with read may report its result.

  // The shell exists only once services are ready, so a file the app was
  // opened with is taken here, and later arrivals are taken as they come.
  @override
  void initState() {
    super.initState();
    _arrivals = ref
        .read(incomingFilesProvider)
        .arrivals
        .listen((_) => unawaited(_takeIncoming()));
    unawaited(_takeIncoming());
    unawaited(ref.read(reportExporterProvider).cleanUp());
  }

  @override
  void dispose() {
    unawaited(_arrivals?.cancel());
    super.dispose();
  }

  Future<void> _takeIncoming() async {
    final seq = ++_takeSeq;
    try {
      final file = await ref.read(incomingFilesProvider).take();
      if (!mounted || seq != _takeSeq || file == null) return;
      ref.read(receivedFileProvider.notifier).set(file);
      setState(() => _destination = 2);
    } on IncomingFileException catch (e) {
      if (!mounted || seq != _takeSeq) return;
      showMessage(context, switch (e.code) {
        IncomingFileError.tooLarge => 'This file is larger than 30 MB.',
        IncomingFileError.unreadable => "The file could not be read. Open it from the app with 'Pick file' instead.",
      });
    }
  }

  Future<void> _open(Widget page) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (changed == true && mounted) ref.invalidate(snapshotProvider);
  }

  static const _titles = ['Overview', 'Transactions', 'Import'];

  static const _destinations = [
    (Icons.space_dashboard_outlined, Icons.space_dashboard, 'Overview'),
    (Icons.receipt_long_outlined, Icons.receipt_long, 'Transactions'),
    (Icons.file_upload_outlined, Icons.file_upload, 'Import'),
    (Icons.trending_up_outlined, Icons.trending_up, 'Investments'),
    (Icons.insights_outlined, Icons.insights, 'Reports'),
  ];

  // Investments and Reports bring their own Scaffold, AppBar and TabBar.
  bool get _ownsAppBar => _destination >= 3;

  Widget _content(AsyncValue<OverviewSnapshot> state) {
    if (_destination == 3) return const InvestmentsScreen();
    if (_destination == 4) return const ReportsScreen();
    return state.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Could not load your ledger.'),
            TextButton(
              onPressed: () => ref.invalidate(snapshotProvider),
              child: const Text('Retry ledger'),
            ),
          ],
        ),
      ),
      data: (snapshot) => switch (_destination) {
        0 => OverviewScreen(services: widget.services, snapshot: snapshot),
        1 => TransactionsScreen(services: widget.services, snapshot: snapshot),
        _ => const ImportScreen(),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(snapshotProvider);
    // Material 3 "expanded" breakpoint: a rail on tablets, a bar on phones.
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final content = _content(state);
    return Scaffold(
      appBar: _ownsAppBar
          ? null
          : AppBar(
              title: Text(_titles[_destination]),
              actions: [
                IconButton(
                  tooltip: 'Accounts',
                  onPressed: () =>
                      _open(AccountsScreen(services: widget.services)),
                  icon: const Icon(Icons.account_balance_wallet_outlined),
                ),
                IconButton(
                  tooltip: 'Categories',
                  onPressed: () =>
                      _open(CategoriesScreen(services: widget.services)),
                  icon: const Icon(Icons.category_outlined),
                ),
                IconButton(
                  tooltip: 'Settings and backup',
                  onPressed: () =>
                      _open(SettingsScreen(services: widget.services)),
                  icon: const Icon(Icons.settings_outlined),
                ),
              ],
            ),
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _destination,
                  onDestinationSelected: _select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final (icon, selected, label) in _destinations)
                      NavigationRailDestination(
                        icon: Icon(icon),
                        selectedIcon: Icon(selected),
                        label: Text(label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: content),
              ],
            )
          : content,
      floatingActionButton: _destination <= 1 && state.hasValue
          ? FloatingActionButton.extended(
              onPressed: () => _open(
                TransactionForm(
                  services: widget.services,
                  snapshot: state.requireValue,
                ),
              ),
              icon: const Icon(Icons.add),
              label: const Text('Add transaction'),
            )
          : null,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _destination,
              onDestinationSelected: _select,
              destinations: [
                for (final (icon, selected, label) in _destinations)
                  NavigationDestination(
                    icon: Icon(icon),
                    selectedIcon: Icon(selected),
                    label: label,
                  ),
              ],
            ),
    );
  }

  void _select(int v) => setState(() => _destination = v);
}

class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key, required this.services});
  final AppServices services;
  Future<void> _edit(
    BuildContext context,
    WidgetRef ref, [
    Account? account,
  ]) async {
    if (await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => AccountForm(services: services, account: account),
          ),
        ) ==
        true) {
      ref.invalidate(snapshotProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text('Accounts')),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _edit(context, ref),
      icon: const Icon(Icons.add),
      label: const Text('Add account'),
    ),
    body: ref
        .watch(snapshotProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) =>
              const Center(child: Text('Could not load accounts.')),
          data: (data) => data.accounts.isEmpty
              ? const Center(child: Text('No accounts yet.'))
              : ListView(
                  padding: const EdgeInsets.only(bottom: 100),
                  children: [
                    for (final account in data.accounts)
                      ListTile(
                        title: Text(account.name),
                        subtitle: Text(
                          '${accountTypeLabel(account.type)}${account.archived ? ' · archived' : ''}',
                        ),
                        trailing: const Icon(Icons.edit_outlined),
                        onTap: () => _edit(context, ref, account),
                      ),
                  ],
                ),
        ),
  );
}

class CategoriesScreen extends ConsumerWidget {
  const CategoriesScreen({super.key, required this.services});
  final AppServices services;
  Future<void> _edit(
    BuildContext context,
    WidgetRef ref, [
    Category? category,
  ]) async {
    var name = category?.name ?? '';
    var archived = category?.archived ?? false;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(category == null ? 'Add category' : 'Edit category'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: name,
                onChanged: (value) => name = value,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Category name'),
              ),
              if (category != null)
                SwitchListTile(
                  title: const Text('Archived'),
                  value: archived,
                  onChanged: (v) => setState(() => archived = v),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (name.trim().isNotEmpty) {
                  Navigator.pop(context, name.trim());
                }
              },
              child: const Text('Save category'),
            ),
          ],
        ),
      ),
    );

    if (value == null) return;
    try {
      if (category == null) {
        await services.categories.createCategory(value);
      } else {
        await services.categories.editCategory(
          id: category.id,
          name: value,
          archived: archived,
          parentId: category.parentId,
        );
      }
      ref.invalidate(snapshotProvider);
    } catch (_) {
      if (context.mounted) showMessage(context, 'Could not save category.');
    }
  }

  Widget _categoryTile(
    BuildContext context,
    WidgetRef ref,
    List<Category> all,
    Category category,
  ) {
    final notes = [
      if (category.type == CategoryType.income) 'Income',
      if (category.archived) 'Archived',
    ];
    return ListTile(
      title: Text(categoryLabel(category, all)),
      subtitle: notes.isEmpty ? null : Text(notes.join(' · ')),
      trailing: const Icon(Icons.edit_outlined),
      onTap: () => _edit(context, ref, category),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text('Categories')),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _edit(context, ref),
      icon: const Icon(Icons.add),
      label: const Text('Add category'),
    ),
    body: ref
        .watch(snapshotProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) =>
              const Center(child: Text('Could not load categories.')),
          data: (data) => ListView(
            padding: const EdgeInsets.only(bottom: 100),
            children: [
              for (final category in data.categories)
                _categoryTile(context, ref, data.categories, category),
            ],
          ),
        ),
  );
}

class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({
    super.key,
    required this.services,
    required this.snapshot,
  });
  final AppServices services;
  final OverviewSnapshot snapshot;
  @override
  State<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends State<TransactionsScreen> {
  String _search = '', _account = '', _category = '', _kind = '';
  int _visible = 50;
  final _from = TextEditingController(), _to = TextEditingController();
  String? _dateError;
  LocalDate? _start, _end;
  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.snapshot;
    final entries = data.entries
        .where(
          (t) =>
              (_account.isEmpty || t.accountId == _account) &&
              (_category.isEmpty || t.categoryId == _category) &&
              (_kind.isEmpty || t.kind.name == _kind) &&
              (_start == null || !t.date.isBefore(_start!)) &&
              (_end == null || !t.date.isAfter(_end!)) &&
              t.narration.toLowerCase().contains(_search.toLowerCase()),
        )
        .toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        TextField(
          decoration: const InputDecoration(
            labelText: 'Search note / payee',
            prefixIcon: Icon(Icons.search),
          ),
          onChanged: (v) => setState(() {
            _search = v;
            _visible = 50;
          }),
        ),
        ExpansionTile(
          title: const Text('Filters'),
          children: [
            _filter(
              'Account filter',
              _account,
              data.accounts.map((a) => (a.id, a.name)).toList(),
              (v) => setState(() {
                _account = v;
                _visible = 50;
              }),
            ),
            _filter(
              'Category filter',
              _category,
              data.categories.map((c) => (c.id, c.name)).toList(),
              (v) => setState(() {
                _category = v;
                _visible = 50;
              }),
            ),
            _filter(
              'Type filter',
              _kind,
              TransactionKind.values
                  .map((k) => (k.name, kindLabel(k)))
                  .toList(),
              (v) => setState(() {
                _kind = v;
                _visible = 50;
              }),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _from,
              decoration: const InputDecoration(labelText: 'From (YYYY-MM-DD)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _to,
              decoration: const InputDecoration(
                labelText: 'Through (YYYY-MM-DD)',
              ),
            ),
            if (_dateError != null) Text(_dateError!),
            TextButton(
              onPressed: () => setState(() {
                final from = LocalDate.tryParse(_from.text.trim()),
                    to = LocalDate.tryParse(_to.text.trim());
                if ((_from.text.trim().isNotEmpty && from == null) ||
                    (_to.text.trim().isNotEmpty && to == null) ||
                    (from != null && to != null && from.isAfter(to))) {
                  _dateError = 'Use valid dates, with From not after Through.';
                } else {
                  _start = from;
                  _end = to;
                  _visible = 50;
                  _dateError = null;
                }
              }),
              child: const Text('Apply dates'),
            ),
          ],
        ),
        if (entries.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('No matching transactions.'),
          ),
        for (final entry in entries.take(_visible))
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              entry.narration.isEmpty ? kindLabel(entry.kind) : entry.narration,
            ),
            subtitle: Text(
              '${entry.date} · ${data.accountName(entry.accountId)}\n'
              '${entry.direction.name} · ${MoneyFormat.format(entry.amount)} · ${data.categoryName(entry.categoryId)}',
            ),
            isThreeLine: true,
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => TransactionDetail(
                  services: widget.services,
                  snapshot: data,
                  entry: entry,
                ),
              ),
            ),
          ),
        if (entries.length > _visible)
          TextButton(
            onPressed: () => setState(() => _visible += 50),
            child: const Text('Load more'),
          ),
      ],
    );
  }

  Widget _filter(
    String label,
    String value,
    List<(String, String)> items,
    ValueChanged<String> change,
  ) => Padding(
    // Room for the floating label, which otherwise overlaps the field above.
    padding: const EdgeInsets.only(top: 12),
    child: DropdownButtonFormField<String>(
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        const DropdownMenuItem(value: '', child: Text('All')),
        ...items.map(
          (pair) => DropdownMenuItem(value: pair.$1, child: Text(pair.$2)),
        ),
      ],
      onChanged: (v) => change(v!),
    ),
  );
}

class TransactionDetail extends ConsumerStatefulWidget {
  const TransactionDetail({
    super.key,
    required this.services,
    required this.snapshot,
    required this.entry,
  });
  final AppServices services;
  final OverviewSnapshot snapshot;
  final LedgerTransaction entry;
  @override
  ConsumerState<TransactionDetail> createState() => _TransactionDetailState();
}

class _TransactionDetailState extends ConsumerState<TransactionDetail> {
  late Future<List<Attachment>> _receipts = _load();
  bool _busy = false;
  Future<List<Attachment>> _load() =>
      widget.services.attachments.forEntry(widget.entry.id);
  Future<void> _attach(bool camera) async {
    setState(() => _busy = true);
    try {
      final file = await widget.services.platformFiles.pickReceipt(
        camera: camera,
      );
      if (file == null) return;
      await widget.services.attachments.attach(
        bytes: file.bytes,
        displayName: file.name,
        mediaType: file.mediaType,
        ledgerEntryId: widget.entry.id,
      );
      if (mounted) setState(() => _receipts = _load());
    } catch (_) {
      if (mounted) {
        showMessage(
          context,
          'Receipt could not be stored. Maximum size is 10 MiB.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _preview(String id, String mediaType) async {
    try {
      final bytes = await widget.services.attachments.read(id);
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('Receipt')),
            body: mediaType == 'application/pdf'
                ? PdfViewer.data(bytes, sourceName: 'receipt.pdf')
                : Center(
                    child: InteractiveViewer(
                      child: Image.memory(
                        bytes,
                        errorBuilder: (_, _, _) =>
                            const Text('This image could not be displayed.'),
                      ),
                    ),
                  ),
          ),
        ),
      );
    } catch (_) {
      if (mounted) showMessage(context, 'Receipt could not be opened.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final canEdit =
        entry.linkGroupId == null &&
        entry.source == 'manual' &&
        entry.importBatchId == null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Transaction details'),
        actions: [
          if (canEdit)
            IconButton(
              tooltip: 'Edit transaction',
              onPressed: _busy
                  ? null
                  : () async {
                      final changed = await Navigator.push<bool>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => TransactionForm(
                            services: widget.services,
                            snapshot: widget.snapshot,
                            entry: entry,
                          ),
                        ),
                      );
                      if (changed == true && context.mounted) {
                        ref.invalidate(snapshotProvider);
                        Navigator.pop(context);
                      }
                    },
              icon: const Icon(Icons.edit_outlined),
            ),
          if (entry.source == 'manual')
            IconButton(
              tooltip: 'Delete transaction',
              onPressed: _busy
                  ? null
                  : () async {
                      if (!await confirmAction(
                        context,
                        entry.linkGroupId == null
                            ? 'Delete this transaction?'
                            : 'Delete both linked movement entries?',
                      )) {
                        return;
                      }
                      try {
                        await widget.services.personal.deleteManual(entry.id);
                        ref.invalidate(snapshotProvider);
                        if (context.mounted) Navigator.pop(context);
                      } catch (_) {
                        if (context.mounted) {
                          showMessage(
                            context,
                            'Cannot delete an expense with linked refunds or reimbursements.',
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            MoneyFormat.format(entry.amount),
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 12),
          Text('${kindLabel(entry.kind)} · ${entry.direction.name}'),
          Text(
            '${entry.date} · ${widget.snapshot.accountName(entry.accountId)}',
          ),
          Text(widget.snapshot.categoryName(entry.categoryId)),
          if (entry.narration.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(entry.narration),
            ),
          if (entry.linkGroupId != null)
            const Text(
              'Linked movement. Delete either entry to remove both. To change it, delete and re-enter.',
            ),
          const SizedBox(height: 24),
          Text('Receipts', style: Theme.of(context).textTheme.titleMedium),
          Wrap(
            spacing: 12,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _attach(false),
                icon: const Icon(Icons.attach_file),
                label: const Text('Attach receipt'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _attach(true),
                icon: const Icon(Icons.camera_alt_outlined),
                label: const Text('Camera'),
              ),
            ],
          ),
          FutureBuilder<List<Attachment>>(
            future: _receipts,
            builder: (context, state) {
              if (state.hasError) return const Text('Could not load receipts.');
              if (!state.hasData) return const LinearProgressIndicator();
              if (state.data!.isEmpty) {
                return const Text('No receipts attached.');
              }
              return Column(
                children: [
                  for (final receipt in state.data!)
                    ListTile(
                      title: Text(receipt.displayName),
                      onTap: () => _preview(receipt.id, receipt.mediaType),
                      trailing: IconButton(
                        tooltip: 'Remove receipt',
                        icon: const Icon(Icons.close),
                        onPressed: _busy
                            ? null
                            : () async {
                                if (!await confirmAction(
                                  context,
                                  'Remove this receipt link?',
                                )) {
                                  return;
                                }
                                try {
                                  await widget.services.attachments
                                      .removeFromEntry(
                                        attachmentId: receipt.id,
                                        entryId: entry.id,
                                      );
                                  if (mounted) {
                                    setState(() => _receipts = _load());
                                  }
                                } catch (_) {
                                  if (context.mounted) {
                                    showMessage(
                                      context,
                                      'Could not remove receipt.',
                                    );
                                  }
                                }
                              },
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
