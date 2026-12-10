part of 'import_screen.dart';

extension _ReceivedCard on _ImportScreenState {
  Widget _received(IncomingFile file, List<Account> accts, String? sel) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              file.name.trim().isEmpty
                  ? 'Received file'
                  : 'Received: ${file.name}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text('Choose the account for this statement'),
            if (accts.isEmpty)
              const Text('Create an account first to import statements.')
            else
              _accountField(accts, sel, 'received-acct'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: sel == null || _busy
                      ? null
                      : () => _continueReceived(sel, file),
                  child: const Text('Continue'),
                ),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => ref.read(receivedFileProvider.notifier).set(null),
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
