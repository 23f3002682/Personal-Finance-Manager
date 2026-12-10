import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('defaults are clean', () {
    final flags = ReportFlags();
    expect(flags.unclassifiedCount, 0);
    expect(flags.incompleteStatementMonths, 0);
    expect(flags.missingStatementMonths, 0);
    expect(flags.unknownValues, isFalse);
    expect(flags.staleValues, isFalse);
    expect(flags.estimatedValues, isFalse);
    expect(flags.inTransit, isFalse);
    expect(flags.provisional, isFalse);
    expect(flags.incompleteStatements, isFalse);
    expect(flags.missingStatements, isFalse);
    expect(flags.isClean, isTrue);
    expect(ReportFlags.none, flags);
    expect(ReportFlags.none.isClean, isTrue);
  });

  test('a negative count throws ArgumentError', () {
    expect(() => ReportFlags(unclassifiedCount: -1), throwsArgumentError);
    expect(
      () => ReportFlags(incompleteStatementMonths: -1),
      throwsArgumentError,
    );
    expect(() => ReportFlags(missingStatementMonths: -1), throwsArgumentError);
  });

  test('getters follow the counts', () {
    expect(ReportFlags(unclassifiedCount: 2).provisional, isTrue);
    expect(
      ReportFlags(incompleteStatementMonths: 1).incompleteStatements,
      isTrue,
    );
    expect(ReportFlags(missingStatementMonths: 3).missingStatements, isTrue);
  });

  test('isClean is false when any single field is set', () {
    final dirty = [
      ReportFlags(unclassifiedCount: 1),
      ReportFlags(incompleteStatementMonths: 1),
      ReportFlags(missingStatementMonths: 1),
      ReportFlags(unknownValues: true),
      ReportFlags(staleValues: true),
      ReportFlags(estimatedValues: true),
      ReportFlags(inTransit: true),
    ];
    for (final flags in dirty) {
      expect(flags.isClean, isFalse);
    }
  });

  test('merge adds counts', () {
    final merged =
        ReportFlags(
          unclassifiedCount: 1,
          incompleteStatementMonths: 2,
          missingStatementMonths: 3,
        ).merge(
          ReportFlags(
            unclassifiedCount: 10,
            incompleteStatementMonths: 20,
            missingStatementMonths: 30,
          ),
        );
    expect(merged.unclassifiedCount, 11);
    expect(merged.incompleteStatementMonths, 22);
    expect(merged.missingStatementMonths, 33);
  });

  group('merge ORs every boolean', () {
    final cases = <String, ReportFlags Function(bool)>{
      'unknownValues': (v) => ReportFlags(unknownValues: v),
      'staleValues': (v) => ReportFlags(staleValues: v),
      'estimatedValues': (v) => ReportFlags(estimatedValues: v),
      'inTransit': (v) => ReportFlags(inTransit: v),
    };
    for (final entry in cases.entries) {
      test(entry.key, () {
        final set = entry.value(true);
        final unset = entry.value(false);
        expect(set.merge(unset), set);
        expect(unset.merge(set), set);
        expect(set.merge(set), set);
        expect(unset.merge(unset), unset);
      });
    }
  });

  test('merge with none is identity', () {
    final flags = ReportFlags(unclassifiedCount: 4, staleValues: true);
    expect(flags.merge(ReportFlags.none), flags);
    expect(ReportFlags.none.merge(flags), flags);
  });

  test('equality and hashCode cover every field', () {
    ReportFlags all() => ReportFlags(
      unclassifiedCount: 1,
      incompleteStatementMonths: 2,
      missingStatementMonths: 3,
      unknownValues: true,
      staleValues: true,
      estimatedValues: true,
      inTransit: true,
    );
    expect(all(), all());
    expect(all().hashCode, all().hashCode);
    final others = [
      ReportFlags(unclassifiedCount: 1),
      ReportFlags(incompleteStatementMonths: 1),
      ReportFlags(missingStatementMonths: 1),
      ReportFlags(unknownValues: true),
      ReportFlags(staleValues: true),
      ReportFlags(estimatedValues: true),
      ReportFlags(inTransit: true),
    ];
    for (var i = 0; i < others.length; i++) {
      expect(others[i] == ReportFlags.none, isFalse);
      for (var j = i + 1; j < others.length; j++) {
        expect(others[i] == others[j], isFalse);
      }
    }
  });
}
