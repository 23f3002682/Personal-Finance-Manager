import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/common/id_generator.dart';
import '../features/tags/data/tag_repository.dart';
import '../features/tags/domain/tag.dart';
import 'app_services.dart';

final tagRepositoryProvider = FutureProvider<TagRepository>((ref) async {
  final services = await ref.watch(servicesProvider.future);
  return TagRepository(services.database, ids: const UuidGenerator());
});

/// All default-profile tags, archived included (the UI decides what to show).
final tagsProvider = FutureProvider<List<Tag>>((ref) async {
  final repository = await ref.watch(tagRepositoryProvider.future);
  return repository.list();
});

/// The tags on one ledger entry (archived ones included).
final entryTagsProvider = FutureProvider.family<List<Tag>, String>((
  ref,
  entryId,
) async {
  final repository = await ref.watch(tagRepositoryProvider.future);
  return repository.tagsForEntry(entryId);
});

final tagActionsProvider = Provider<TagActions>(TagActions.new);

/// Provider-bound tag writes so widgets never call [TagRepository] directly.
///
/// Each action invalidates only after the write succeeded; an exception
/// propagates unchanged and invalidates nothing.
final class TagActions {
  TagActions(this._ref);

  final Ref _ref;

  Future<Tag> create(String name) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    final tag = await repository.create(name);
    _ref.invalidate(tagsProvider);
    return tag;
  }

  Future<Tag> rename(String id, String name) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    final tag = await repository.rename(id, name);
    _invalidateTagsAndEntries();
    return tag;
  }

  Future<void> setArchived(String id, bool archived) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    await repository.setArchived(id, archived);
    _invalidateTagsAndEntries();
  }

  Future<int> delete(String id) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    final removed = await repository.delete(id);
    _invalidateTagsAndEntries();
    return removed;
  }

  Future<void> setEntryTags(String entryId, Iterable<String> tagIds) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    await repository.setEntryTags(entryId, tagIds);
    _ref.invalidate(entryTagsProvider(entryId));
  }

  Future<void> addTag(String entryId, String tagId) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    await repository.addTag(entryId, tagId);
    _ref.invalidate(entryTagsProvider(entryId));
  }

  Future<void> removeTag(String entryId, String tagId) async {
    final repository = await _ref.read(tagRepositoryProvider.future);
    await repository.removeTag(entryId, tagId);
    _ref.invalidate(entryTagsProvider(entryId));
  }

  void _invalidateTagsAndEntries() {
    _ref.invalidate(tagsProvider);
    _ref.invalidate(entryTagsProvider);
  }
}
