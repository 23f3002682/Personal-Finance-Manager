/// Kinds of income. Names equal the SQL CHECK values of `income_sources.type`.
enum IncomeSourceType {
  salary,
  bonus,
  interest,
  dividend,
  rent,
  freelance,
  business,
  other,
}

/// A named origin of income (an employer, a tenant, a bank).
final class IncomeSource {
  IncomeSource({
    required this.id,
    required String name,
    required this.type,
    this.archived = false,
  }) : name = name.trim() {
    if (id.trim().isEmpty) {
      throw ArgumentError('Income source id must not be blank.');
    }
    if (this.name.isEmpty) {
      throw ArgumentError('Income source name must not be blank.');
    }
    if (this.name.length > maxNameLength) {
      throw ArgumentError('Income source name is too long.');
    }
  }

  /// Longest allowed name, in characters.
  static const int maxNameLength = 80;

  final String id;

  /// Trimmed, non-blank, at most [maxNameLength] characters.
  final String name;
  final IncomeSourceType type;
  final bool archived;
}
