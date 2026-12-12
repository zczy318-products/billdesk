import 'package:flutter/material.dart';

import '../bill.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';

class DesktopRulesDialog extends StatefulWidget {
  final DesktopApiClient api;
  const DesktopRulesDialog({super.key, required this.api});
  @override
  State<DesktopRulesDialog> createState() => _DesktopRulesDialogState();
}

class _DesktopRulesDialogState extends State<DesktopRulesDialog> {
  late final int _epoch = widget.api.epoch;
  List<Map<String, dynamic>> _rules = [];
  bool _busy = false;
  String _error = '';
  @override
  void initState() {
    super.initState();
    _reload();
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

  Future<void> _reload() => _run(() async {
    _rules = await widget.api.listRules();
  });
  Future<void> _toggle(Map<String, dynamic> rule, bool value) => _run(() async {
    await widget.api.setRuleEnabled(rule['id'], value);
    _rules = [
      for (final r in _rules)
        if (r == rule) {...r, 'enabled': value} else r,
    ];
  });
  Future<void> _test(Map<String, dynamic> rule) async {
    Map<String, dynamic>? result;
    await _run(() async {
      result = await widget.api.testRule(rule['id']);
    });
    final preview = result;
    if (preview == null || !mounted || widget.api.epoch != _epoch) return;
    final items = preview['items'] as List;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          tr('Test matches: {0} · {1}', [
            preview['count'],
            rule['client_name'],
          ]),
        ),
        content: SizedBox(
          width: 650,
          height: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  'Only this rule was tested. No documents were changed. Showing current values for the latest {0} matches.',
                  [items.length],
                ),
                style: context.deskMeta,
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final item = items[i];
                    return ListTile(
                      title: Text(
                        "#${item['id']} ${item['name']} · ${desktopStatusNames[item['status']] ?? item['status']}",
                      ),
                      subtitle: Text(
                        tr('{0} · Category: {1} · Tags: {2}', [
                          item['item'],
                          categoryLabel("${item['category']}"),
                          item['tags'],
                        ]),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Back')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('Rule center')),
    content: SizedBox(
      width: 800,
      height: 500,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr(
              'Enabling or disabling a rule affects future suggestions only. Existing documents stay unchanged.',
            ),
            style: context.deskMeta,
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error.isNotEmpty)
            Text(
              _error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (!_busy && _error.isEmpty && _rules.isEmpty)
            Text(
              tr(
                'No rules yet. You can save classification rules during review.',
              ),
            ),
          Expanded(
            child: ListView.separated(
              itemCount: _rules.length,
              separatorBuilder: (_, i) => const Divider(),
              itemBuilder: (_, i) {
                final rule = _rules[i];
                final enabled = rule['enabled'] == true;
                final match = [
                  rule['supplier_name'],
                  rule['supplier_tax_id'],
                  if ((rule['keyword'] ?? '') != '')
                    tr('Keyword: {0}', [rule['keyword']]),
                ].where((v) => v != null && v != '').join(' · ');
                return Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Assigned company: {0}', [rule['client_name']]),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(match),
                          Text(
                            tr('Expense category: {0} · Tags: {1}', [
                              categoryLabel("${rule['category']}"),
                              rule['tags'],
                            ]),
                            style: context.deskMeta,
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _test(rule),
                      child: Text(tr('Test rule')),
                    ),
                    Text(enabled ? tr('Enabled') : tr('Disabled')),
                    Switch(
                      value: enabled,
                      onChanged: _busy ? null : (v) => _toggle(rule, v),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: _busy ? null : _reload, child: Text(tr('Refresh'))),
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: Text(tr('Close')),
      ),
    ],
  );
}
