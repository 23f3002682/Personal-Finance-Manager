part of 'ai_client.dart';

/// Most facts in one [AiPayload.facts] payload.
const int maxAiFacts = 32;

final RegExp _factIdPattern = RegExp(r'^f[1-9][0-9]?$');
final RegExp _factKeyPattern = RegExp(r'^[a-z][A-Za-z0-9]{0,39}$');

/// One app-computed fact. Values may only be int, bool, Enum or `List<Enum>`, so no user text can be passed.
final class AiFact {
  /// Creates a fact; throws [ArgumentError] on a bad id, key or value type.
  AiFact({
    required this.id,
    required this.code,
    Map<String, Object> values = const {},
  }) : values = Map.unmodifiable({
         for (final entry in values.entries)
           entry.key: _checkedFactValue(entry.value),
       }) {
    if (!_factIdPattern.hasMatch(id)) throw ArgumentError('Bad fact id.');
    for (final key in this.values.keys) {
      if (!_factKeyPattern.hasMatch(key) || key == 'id' || key == 'code') {
        throw ArgumentError('Bad fact key.');
      }
    }
  }

  /// `f1` … `f99`; unique within one payload.
  final String id;

  /// What the fact is; sent as its name.
  final Enum code;

  /// Unmodifiable values keyed by name.
  final Map<String, Object> values;
}

/// Returns [value] (a list as an unmodifiable copy) when its type is allowed.
/// Money is an int at run time (extension type), so it cannot be told apart.
Object _checkedFactValue(Object? value) {
  if (value is int || value is bool || value is Enum) return value!;
  if (value is List && value.every((item) => item is Enum)) {
    return List<Enum>.unmodifiable(value.cast<Enum>());
  }
  throw ArgumentError('Bad fact value type.');
}

/// `{"facts":[…]}`: each fact as id, code, then its values by sorted key.
String _renderFacts(List<AiFact> facts) {
  if (facts.isEmpty) throw ArgumentError('No facts.');
  if (facts.length > maxAiFacts) throw ArgumentError('Too many facts.');
  final seen = <String>{};
  final rendered = <Map<String, Object>>[];
  for (final fact in facts) {
    if (!seen.add(fact.id)) throw ArgumentError('Duplicate fact id.');
    final keys = fact.values.keys.toList()..sort();
    rendered.add({
      'id': fact.id,
      'code': fact.code.name,
      for (final key in keys) key: _jsonFactValue(fact.values[key]!),
    });
  }
  return jsonEncode({'facts': rendered});
}

Object _jsonFactValue(Object value) => switch (value) {
  final Enum e => e.name,
  final List<Enum> list => [for (final e in list) e.name],
  _ => value,
};
