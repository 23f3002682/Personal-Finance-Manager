import 'dart:convert';

import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:flutter_test/flutter_test.dart';

enum _Code { alpha, beta }

enum _Tag { red, green }

AiFact _fact(String id, [Map<String, Object> values = const {}]) =>
    AiFact(id: id, code: _Code.alpha, values: values);

void main() {
  group('AiFact', () {
    test('rejects bad ids', () {
      for (final id in ['f0', 'f100', 'x1', 'F1', 'f01', '', 'f1 ']) {
        expect(() => _fact(id), throwsArgumentError, reason: id);
      }
      expect(_fact('f1').id, 'f1');
      expect(_fact('f99').id, 'f99');
    });

    test('rejects bad keys and the reserved id/code keys', () {
      for (final key in ['Bad', 'id', 'code', '1a', 'a_b', 'a' * 41, '']) {
        expect(() => _fact('f1', {key: 1}), throwsArgumentError, reason: key);
      }
      expect(_fact('f1', {'a' * 40: 1}).values, hasLength(1));
    });

    test('rejects a String, double or nested map value', () {
      for (final value in <Object>[
        'text',
        1.5,
        <String, Object>{'x': 1},
        <Object>[1],
        <Object>[_Tag.red, 'red'],
        Object(),
      ]) {
        expect(
          () => _fact('f1', {'value': value}),
          throwsArgumentError,
          reason: '$value',
        );
      }
    });

    test('rejects null (the value type does not allow it at all)', () {
      final dynamic withNull = <String, Object?>{'value': null};
      expect(
        () => _fact('f1', withNull as Map<String, Object>),
        throwsA(isA<TypeError>()),
      );
    });

    // Money(1) is rejected at compile time: the extension type `Money` is not
    // a subtype of Object, so `{'value': const Money(1)}` does not compile as
    // a `Map<String, Object>` (map_value_type_not_assignable). At run time it
    // would be an int, so no run-time check could tell it apart.

    test('accepts int, bool, Enum and List<Enum>; values are unmodifiable', () {
      final tags = [_Tag.green, _Tag.red];
      final fact = _fact('f1', {'n': -3, 'b': true, 'e': _Tag.red, 'l': tags});
      tags.add(_Tag.red);
      expect(fact.values['l'], [_Tag.green, _Tag.red]);
      expect(() => fact.values['n'] = 1, throwsUnsupportedError);
      expect(
        () => (fact.values['l']! as List<Enum>).add(_Tag.red),
        throwsUnsupportedError,
      );
      expect(_fact('f2', {'l': const <Enum>[]}).values['l'], isEmpty);
    });
  });

  group('AiPayload.facts', () {
    test('rejects an empty list, 33 facts and a repeated id', () {
      expect(() => AiPayload.facts(const []), throwsArgumentError);
      expect(
        () => AiPayload.facts([for (var i = 1; i <= 33; i++) _fact('f$i')]),
        throwsArgumentError,
      );
      expect(
        AiPayload.facts([for (var i = 1; i <= 32; i++) _fact('f$i')]).body,
        isNotEmpty,
      );
      expect(
        () => AiPayload.facts([_fact('f1'), _fact('f2'), _fact('f1')]),
        throwsArgumentError,
      );
    });

    test('renders id, code, then values by sorted key', () {
      final payload = AiPayload.facts([
        AiFact(
          id: 'f1',
          code: _Code.beta,
          values: {
            'zeta': 2,
            'alpha': false,
            'mid': _Tag.green,
            'list': [_Tag.red, _Tag.green],
          },
        ),
        _fact('f2'),
      ]);
      expect(
        payload.body,
        '{"facts":[{"id":"f1","code":"beta","alpha":false,'
        '"list":["red","green"],"mid":"green","zeta":2},'
        '{"id":"f2","code":"alpha"}]}',
      );
      expect(jsonDecode(payload.body), isA<Map<String, Object?>>());
    });

    test('same facts in a different insertion order give identical bytes', () {
      final a = AiPayload.facts([
        _fact('f1', {'b': 1, 'a': true, 'c': _Tag.red}),
      ]);
      final b = AiPayload.facts([
        _fact('f1', {'c': _Tag.red, 'a': true, 'b': 1}),
      ]);
      expect(a.body, b.body);
      expect(a.sha256Hex, b.sha256Hex);
    });
  });
}
