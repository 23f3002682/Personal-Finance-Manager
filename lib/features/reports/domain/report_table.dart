import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';

/// One typed cell of a [ReportTable].
sealed class ReportCell {
  const ReportCell();
}

/// A text value (neutralised against formulas by the export writers).
final class TextCell extends ReportCell {
  const TextCell(this.text);

  final String text;

  @override
  bool operator ==(Object other) => other is TextCell && other.text == text;

  @override
  int get hashCode => Object.hash(TextCell, text);
}

/// An exact amount of money.
final class MoneyCell extends ReportCell {
  const MoneyCell(this.amount);

  final Money amount;

  @override
  bool operator ==(Object other) =>
      other is MoneyCell && other.amount == amount;

  @override
  int get hashCode => Object.hash(MoneyCell, amount.paise);
}

/// A financial date, exported as ISO `YYYY-MM-DD`.
final class DateCell extends ReportCell {
  const DateCell(this.date);

  final LocalDate date;

  @override
  bool operator ==(Object other) => other is DateCell && other.date == date;

  @override
  int get hashCode => Object.hash(DateCell, date);
}

/// A rate in integer basis points (1,234 = 12.34%).
final class PercentCell extends ReportCell {
  const PercentCell(this.basisPoints);

  final int basisPoints;

  @override
  bool operator ==(Object other) =>
      other is PercentCell && other.basisPoints == basisPoints;

  @override
  int get hashCode => Object.hash(PercentCell, basisPoints);
}

/// A non-negative count; a negative count throws ArgumentError.
final class CountCell extends ReportCell {
  CountCell(this.count) {
    if (count < 0) {
      throw ArgumentError.value(count, 'count', 'Must not be negative');
    }
  }

  final int count;

  @override
  bool operator ==(Object other) => other is CountCell && other.count == count;

  @override
  int get hashCode => Object.hash(CountCell, count);
}

/// An empty cell.
final class BlankCell extends ReportCell {
  const BlankCell();

  @override
  bool operator ==(Object other) => other is BlankCell;

  @override
  int get hashCode => (BlankCell).hashCode;
}

/// A report ready for export: title, notes, column headers and typed rows.
final class ReportTable {
  ReportTable({
    required this.title,
    List<String> notes = const [],
    required List<String> columns,
    required List<List<ReportCell>> rows,
  }) : notes = List<String>.unmodifiable(notes),
       columns = List<String>.unmodifiable(columns),
       rows = List<List<ReportCell>>.unmodifiable([
         for (final row in rows) List<ReportCell>.unmodifiable(row),
       ]) {
    // Messages are fixed text: never the title, a note, a header or a value.
    if (title.trim().isEmpty) {
      throw ArgumentError('Report title must not be blank.');
    }
    if (this.columns.isEmpty || this.columns.length > maxColumns) {
      throw ArgumentError('Report must have 1 to 256 columns.');
    }
    if (this.columns.any((header) => header.trim().isEmpty)) {
      throw ArgumentError('Report column headers must not be blank.');
    }
    if (this.notes.length > maxNotes) {
      throw ArgumentError('Report has too many notes.');
    }
    if (this.rows.length > maxRows) {
      throw ArgumentError('Report has too many rows.');
    }
    if (this.rows.any((row) => row.length != this.columns.length)) {
      throw ArgumentError('Report rows must match the columns.');
    }
  }

  static const int maxColumns = 256;
  static const int maxRows = 100000;
  static const int maxNotes = 50;

  final String title;

  /// Unmodifiable copy of the caller's notes.
  final List<String> notes;

  /// Unmodifiable copy of the caller's column headers.
  final List<String> columns;

  /// Unmodifiable copy of the caller's rows (each row unmodifiable too).
  final List<List<ReportCell>> rows;
}
