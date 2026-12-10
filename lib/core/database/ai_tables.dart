import 'package:drift/drift.dart';

import 'app_database.dart';

/// AI text over app-computed insights (G-02): a regenerable cache, not backed up (D-067 d).
@DataClassName('AiInsightRow')
class AiInsights extends IdTable {
  TextColumn get ownerId => text()
      .references(Profiles, #id)
      .withDefault(const Constant(defaultProfileId))();
  TextColumn get month => text().nullable()();
  TextColumn get kind => text()();
  TextColumn get inputHash => text()();
  TextColumn get promptVersion => text()();
  TextColumn get model => text()();
  TextColumn get textOrJson => text()();
  TextColumn get createdAt => text()();
  @override
  List<String> get customConstraints => [
    "CHECK (kind IN ('monthlyReview'))",
    "CHECK (kind != 'monthlyReview' OR month IS NOT NULL)",
    "CHECK (month IS NULL OR (length(month) = 7 AND month GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]' AND substr(month, 1, 4) BETWEEN '0001' AND '9999' AND substr(month, 6, 2) BETWEEN '01' AND '12'))",
    "CHECK (length(input_hash) = 64 AND input_hash NOT GLOB '*[^0-9a-f]*')",
    'CHECK (length(trim(prompt_version)) > 0)',
    'CHECK (length(trim(model)) > 0)',
    'CHECK (length(text_or_json) BETWEEN 1 AND 16000)',
    'UNIQUE (owner_id, kind, month)',
  ];
}
