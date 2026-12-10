import 'dart:convert';

import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/cas_evidence.dart';
import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

CasBatchEvidence _full() => CasBatchEvidence(
  parserVersion: 'synthetic-1',
  ready: 2,
  nothingToDo: 1,
  blocked: 1,
  blockedSchemes: const [(folio: 1, scheme: 0, issue: 'continuityGap')],
  txnsCreated: 5,
  duplicatesSkipped: 3,
  ignoredLines: 4,
  createdInstrumentIds: const ['i-1', 'i-2'],
  createdHoldingIds: const ['h-1', 'h-2', 'h-3'],
  insertedPrices: [
    (instrumentId: 'i-1', date: d('2026-09-30')),
    (instrumentId: 'i-2', date: d('2024-02-29')),
  ],
);

const CasBatchEvidence _empty = CasBatchEvidence(
  parserVersion: 'p',
  ready: 0,
  nothingToDo: 0,
  blocked: 0,
  blockedSchemes: [],
  txnsCreated: 0,
  duplicatesSkipped: 0,
  ignoredLines: 0,
  createdInstrumentIds: [],
  createdHoldingIds: [],
  insertedPrices: [],
);

void _expectSame(CasBatchEvidence? a, CasBatchEvidence b) {
  expect(a, isNotNull);
  expect(a!.parserVersion, b.parserVersion);
  expect(a.ready, b.ready);
  expect(a.nothingToDo, b.nothingToDo);
  expect(a.blocked, b.blocked);
  expect(a.blockedSchemes, b.blockedSchemes);
  expect(a.txnsCreated, b.txnsCreated);
  expect(a.duplicatesSkipped, b.duplicatesSkipped);
  expect(a.ignoredLines, b.ignoredLines);
  expect(a.createdInstrumentIds, b.createdInstrumentIds);
  expect(a.createdHoldingIds, b.createdHoldingIds);
  expect(a.insertedPrices, b.insertedPrices);
}

/// The full evidence JSON with [key] replaced by [value] (or removed when [remove]).
String _with(String key, Object? value, {bool remove = false}) {
  final map = jsonDecode(_full().toJsonString()) as Map<String, Object?>;
  if (remove) {
    map.remove(key);
  } else {
    map[key] = value;
  }
  return jsonEncode(map);
}

void main() {
  group('CasBatchEvidence', () {
    test('JSON has the documented keys in order', () {
      expect(
        _full().toJsonString(),
        '{"version":1,"parser":"synthetic-1","ready":2,"nothingToDo":1,'
        '"blocked":1,"blockedSchemes":[{"folio":1,"scheme":0,'
        '"issue":"continuityGap"}],"txnsCreated":5,"duplicatesSkipped":3,'
        '"ignoredLines":4,"createdInstrumentIds":["i-1","i-2"],'
        '"createdHoldingIds":["h-1","h-2","h-3"],"insertedPrices":'
        '[{"instrumentId":"i-1","date":"2026-09-30"},'
        '{"instrumentId":"i-2","date":"2024-02-29"}]}',
      );
    });

    test('round-trips with every field filled', () {
      final parsed = CasBatchEvidence.tryParse(_full().toJsonString());
      _expectSame(parsed, _full());
      expect(parsed!.toJsonString(), _full().toJsonString());
    });

    test('round-trips with empty lists', () {
      _expectSame(CasBatchEvidence.tryParse(_empty.toJsonString()), _empty);
    });

    test('tryParse → null for every malformed shape, never throws', () {
      final bad = <String, String>{
        'empty text': '',
        'not JSON': '{',
        'a list': '[]',
        'empty object': '{}',
        'version 2': _with('version', 2),
        'version 1.0': _with('version', 1.0),
        'missing key': _with('ignoredLines', null, remove: true),
        'extra key': _with('folio', 'x'),
        'negative count': _with('ready', -1),
        'count as text': _with('ready', '1'),
        'parser not text': _with('parser', 1),
        'ids not a list': _with('createdHoldingIds', 'h-1'),
        'id not text': _with('createdInstrumentIds', [1]),
        'bad date': _with('insertedPrices', [
          {'instrumentId': 'i-1', 'date': '2026-02-30'},
        ]),
        'price extra key': _with('insertedPrices', [
          {'instrumentId': 'i-1', 'date': '2026-02-27', 'price': 1},
        ]),
        'blocked missing key': _with('blockedSchemes', [
          {'folio': 0, 'scheme': 0},
        ]),
        'blocked negative index': _with('blockedSchemes', [
          {'folio': -1, 'scheme': 0, 'issue': 'continuityGap'},
        ]),
        'blocked unknown code': _with('blockedSchemes', [
          {'folio': 0, 'scheme': 0, 'issue': 'noSuchCode'},
        ]),
      };
      for (final e in bad.entries) {
        expect(CasBatchEvidence.tryParse(e.value), isNull, reason: e.key);
      }
    });

    test('a batch JSON carries no folio, ISIN or scheme name', () {
      final json = _full().toJsonString();
      for (final secret in [
        synFolio,
        synFolio2,
        synIsin,
        synIsin2,
        synSchemeName,
        synSchemeName2,
        synRawText,
      ]) {
        expect(json.contains(secret), isFalse);
      }
    });
  });

  group('casTxnEvidenceJson', () {
    test('a file row stores its line and raw text', () {
      const raw = 'SYNTHETIC "QUOTED" ROW\nSECOND LINE';
      final row = PlannedCasTxn.fromParsed(
        casSip('2026-05-10', line: 42, rawText: raw),
      );
      final json = casTxnEvidenceJson(row);
      expect(jsonDecode(json), {'line': 42, 'raw': raw});
      expect(json, startsWith('{"line":42,"raw":'));
    });

    test('the derived opening stores only its origin', () {
      final row = PlannedCasTxn(
        date: d('2026-03-31'),
        type: InvestmentTxnType.opening,
        units: const Units(unit),
      );
      expect(casTxnEvidenceJson(row), '{"derived":"opening"}');
    });

    test('a file row without raw text → ArgumentError', () {
      final row = PlannedCasTxn(
        date: d('2026-05-10'),
        type: InvestmentTxnType.sip,
        units: const Units(unit),
        sourceLine: 3,
      );
      expect(() => casTxnEvidenceJson(row), throwsArgumentError);
    });
  });

  group('isCasTxnEvidenceJson', () {
    const sip = InvestmentTxnType.sip;
    const opening = InvestmentTxnType.opening;

    test('round-trips what casTxnEvidenceJson writes', () {
      final file = PlannedCasTxn.fromParsed(
        casSip('2026-05-10', line: 42, rawText: 'SYNTHETIC "Q" ROW\nNEXT'),
      );
      expect(isCasTxnEvidenceJson(casTxnEvidenceJson(file), type: sip), isTrue);
      final derived = PlannedCasTxn(
        date: d('2026-03-31'),
        type: opening,
        units: const Units(unit),
      );
      expect(
        isCasTxnEvidenceJson(casTxnEvidenceJson(derived), type: opening),
        isTrue,
      );
    });

    test('an empty raw text and either key order are accepted', () {
      expect(isCasTxnEvidenceJson('{"line":1,"raw":""}', type: sip), isTrue);
      expect(isCasTxnEvidenceJson('{"raw":"x","line":7}', type: sip), isTrue);
    });

    final refused = <String, (String, InvestmentTxnType)>{
      'empty object': ('{}', sip),
      'list': ('[]', sip),
      'string': ('"x"', sip),
      'not JSON': ('not json', sip),
      'line 0': ('{"line":0,"raw":"x"}', sip),
      'line -1': ('{"line":-1,"raw":"x"}', sip),
      'line 1.0': ('{"line":1.0,"raw":"x"}', sip),
      'line "1"': ('{"line":"1","raw":"x"}', sip),
      'line null': ('{"line":null,"raw":"x"}', sip),
      'no raw': ('{"line":1}', sip),
      'no line': ('{"raw":"x"}', sip),
      'raw null': ('{"line":1,"raw":null}', sip),
      'extra key': ('{"line":1,"raw":"x","extra":1}', sip),
      'derived shape on a sip': ('{"derived":"opening"}', sip),
      'file shape on an opening': ('{"line":1,"raw":"x"}', opening),
      'derived closing on an opening': ('{"derived":"closing"}', opening),
      'derived plus line on an opening': (
        '{"derived":"opening","line":1}',
        opening,
      ),
      'empty object on an opening': ('{}', opening),
    };
    for (final MapEntry(key: name, value: (json, type)) in refused.entries) {
      test('refuses $name', () {
        expect(isCasTxnEvidenceJson(json, type: type), isFalse);
      });
    }

    test('never throws', () {
      for (final (json, type) in refused.values) {
        expect(() => isCasTxnEvidenceJson(json, type: type), returnsNormally);
      }
    });
  });
}
