import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/imports/domain/bank_profile.dart';
import 'app_services.dart';
import 'ledger_forms.dart';

/// Lists active bank profiles with actions to archive or forget a PDF password.
class BankProfilesScreen extends ConsumerStatefulWidget {
  const BankProfilesScreen({super.key});

  @override
  ConsumerState<BankProfilesScreen> createState() => _BankProfilesScreenState();
}

class _BankProfilesScreenState extends ConsumerState<BankProfilesScreen> {
  bool _busy = false;

  Future<void> _run(
    Future<void> Function() fn, {
    required String confirm,
  }) async {
    if (!await confirmAction(context, confirm)) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await fn();
    } on StateError catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (_) {
      if (mounted) showMessage(context, 'Operation failed.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profilesAsync = ref.watch(bankProfilesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Bank profiles')),
      body: AbsorbPointer(
        absorbing: _busy,
        child: profilesAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) =>
              const Center(child: Text('Could not load bank profiles.')),
          data: (profiles) {
            if (profiles.isEmpty) {
              return const Center(child: Text('No saved bank profiles yet.'));
            }
            return ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
              itemCount: profiles.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, index) => _ProfileTile(
                profile: profiles[index],
                busy: _busy,
                onArchive: () => _run(
                  () => ref
                      .read(importActionsProvider)
                      .archiveProfile(profiles[index].id),
                  confirm:
                      'Archive "${profiles[index].name}"? Future statements will no longer match it.',
                ),
                onForgetPassword: () => _run(
                  () => ref
                      .read(importActionsProvider)
                      .forgetPassword(profiles[index].id),
                  confirm:
                      'Forget the remembered password for "${profiles[index].name}"?',
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ProfileTile extends ConsumerWidget {
  const _ProfileTile({
    required this.profile,
    required this.busy,
    required this.onArchive,
    required this.onForgetPassword,
  });

  final BankProfile profile;
  final bool busy;
  final VoidCallback onArchive;
  final VoidCallback onForgetPassword;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasPwAsync = ref.watch(rememberedPasswordProvider(profile.id));
    final hasPassword = hasPwAsync.value ?? false;
    final format = profile.sourceFormat.wire.toUpperCase();
    final type = profile.statementType == StatementType.creditCard
        ? 'Credit card'
        : 'Bank';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(profile.name, style: Theme.of(context).textTheme.titleMedium),
            Text('$format · $type'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : onArchive,
                  child: const Text('Archive'),
                ),
                if (hasPassword)
                  OutlinedButton(
                    onPressed: busy ? null : onForgetPassword,
                    child: const Text('Forget password'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
