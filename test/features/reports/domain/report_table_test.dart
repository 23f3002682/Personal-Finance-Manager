import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/domain/report_table.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher _argumentError(String message) =>
    isA<ArgumentError>().having((e) => e.message, 'message', message);

List<String> _headers(int count) => [for (var i = 0; i < count; i++) 'C$i'];

void main() {
  group('ReportTable validation', () {
    ReportTable build({
      String title = 'Report',
      List<String> notes = const [],
      List<String> columns = const ['A', 'B'],
      List<List<ReportCell>>? rows,
    }) => ReportTable(
      title: title,
      notes: notes,
      columns: columns,
      rows: rows ?? const [],
    );

    test('a blank title is rejected with a fixed message', () {
      for (final title in ['', '   ', '\t\n']) {
        expect(
          () => build(title: title),
          throwsA(_argumentError('Report title must not be blank.')),
        );
      }
    });

    test('zero columns is rejected', () {
      expect(
        () => build(columns: const []),
        throwsA(_argumentError('Report must have 1 to 256 columns.')),
      );
    });

    test('exactly maxColumns columns is fine and one more fails', () {
      final ok = build(
        columns: _headers(ReportTable.maxColumns),
        rows: [List.filled(ReportTable.maxColumns, const BlankCell())],
      );
      expect(ok.columns, hasLength(256));
      expect(
        () => build(columns: _headers(ReportTable.maxColumns + 1)),
        throwsA(_argumentError('Report must have 1 to 256 columns.')),
      );
    });

    test('a blank column header is rejected', () {
      expect(
        () => build(columns: const ['Secret header', '  ']),
        throwsA(_argumentError('Report column headers must not be blank.')),
      );
    });

    test('exactly maxNotes notes is fine and one more fails', () {
      final ok = build(notes: List.filled(ReportTable.maxNotes, 'n'));
      expect(ok.notes, hasLength(50));
      expect(
        () => build(notes: List.filled(ReportTable.maxNotes + 1, 'n')),
        throwsA(_argumentError('Report has too many notes.')),
      );
    });

    test('empty notes are allowed', () {
      expect(build(notes: const ['', 'x']).notes, ['', 'x']);
    });

    test('more than maxRows rows is rejected', () {
      final row = <ReportCell>[const BlankCell(), const BlankCell()];
      final ok = build(rows: List.filled(ReportTable.maxRows, row));
      expect(ok.rows, hasLength(100000));
      expect(
        () => build(rows: List.filled(ReportTable.maxRows + 1, row)),
        throwsA(_argumentError('Report has too many rows.')),
      );
    });

    test('a row one cell short or one cell long is rejected', () {
      expect(
        () => build(
          rows: [
            [const TextCell('only one')],
          ],
        ),
        throwsA(_argumentError('Report rows must match the columns.')),
      );
      expect(
        () => build(
          rows: [
            [const BlankCell(), const BlankCell(), const BlankCell()],
          ],
        ),
        throwsA(_argumentError('Report rows must match the columns.')),
      );
    });

    test('zero rows is valid', () {
      expect(build().rows, isEmpty);
    });

    test('messages never contain user text', () {
      const secret = 'ACME-SECRET-123';
      final attempts = <void Function()>[
        () => build(title: ' ', notes: const [secret]),
        () => build(columns: const [secret, ' ']),
        () => build(
          title: secret,
          rows: [
            [const TextCell(secret)],
          ],
        ),
      ];
      for (final attempt in attempts) {
        try {
          attempt();
          fail('expected an ArgumentError');
        } on ArgumentError catch (e) {
          expect(e.toString(), isNot(contains(secret)));
        }
      }
    });
  });

  group('ReportTable lists are unmodifiable copies', () {
    test('mutating the caller lists afterwards changes nothing', () {
      final notes = ['n1'];
      final columns = ['A'];
      final row = <ReportCell>[const TextCell('x')];
      final rows = [row];
      final table = ReportTable(
        title: 'T',
        notes: notes,
        columns: columns,
        rows: rows,
      );

      notes.add('n2');
      columns[0] = 'changed';
      row[0] = const TextCell('changed');
      rows.add([const BlankCell()]);

      expect(table.notes, ['n1']);
      expect(table.columns, ['A']);
      expect(table.rows, hasLength(1));
      expect(table.rows.single.single, const TextCell('x'));
    });

    test('the table lists throw on add', () {
      final table = ReportTable(
        title: 'T',
        notes: const ['n'],
        columns: const ['A'],
        rows: [
          [const TextCell('x')],
        ],
      );
      expect(() => table.notes.add('y'), throwsUnsupportedError);
      expect(() => table.columns.add('B'), throwsUnsupportedError);
      expect(() => table.rows.add([]), throwsUnsupportedError);
      expect(
        () => table.rows.first.add(const BlankCell()),
        throwsUnsupportedError,
      );
    });
  });

  group('CountCell', () {
    test('a negative count throws ArgumentError.value', () {
      expect(
        () => CountCell(-1),
        throwsA(
          isA<ArgumentError>()
              .having((e) => e.name, 'name', 'count')
              .having((e) => e.invalidValue, 'invalidValue', -1)
              .having((e) => e.message, 'message', 'Must not be negative'),
        ),
      );
    });

    test('zero is allowed', () {
      expect(CountCell(0).count, 0);
    });
  });

  group('cell equality', () {
    void expectEqual(ReportCell a, ReportCell b) {
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    }

    test('TextCell', () {
      expectEqual(const TextCell('a'), const TextCell('a'));
      expect(const TextCell('a'), isNot(const TextCell('b')));
    });

    test('MoneyCell', () {
      // Non-const so identity cannot make the test pass.
      expectEqual(MoneyCell(Money(int.parse('5'))), const MoneyCell(Money(5)));
      expect(const MoneyCell(Money(5)), isNot(const MoneyCell(Money(-5))));
    });

    test('DateCell', () {
      expectEqual(
        DateCell(LocalDate(2026, 3, 31)),
        DateCell(LocalDate(2026, 3, 31)),
      );
      expect(
        DateCell(LocalDate(2026, 3, 31)),
        isNot(DateCell(LocalDate(2026, 4, 1))),
      );
    });

    test('PercentCell', () {
      expectEqual(PercentCell(int.parse('1234')), const PercentCell(1234));
      expect(const PercentCell(1234), isNot(const PercentCell(-1234)));
    });

    test('CountCell', () {
      expectEqual(CountCell(3), CountCell(3));
      expect(CountCell(3), isNot(CountCell(4)));
    });

    test('BlankCell instances are all equal', () {
      // A non-const instance, so equality is by value, not identity.
      // ignore: prefer_const_constructors
      expectEqual(BlankCell(), const BlankCell());
    });

    test('cells of different types are never equal', () {
      expect(const TextCell('5'), isNot(CountCell(5)));
      expect(CountCell(5), isNot(const PercentCell(5)));
      expect(const PercentCell(5), isNot(const MoneyCell(Money(5))));
      expect(const TextCell(''), isNot(const BlankCell()));
    });
  });
}
