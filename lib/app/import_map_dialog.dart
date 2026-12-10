part of 'import_screen.dart';

class _MapDlg extends StatefulWidget {
  const _MapDlg(this.acctId, this.preview, this.sug, this.cands, this.act);
  final String acctId;
  final SheetTable preview;
  final CsvMapping? sug;
  final List<BankProfile> cands;
  final ImportActions act;
  @override
  State<_MapDlg> createState() => _MapDlgState();
}

class _MapDlgState extends State<_MapDlg> {
  late int _row = _initRow();
  String? _profId, _err;
  late StatementType _type =
      widget.cands.firstOrNull?.statementType ?? StatementType.bank;
  DateOrder _order = DateOrder.dayFirst;
  bool _newest = false, _busy = false;
  final Map<String, String?> _cols = {};
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    final init = widget.sug ?? widget.cands.firstOrNull?.csvMapping;
    if (init != null) _apply(init);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  int _initRow() {
    final s = widget.sug;
    if (s != null) {
      final idx = findHeaderRow(widget.preview, [
        s.dateColumn,
        s.narrationColumn,
      ]);
      if (idx != null) return idx;
    }
    for (var i = 0; i < widget.preview.rows.length; i++) {
      if (widget.preview.rows[i].where((c) => c.trim().isNotEmpty).length >=
          3) {
        return i;
      }
    }
    return 0;
  }

  List<String> get _headers {
    if (_row >= widget.preview.rows.length) return const [];
    final seen = <String>{};
    return [
      for (final c in widget.preview.rows[_row])
        if (c.trim().isNotEmpty && seen.add(c)) c,
    ];
  }

  void _apply(CsvMapping m) {
    final h = _headers;
    _order = m.dateOrder;
    _newest = m.newestFirst;
    final src = {
      'date': m.dateColumn,
      'narration': m.narrationColumn,
      'debit': m.debitColumn,
      'credit': m.creditColumn,
      'amount': m.amountColumn,
      'direction': m.directionColumn,
      'balance': m.balanceColumn,
      'reference': m.referenceColumn,
    };
    for (final e in src.entries) {
      _cols[e.key] = e.value != null && h.contains(e.value) ? e.value : null;
    }
  }

  Future<void> _submit() async {
    final d = _cols['date'],
        n = _cols['narration'],
        db = _cols['debit'],
        cr = _cols['credit'],
        a = _cols['amount'];
    final hasA = a != null, hasSep = db != null && cr != null;
    if (d == null ||
        n == null ||
        hasA == (db != null || cr != null) ||
        (!hasA && !hasSep)) {
      return setState(
        () => _err = 'Select Date, Narration, and Amount or Debit & Credit.',
      );
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final id = await widget.act.stageWithMapping(
        accountId: widget.acctId,
        mapping: CsvMapping(
          dateColumn: d,
          narrationColumn: n,
          debitColumn: db,
          creditColumn: cr,
          amountColumn: a,
          directionColumn: hasA ? _cols['direction'] : null,
          balanceColumn: _cols['balance'],
          referenceColumn: _cols['reference'],
          dateOrder: _order,
          newestFirst: _newest,
        ),
        statementType: _type,
        profileId: _profId,
        saveAsProfileName: _profId == null ? _name.text : null,
      );
      if (mounted) Navigator.pop(context, id);
    } on StateError catch (e) {
      if (mounted) setState(() => _err = e.message);
    } catch (_) {
      if (mounted) setState(() => _err = 'Could not stage statement.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _drop<T>(
    String lbl,
    T val,
    List<(T, String)> items,
    ValueChanged<T?> fn, {
    Key? k,
  }) => DropdownButtonFormField<T>(
    key: k,
    initialValue: val,
    isExpanded: true,
    decoration: InputDecoration(labelText: lbl),
    items: [
      for (final (v, t) in items)
        DropdownMenuItem(
          value: v,
          child: Text(t, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: fn,
  );

  @override
  Widget build(BuildContext context) {
    final hdrs = _headers;
    const flds = [
      ('date', 'Date *'),
      ('narration', 'Narration *'),
      ('debit', 'Debit'),
      ('credit', 'Credit'),
      ('amount', 'Amount'),
      ('direction', 'Direction'),
      ('balance', 'Balance'),
      ('reference', 'Reference'),
    ];
    return AlertDialog(
      title: const Text('Map statement columns'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              if (widget.cands.isNotEmpty)
                _drop<String?>(
                  'Matching profile',
                  _profId,
                  [
                    (null, 'Map manually'),
                    for (final p in widget.cands) (p.id, p.name),
                  ],
                  (id) => setState(() {
                    _profId = id;
                    if (id != null) {
                      final p = widget.cands.firstWhere((c) => c.id == id);
                      _type = p.statementType;
                      if (p.csvMapping != null) _apply(p.csvMapping!);
                    }
                  }),
                ),
              if (widget.preview.rows.isNotEmpty)
                _drop<int>(
                  'Header row',
                  _row,
                  [
                    for (var i = 0; i < widget.preview.rows.length; i++)
                      (
                        i,
                        'Row ${i + 1}: ${widget.preview.rows[i].take(3).join(' | ')}',
                      ),
                  ],
                  (idx) {
                    if (idx != null) {
                      setState(() {
                        _row = idx;
                        _profId = null;
                        _cols.clear();
                      });
                    }
                  },
                ),
              _drop<StatementType>('Statement type', _type, const [
                (StatementType.bank, 'Bank'),
                (StatementType.creditCard, 'Credit card'),
              ], (v) => setState(() => _type = v!)),
              _drop<DateOrder>('Date order', _order, const [
                (DateOrder.dayFirst, 'Day-first'),
                (DateOrder.monthFirst, 'Month-first'),
              ], (v) => setState(() => _order = v!)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Newest first'),
                value: _newest,
                onChanged: (v) => setState(() => _newest = v),
              ),
              for (final (k, lbl) in flds)
                _drop<String>(
                  lbl,
                  hdrs.contains(_cols[k]) ? _cols[k]! : '',
                  [('', 'None'), for (final h in hdrs) (h, h)],
                  (v) => setState(
                    () => _cols[k] = (v == null || v.isEmpty) ? null : v,
                  ),
                  k: ValueKey('map-$k-$_row-${_cols[k]}'),
                ),
              if (_profId == null)
                TextField(
                  controller: _name,
                  decoration: const InputDecoration(
                    labelText: 'Save as bank profile',
                  ),
                ),
              if (_err != null) Text(_err!),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: const Text('Stage import'),
        ),
      ],
    );
  }
}
