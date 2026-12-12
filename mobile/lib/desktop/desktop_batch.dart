import 'package:flutter/material.dart';
import '../bill.dart';
import '../client_ledger.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';

const _keys = ['client_id', 'direction', 'invoice_kind', 'category', 'tags'];

class _Suggestion {
  final DesktopDoc doc;
  final String reason;
  final Map<String, String> values;
  bool selected = false;
  bool confirmed = false;
  _Suggestion(Map<String, dynamic> row)
    : doc = DesktopDoc.fromJson(row),
      reason = row['reason'] ?? '',
      values = {
        for (final k in _keys)
          k: '${row['suggested']?[k] ?? row['fields'][k] ?? ''}',
      };
  Map<String, Object> payload() => {
    'id': doc.id,
    'revision': doc.revision,
    'fields': values,
    if (confirmed && values['client_id']!.isNotEmpty) 'confirm_client': true,
  };
}

class DesktopBatchDialog extends StatefulWidget {
  final DesktopApiClient api;
  final List<DesktopDoc> docs;
  const DesktopBatchDialog({super.key, required this.api, required this.docs});
  @override
  State<DesktopBatchDialog> createState() => _DesktopBatchDialogState();
}

class _DesktopBatchDialogState extends State<DesktopBatchDialog> {
  late final int _epoch = widget.api.epoch;
  late final _ids = widget.docs
      .where((d) => d.status == 'review')
      .map((d) => d.id)
      .toSet()
      .toList();
  List<_Suggestion> _rows = [];
  Map<String, String> _owners = {};
  bool _busy = false;
  int _offset = 0;
  String _error = '';
  ({bool approved, int updated})? _result;
  List<String> _skips = [];
  List<_Suggestion> get _selected => _rows.where((r) => r.selected).toList();
  @override
  void initState() {
    super.initState();
    _load(0);
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy || widget.api.epoch != _epoch) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await task();
    } on DesktopApiException catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<String> _skipped(Map<String, dynamic> data) => [
    for (final item in data['skipped'] ?? [])
      "#${item['id']} · ${item['reason']}",
  ];
  Future<void> _load(int offset) => _run(() async {
    final data = await widget.api.batchSuggestions(
      _ids.skip(offset).take(500).toList(),
    );
    if (!mounted || widget.api.epoch != _epoch) return;
    final clients = await widget.api.listClients();
    if (!mounted || widget.api.epoch != _epoch) return;
    _owners = {
      for (final c in clients)
        if (c.active) '${c.id}': c.name,
    };
    _rows = [for (final item in data['items']) _Suggestion(item)];
    _offset = offset;
    _skips = _skipped(data);
    _result = null;
  });
  String _summary(Map<String, String> f) {
    final id = f['client_id'] ?? '';
    final name = id.isEmpty
        ? tr('Unspecified')
        : _owners[id] ?? f['client_name'] ?? '#$id';
    return [
      tr('Assigned company: {0}', [name]),
      directionLabel(f['direction'] ?? ''),
      for (final k in _keys.skip(2))
        if ((f[k] ?? '').isNotEmpty)
          switch (k) {
            'category' => categoryLabel(f[k]!),
            'invoice_kind' => invoiceKindLabel(f[k]!),
            _ => f[k]!,
          },
    ].join(' · ');
  }

  Future<void> _edit(List<_Suggestion> rows, {bool bulk = false}) async {
    final changes = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) =>
          _Editor(owners: _owners, initial: bulk ? null : rows.single.values),
    );
    if (!mounted || changes == null) return;
    setState(() {
      for (final row in rows) {
        final owner = changes['client_id'];
        if (owner != null && owner != row.values['client_id']) {
          row.confirmed = false;
        }
        row.values.addAll(changes);
        row.selected = true;
      }
    });
  }

  Future<void> _submit(bool approve) async {
    final selected = _selected;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          approve
              ? tr('Confirm review for {0} documents?', [selected.length])
              : tr('Save {0} documents as drafts?', [selected.length]),
        ),
        content: Text(
          tr('{0} {1}', [
            selected.every((row) => row.confirmed)
                ? tr('You confirmed the selected companies.')
                : tr(
                    'Documents with unconfirmed company changes or conflicts may be skipped.',
                  ),
            approve
                ? tr('Documents that pass validation will enter the ledger.')
                : tr('Documents will still need review.'),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              approve ? tr('Confirm approval') : tr('Confirm saving drafts'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    await _run(() async {
      final data = await widget.api.batchReview([
        for (final row in selected) row.payload(),
      ], approve: approve);
      if (!mounted || widget.api.epoch != _epoch) return;
      final updated = (data['updated'] as List).toSet();
      _rows.removeWhere((r) => updated.contains(r.doc.id));
      _skips = _skipped(data);
      _result = (approved: approve, updated: updated.length);
    });
  }

  Widget _row(_Suggestion r) {
    final doc = r.doc;
    return Row(
      children: [
        Checkbox(
          value: r.selected,
          onChanged: (v) => setState(() => r.selected = v!),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '#${doc.id} ${doc.name} · ${doc.displayTitle} · ${doc.fields['number']} · ${doc.fields['total']} ${doc.currencyCode}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Text(
                tr('Current · {0}', [_summary(doc.fields)]),
                style: context.deskMeta,
              ),
              Text(tr('Proposed · {0}', [_summary(r.values)])),
              if (r.reason.isNotEmpty)
                Text(
                  tr('Suggestion based on: {0}', [
                    classificationReasonLabel(r.reason),
                  ]),
                  style: context.deskMeta,
                ),
              if (doc.issues.isNotEmpty)
                Text(
                  tr('Initial checks: {0}', [
                    doc.issues.map(serviceLabel).join(tr(' / ')),
                  ]),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
        SizedBox(
          width: 200,
          child: CheckboxListTile(
            key: Key('batch-confirm-client-${doc.id}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: r.confirmed,
            onChanged: r.values['client_id']!.isEmpty
                ? null
                : (v) => setState(() => r.confirmed = v!),
            title: Text(tr('Confirm selected company')),
          ),
        ),
        TextButton(onPressed: () => _edit([r]), child: Text(tr('Edit'))),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = _selected.length;
    final locked = _busy || count == 0;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(tr('Batch review')),
        content: SizedBox(
          width: 980,
          height: 620,
          child: AbsorbPointer(
            absorbing: _busy,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(
                    'Previewing only the filtered documents awaiting review. Editing selects a document automatically. All submissions are revalidated.',
                  ),
                  style: context.deskMeta,
                ),
                if (_busy) const LinearProgressIndicator(),
                if (_error.isNotEmpty)
                  TextButton(
                    onPressed: count == 0 ? () => _load(_offset) : null,
                    child: Text(
                      count == 0 ? tr('{0} · Retry', [_error]) : _error,
                    ),
                  ),
                if (_result case final result?)
                  Text(
                    tr('{0}: {1}, skipped: {2}', [
                      result.approved ? tr('Reviewed') : tr('Drafts saved'),
                      result.updated,
                      _skips.length,
                    ]),
                  ),
                if (_skips.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 86),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final s in _skips) Text(tr('Skipped {0}', [s])),
                      ],
                    ),
                  ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Checkbox(
                      value: count > 0 && count == _rows.length,
                      onChanged: (v) => setState(() {
                        for (final r in _rows) {
                          r.selected = v!;
                        }
                      }),
                    ),
                    Text(
                      tr('Select all on this page ({0}/{1})', [
                        count,
                        _rows.length,
                      ]),
                    ),
                    TextButton(
                      onPressed: locked
                          ? null
                          : () => _edit(_selected, bulk: true),
                      child: Text(tr('Bulk edit')),
                    ),
                    if (_ids.length > 500) ...[
                      Text(
                        tr(
                          'Page {0} · Changing pages discards unsubmitted edits',
                          [_offset ~/ 500 + 1],
                        ),
                      ),
                      TextButton(
                        onPressed: _offset > 0
                            ? () => _load(_offset - 500)
                            : null,
                        child: Text(tr('Previous page')),
                      ),
                      TextButton(
                        onPressed: _offset + 500 < _ids.length
                            ? () => _load(_offset + 500)
                            : null,
                        child: Text(tr('Next page')),
                      ),
                    ],
                  ],
                ),
                Expanded(
                  child: !_busy && _rows.isEmpty && _error.isEmpty
                      ? Center(
                          child: Text(
                            tr('No pending suggestions on this page'),
                          ),
                        )
                      : ListView.separated(
                          itemCount: _rows.length,
                          itemBuilder: (_, i) => _row(_rows[i]),
                          separatorBuilder: (_, i) => const Divider(),
                        ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(tr('Close')),
          ),
          OutlinedButton(
            onPressed: locked ? null : () => _submit(false),
            child: Text(tr('Save draft')),
          ),
          FilledButton(
            onPressed: locked ? null : () => _submit(true),
            child: Text(tr('Confirm review')),
          ),
        ],
      ),
    );
  }
}

class _Editor extends StatefulWidget {
  final Map<String, String> owners;
  final Map<String, String>? initial;
  const _Editor({required this.owners, this.initial});
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final values = <String, String>{...?widget.initial};
  Widget _select(String key, String label, Map<String, String> options) {
    final current = values[key];
    return DropdownButtonFormField<String>(
      key: Key('batch-$key'),
      initialValue: current,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      hint: Text(tr('Keep each suggestion')),
      items: [
        DropdownMenuItem(value: '', child: Text(tr('Unspecified'))),
        for (final entry in options.entries)
          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
        if (current != null &&
            current.isNotEmpty &&
            !options.containsKey(current))
          DropdownMenuItem(value: current, child: Text(current)),
      ],
      onChanged: (v) => values[key] = v!,
    );
  }

  Widget _text(String key, String label) => TextFormField(
    initialValue: values[key],
    decoration: InputDecoration(
      labelText: label,
      hintText: tr('Keep each suggestion'),
    ),
    onChanged: (v) => values[key] = v.trim(),
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.initial == null ? tr('Bulk edit') : tr('Edit suggestion'),
    ),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _select('client_id', tr('Assigned company'), widget.owners),
            _select('direction', tr('Direction'), {
              'purchase': tr('Purchase'),
              'sale': tr('Sale'),
            }),
            _select('invoice_kind', tr('Invoice type'), {
              for (final kind in invoiceKindValues)
                kind: invoiceKindLabel(kind),
            }),
            _select('category', tr('Expense category'), {
              for (final c in categories) c: categoryLabel(c),
            }),
            _text('tags', tr('Tags')),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Cancel')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, values),
        child: Text(tr('Apply')),
      ),
    ],
  );
}
