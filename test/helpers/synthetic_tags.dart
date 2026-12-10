/// Synthetic tags and entry-tag links (TASK-062). Invented names only.
///
/// Deterministic: links follow the order of [ledgerRows]. Covers a linked
/// archived tag, an unused non-ASCII tag, entries with two tags, and links on
/// manual, imported, derived and transfer-leg entries.
({List<Map<String, Object?>> tags, List<Map<String, Object?>> links})
syntheticTags(List<Map<String, Object?>> ledgerRows) {
  final tags = <Map<String, Object?>>[
    for (final (id, name, archived) in const [
      ('syn-tag-tax', 'Tax deductible', false),
      ('syn-tag-goa', 'Goa trip', false),
      ('syn-tag-work', 'Work reimbursable', false),
      ('syn-tag-home', 'Home renovation', false),
      ('syn-tag-wedding', 'Wedding', false),
      ('syn-tag-old', 'Old project', true),
      ('syn-tag-cafe', 'Café visits', false),
    ])
      {'id': id, 'name': name, 'archived': archived ? 1 : 0},
  ];

  final pairs = <(String, String)>{};
  void link(Map<String, Object?> row, String tagId) =>
      pairs.add((row['id']! as String, tagId));

  var derived = 0;
  var manualLegs = 0;
  var imported = 0;
  var manualPlain = 0;
  for (var i = 0; i < ledgerRows.length; i++) {
    final row = ledgerRows[i];
    if (i % 10 == 0) link(row, 'syn-tag-tax');
    if (i % 25 == 0) link(row, 'syn-tag-goa');
    final source = row['source'];
    final hasLink = row['link_group_id'] != null;
    if (source == 'derived' && derived < 5) {
      derived++;
      link(row, 'syn-tag-work');
    }
    if (source == 'manual' && hasLink && manualLegs < 5) {
      manualLegs++;
      link(row, 'syn-tag-home');
    }
    if (source == 'import' && imported < 20) {
      imported++;
      link(row, 'syn-tag-wedding');
    }
    if (source == 'manual' && !hasLink && manualPlain < 3) {
      manualPlain++;
      link(row, 'syn-tag-old');
    }
  }

  return (
    tags: tags,
    links: [
      for (final (entryId, tagId) in pairs)
        {'entry_id': entryId, 'tag_id': tagId},
    ],
  );
}
