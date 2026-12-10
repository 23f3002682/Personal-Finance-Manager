import 'package:expense_manager/features/tags/domain/tag.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher _argumentError(String message) =>
    throwsA(isA<ArgumentError>().having((e) => e.message, 'message', message));

const _blank = 'Tag name must not be blank.';
const _control = 'Tag name must not contain control characters.';
const _tooLong = 'Tag name is too long.';

void main() {
  group('normalizeTagName', () {
    test('collapses whitespace runs and trims', () {
      expect(normalizeTagName('  Goa \t\n trip  '), 'Goa trip');
    });

    test('an internal non-breaking space becomes an ASCII space', () {
      expect(normalizeTagName('Goa trip'), 'Goa trip');
    });

    test('keeps a name that is already normalised', () {
      expect(normalizeTagName('Café visits'), 'Café visits');
    });

    test('blank names are refused', () {
      expect(() => normalizeTagName(''), _argumentError(_blank));
      expect(() => normalizeTagName('   '), _argumentError(_blank));
      expect(() => normalizeTagName('\t'), _argumentError(_blank));
    });

    test('C0 control characters are refused', () {
      expect(() => normalizeTagName('a\u0001b'), _argumentError(_control));
      expect(() => normalizeTagName('a\u001Fb'), _argumentError(_control));
    });

    test('DEL and C1 control characters are refused', () {
      // U+0085 is not matched by Dart `\s`, so it reaches the control check.
      expect(() => normalizeTagName('a\u0085b'), _argumentError(_control));
      expect(() => normalizeTagName('a\u007Fb'), _argumentError(_control));
      expect(() => normalizeTagName('a\u009Fb'), _argumentError(_control));
    });

    test('exactly 40 runes is accepted; 41 is too long', () {
      final forty = 'a' * maxTagNameRunes;
      expect(normalizeTagName(forty), forty);
      expect(() => normalizeTagName('${forty}b'), _argumentError(_tooLong));
    });

    test('length counts runes, not UTF-16 units', () {
      final emoji = '\u{1F334}' * 40;
      expect(emoji.length, 80);
      expect(normalizeTagName(emoji), emoji);
      expect(
        () => normalizeTagName('$emoji\u{1F334}'),
        _argumentError(_tooLong),
      );
    });

    test('length is measured after whitespace is collapsed', () {
      final padded = '  ${'a' * 20}     ${'b' * 19}  ';
      expect(normalizeTagName(padded).runes.length, 40);
    });

    test('error texts never contain the name', () {
      for (final raw in ['Secret\u0001place', 'Secret place ${'x' * 40}']) {
        try {
          normalizeTagName(raw);
          fail('expected an error');
        } on ArgumentError catch (e) {
          expect(e.toString(), isNot(contains('Secret')));
        }
      }
    });
  });

  group('tagNameKey', () {
    test('folds ASCII case only', () {
      expect(tagNameKey('Goa TRIP'), tagNameKey('goa trip'));
      expect(tagNameKey('Goa TRIP'), 'goa trip');
    });

    test('non-ASCII letters keep their case (SQLite NOCASE limit)', () {
      expect(tagNameKey('Éclair'), isNot(tagNameKey('éclair')));
      expect(tagNameKey('Éclair'), 'Éclair');
    });

    test('leaves digits and symbols unchanged', () {
      expect(tagNameKey('Q1 [2026] @Home'), 'q1 [2026] @home');
    });
  });

  group('Tag', () {
    test('stores the normalised name', () {
      final tag = Tag(id: 't1', name: '  Goa   trip ');
      expect(tag.id, 't1');
      expect(tag.name, 'Goa trip');
      expect(tag.archived, isFalse);
      expect(Tag(id: 't2', name: 'Old', archived: true).archived, isTrue);
    });

    test('a blank id is refused', () {
      expect(
        () => Tag(id: ' ', name: 'Goa trip'),
        _argumentError('Tag id must not be blank.'),
      );
      expect(
        () => Tag(id: '', name: 'Goa trip'),
        _argumentError('Tag id must not be blank.'),
      );
    });

    test('an invalid name is refused', () {
      expect(() => Tag(id: 't1', name: ' '), _argumentError(_blank));
    });

    test('has no value equality and no name in toString', () {
      final a = Tag(id: 't1', name: 'Goa trip');
      final b = Tag(id: 't1', name: 'Goa trip');
      expect(a == b, isFalse);
      expect(a.toString(), isNot(contains('Goa')));
    });
  });
}
