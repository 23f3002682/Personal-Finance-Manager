import 'package:uuid/uuid.dart';

/// Creates unique entity ids. Ids are random UUIDs so that records created on
/// different devices can be merged later without collisions.
abstract interface class IdGenerator {
  String newId();
}

class UuidGenerator implements IdGenerator {
  const UuidGenerator();

  static const Uuid _uuid = Uuid();

  @override
  String newId() => _uuid.v4();
}

/// Deterministic ids for tests: `id-1`, `id-2`, …
class SequentialIdGenerator implements IdGenerator {
  SequentialIdGenerator({this.prefix = 'id'});

  final String prefix;
  int _next = 1;

  @override
  String newId() => '$prefix-${_next++}';
}
