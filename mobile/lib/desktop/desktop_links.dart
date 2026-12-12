import 'package:flutter/material.dart';

import '../bill.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';

Map<String, String> get _actions => {
  'link': tr('Link'),
  'merge': tr('Merge'),
  'ignore': tr('Ignore'),
  'undo': tr('Undo'),
};
Map<String, String> get _states => {
  'candidate': tr('Pending verification'),
  'auto': tr('Automatically linked'),
  'linked': tr('Linked'),
  'merged': tr('Merged'),
  'ignored': tr('Ignored'),
};
Map<String, String> get _fields => {
  'document_type': tr('Document type'),
  'client_name': tr('Assigned company'),
  for (final entry in desktopPartyFields.entries) entry.key: tr(entry.value),
  for (final entry in labels.entries)
    if (!desktopPartyFields.containsKey(entry.key))
      entry.key: serviceLabel(entry.value),
  for (final entry in desktopOptionalAmounts.entries)
    entry.key: tr(entry.value),
  'currency': tr('Currency'),
};

class DesktopLinksDialog extends StatefulWidget {
  final DesktopApiClient api;
  final DesktopDoc doc;
  final Future<void> Function(DesktopDoc) openOriginal;
  final bool Function() isCurrent;
  const DesktopLinksDialog({
    super.key,
    required this.api,
    required this.doc,
    required this.openOriginal,
    required this.isCurrent,
  });
  @override
  State<DesktopLinksDialog> createState() => _DesktopLinksDialogState();
}

class _DesktopLinksDialogState extends State<DesktopLinksDialog> {
  late Future<List<Map<String, dynamic>>> _items = widget.api.documentLinks(
    widget.doc.id,
  );
  bool _busy = false;
  String _error = '';

  Future<void> _change(DesktopDoc other, String action) async {
    final primary = other.isApproved && !widget.doc.isApproved
        ? other
        : widget.doc;
    final effect = switch (action) {
      'link' when other.isApproved == widget.doc.isApproved => tr(
        'The invoice will be the primary document. The receipt will no longer be counted separately.',
      ),
      'link' => tr(
        'The reviewed document #{0} {1} will remain the primary document. The other document will no longer be counted separately.',
        [primary.id, primary.name],
      ),
      'merge' => tr(
        'Document #{0} {1} will be kept as the primary document. The other document will no longer be counted separately.',
        [primary.id, primary.name],
      ),
      'ignore' => tr('Both documents will be marked as ignored.'),
      _ => tr('Undo the action taken on this pair of documents.'),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Confirm {0}?', [_actions[action]])),
        content: Text(
          tr(
            '{0}\nThe review page will reload and unsaved changes will be lost.',
            [effect],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Confirm {0}', [_actions[action]])),
          ),
        ],
      ),
    );
    if (!mounted || ok != true || !widget.isCurrent()) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.api.changeDocumentLink(widget.doc, other, action);
      if (mounted && widget.isCurrent()) Navigator.pop(context, 'links');
    } on DesktopApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409) {
        Navigator.pop(context, 'linksConflict');
        return;
      }
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  Widget _comparison(Map<String, dynamic> item) {
    final other = DesktopDoc.fromJson(item);
    final current = widget.doc;
    final fields = _fields;
    final reasons = (item['reasons'] as List)
        .map((key) => fields[key] ?? key)
        .join(tr(' / '));
    final actions = item['actions'] as List;
    Widget file(DesktopDoc doc) => TextButton.icon(
      onPressed: _busy
          ? null
          : () {
              if (widget.isCurrent()) widget.openOriginal(doc);
            },
      icon: const Icon(Icons.open_in_new, size: 16),
      label: Text(
        '#${doc.id} ${doc.name} · ${desktopStatusNames[doc.status] ?? doc.status}${doc.id == item['primary_id'] ? tr(' · Primary document') : ''}',
      ),
    );
    String? fieldValue(DesktopDoc doc, String key) {
      final value = doc.fields[key];
      if (value == null) return null;
      return switch (key) {
        'category' => categoryLabel(value),
        'document_type' => documentTypeLabel(value),
        _ => value,
      };
    }

    Widget cell(String? value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
      child: Text(value == null || value.isEmpty ? '—' : value),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${item['relation'] == 'receipt' ? tr('Invoice and receipt') : tr('Possible duplicate')} · ${_states[item['state']] ?? item['state']}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (reasons.isNotEmpty)
          Text(tr('Matching fields: {0}', [reasons]), style: context.deskMeta),
        Table(
          columnWidths: const {0: FixedColumnWidth(96)},
          children: [
            TableRow(
              children: [cell(tr('Open original')), file(current), file(other)],
            ),
            for (final entry in fields.entries)
              if ([
                current,
                other,
              ].any((d) => (d.fields[entry.key] ?? '').isNotEmpty))
                TableRow(
                  decoration: BoxDecoration(
                    color: current.fields[entry.key] != other.fields[entry.key]
                        ? context.palette.well
                        : null,
                  ),
                  children: [
                    cell(entry.value),
                    cell(fieldValue(current, entry.key)),
                    cell(fieldValue(other, entry.key)),
                  ],
                ),
          ],
        ),
        Wrap(
          spacing: 10,
          children: [
            for (final key in _actions.keys)
              if (actions.contains(key))
                OutlinedButton(
                  onPressed: _busy ? null : () => _change(other, key),
                  child: Text(_actions[key]!),
                ),
          ],
        ),
        const Divider(height: 32),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(tr('Receipt links and duplicate comparison')),
      content: SizedBox(
        width: 820,
        height: 540,
        child: FutureBuilder(
          future: _items,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: TextButton(
                  onPressed: () => setState(
                    () => _items = widget.api.documentLinks(widget.doc.id),
                  ),
                  child: Text(tr('{0} · Retry', [snapshot.error])),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final items = snapshot.data!;
            if (items.isEmpty) {
              return Center(
                child: Text(tr('No linked documents or possible duplicates')),
              );
            }
            return ListView.builder(
              itemCount: items.length,
              itemBuilder: (_, index) => _comparison(items[index]),
            );
          },
        ),
      ),
      actions: [
        if (_busy) const LinearProgressIndicator(),
        if (_error.isNotEmpty) Text(_error),
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(tr('Close')),
        ),
      ],
    ),
  );
}
