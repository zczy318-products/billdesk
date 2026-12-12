import 'package:flutter/material.dart';

import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';

class DesktopBackups extends StatefulWidget {
  final DesktopApiClient api;
  final VoidCallback? onRestored;
  const DesktopBackups({super.key, required this.api, this.onRestored});

  @override
  State<DesktopBackups> createState() => _DesktopBackupsState();
}

class _DesktopBackupsState extends State<DesktopBackups> {
  static String? kindLabel(Object? kind) => switch (kind) {
    'manual' => tr('Manual'),
    'auto' => tr('Automatic'),
    'rollback' => tr('Before restore'),
    _ => null,
  };

  List<dynamic> items = [];
  ValueGetter<String>? message;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    run();
  }

  Future<void> run({bool create = false, String? restore}) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = () => tr('Working. Keep the workbench open…');
    });
    try {
      if (restore != null) {
        final onRestored = widget.onRestored;
        await widget.api.restoreLedger(restore);
        if (onRestored != null) {
          onRestored();
          return;
        }
      }
      if (create) await widget.api.createLedgerBackup();
      if (!mounted) return;
      final data = await widget.api.ledgerBackups();
      if (!mounted) return;
      items = data['backups'] as List;
      final autoFailed = data['auto_failed'] == true;
      message = () {
        final result = restore != null
            ? tr('Ledger restored. Refresh the data in each workbench.')
            : create
            ? tr('Backup complete.')
            : items.isEmpty
            ? tr('No backups yet')
            : '';
        if (!autoFailed) return result;
        return tr(
          '{0} Automatic backup did not finish. Check available space or try again later.',
          [result],
        ).trimLeft();
      };
    } on DesktopApiException catch (error) {
      message = () => error.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> confirm(String id, String label) async {
    final epoch = widget.api.epoch;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Restore ledger?')),
        content: Text(
          tr(
            'Restoring the ledger from {0} will overwrite current documents, attachments, companies, rules and invoice collection history. The system will back up the current ledger first. Members and devices will remain unchanged.',
            [label],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Confirm restore')),
          ),
        ],
      ),
    );
    if (mounted && accepted == true && epoch == widget.api.epoch) {
      await run(restore: id);
    }
  }

  Widget entry(Map item) {
    final label =
        '${formatTimestamp(item['created'])} · ${kindLabel(item['kind'])}';
    return Row(
      children: [
        Expanded(
          child: Text(
            '$label · ${(item['size'] / 1024).ceil()} KB',
            style: context.deskMeta,
          ),
        ),
        TextButton(
          onPressed: busy ? null : () => confirm(item['id'], label),
          child: Text(tr('Restore')),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 20),
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: context.palette.paper,
      border: Border.all(color: context.palette.hairline),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('Ledger backups'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          tr(
            'While the workbench is running, it creates an encrypted local backup once a day and keeps the latest 14 automatic backups. Manual and pre-restore backups are kept separately.',
          ),
          style: context.deskMeta,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          children: [
            FilledButton(
              onPressed: busy ? null : () => run(create: true),
              child: Text(tr('Back up now')),
            ),
            TextButton(
              onPressed: busy ? null : () => run(),
              child: Text(tr('Refresh backups')),
            ),
          ],
        ),
        if (message?.call() case final text? when text.isNotEmpty)
          Text(text, style: context.deskMeta),
        for (final item in items) entry(item),
      ],
    ),
  );
}
