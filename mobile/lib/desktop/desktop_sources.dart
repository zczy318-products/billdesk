import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';
import 'desktop_platform.dart';

/// Directory of invoice sources matching `static/sources.js`.
class DesktopSourcesDirectory extends StatelessWidget {
  final bool isAdmin;
  final VoidCallback onOpenAliyun;
  final VoidCallback onOpenMail;
  final VoidCallback onOpenIntake;
  final VoidCallback onPickLocalFiles;
  final VoidCallback onOpenPairPhone;

  const DesktopSourcesDirectory({
    super.key,
    required this.isAdmin,
    required this.onOpenAliyun,
    required this.onOpenMail,
    required this.onOpenIntake,
    required this.onPickLocalFiles,
    required this.onOpenPairPhone,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.palette.paper,
        border: Border(
          top: BorderSide(color: context.palette.actionInk, width: 2),
          bottom: BorderSide(color: context.palette.actionInk, width: 2),
        ),
      ),
      child: Column(
        children: [
          _SourceGroup(
            title: tr('Online platforms'),
            entries: [
              _SourceRow(
                key: const Key('source-aliyun'),
                name: tr('Alibaba Cloud'),
                description: tr(
                  'Select issued invoices in the Expenses and Costs console. Search by month and import in batches.',
                ),
                actionLabel: tr('View invoices'),
                onTap: onOpenAliyun,
              ),
              _SourceRow(
                key: const Key('source-mail'),
                name: tr('Mail intake'),
                description: tr(
                  'Fetch invoice attachments from your finance mailbox on a schedule or on demand.',
                ),
                actionLabel: tr('View mailbox'),
                onTap: onOpenMail,
              ),
            ],
          ),
          const Divider(height: 1, thickness: 1, color: Color(0xFFA8A8A1)),
          _SourceGroup(
            title: tr('Files and devices'),
            entries: [
              _SourceRow(
                key: const Key('source-intake'),
                name: tr('Intake folder'),
                description: tr(
                  'Select electronic invoice PDFs or ZIP files with billing period manifests from the workspace import folder.',
                ),
                actionLabel: tr('View folder'),
                onTap: onOpenIntake,
              ),
              _SourceRow(
                key: const Key('source-upload'),
                name: tr('Local files'),
                description: tr(
                  'Select multiple PDFs or receipt images (PNG/JPG/WebP) at once, up to 20 MB each.',
                ),
                actionLabel: tr('Select files'),
                onTap: onPickLocalFiles,
              ),
              if (isAdmin)
                _SourceRow(
                  key: const Key('source-phone'),
                  name: tr('Phone camera'),
                  description: tr(
                    'Scan the pairing code with the Billdesk app to sync receipts from your phone to the shared inbox.',
                  ),
                  actionLabel: tr('Connect phone'),
                  onTap: onOpenPairPhone,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SourceGroup extends StatelessWidget {
  final String title;
  final List<Widget> entries;
  const _SourceGroup({required this.title, required this.entries});

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 190,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.palette.well,
              border: Border(
                right: BorderSide(color: context.palette.hairline),
              ),
            ),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: context.palette.ink,
              ),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                for (var i = 0; i < entries.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, color: context.palette.hairline),
                  entries[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  final String name;
  final String description;
  final String actionLabel;
  final VoidCallback onTap;

  const _SourceRow({
    super.key,
    required this.name,
    required this.description,
    required this.actionLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      hoverColor: context.palette.well,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Row(
          children: [
            SizedBox(
              width: 120,
              child: Text(
                name,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: context.palette.ink,
                ),
              ),
            ),
            Expanded(child: Text(description, style: context.deskMeta)),
            const SizedBox(width: 16),
            Text(
              '$actionLabel →',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: context.palette.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Interactive Alibaba Cloud issued invoices panel mirroring `static/aliyun.js`.
class DesktopAliyunPanel extends StatefulWidget {
  final DesktopApiClient api;
  final VoidCallback onBack;
  final VoidCallback onOpenInbox;
  final Future<void> Function() onDocumentsChanged;
  final Future<void> Function(int docId) onOpenDocumentReview;

  const DesktopAliyunPanel({
    super.key,
    required this.api,
    required this.onBack,
    required this.onOpenInbox,
    required this.onDocumentsChanged,
    required this.onOpenDocumentReview,
  });

  @override
  State<DesktopAliyunPanel> createState() => _DesktopAliyunPanelState();
}

class _DesktopAliyunPanelState extends State<DesktopAliyunPanel> {
  AliyunPageData _data = const AliyunPageData(
    state: 'closed',
    page: 1,
    hasNext: false,
    rows: [],
  );
  final Map<String, ({String id, int page, bool recordOnly})> _picks = {};
  final TextEditingController _queryController = TextEditingController();
  Timer? _pollTimer;
  bool _busy = false;
  bool _loading = false;
  bool _checkingLogin = false;
  int _seq = 0;
  String _month = '';
  ValueGetter<String>? _statusOverride;
  ValueGetter<String>? _message;
  String _errorHint = '';
  bool _showInboxShortcut = false;

  @override
  void initState() {
    super.initState();
    _load();
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 3500),
      (_) => _poll(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  bool _stillValid(int startEpoch) => mounted && widget.api.epoch == startEpoch;

  Future<void> _load({int? expectedEpoch}) async {
    final startEpoch = expectedEpoch ?? widget.api.epoch;
    if (!_stillValid(startEpoch)) return;
    final req = ++_seq;
    setState(() {
      _loading = true;
      _errorHint = '';
    });
    try {
      final next = await widget.api.aliyunInvoices(month: _month);
      if (!_stillValid(startEpoch) || req != _seq) return;
      setState(() {
        _data = next;
        _statusOverride = null;
        if (next.state == 'closed' || next.state == 'signin') {
          _picks.clear();
        } else if (next.connected) {
          final eligible = {
            for (final r in next.rows.where((row) => row.selectable)) r.id!: r,
          };
          _picks.removeWhere((id, item) {
            if (_month.isEmpty && item.page != next.page) return false;
            final row = eligible[id];
            return row == null || item.recordOnly != row.recordOnly;
          });
        }
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (!_stillValid(startEpoch) || req != _seq) return;
      setState(() {
        _data = const AliyunPageData(
          state: 'waiting',
          page: 1,
          hasNext: false,
          rows: [],
        );
        _errorHint = err.message;
      });
    } finally {
      if (_stillValid(startEpoch) && req == _seq) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _poll() async {
    if (!mounted) return;
    final startEpoch = widget.api.epoch;
    if (_loading && _month.isNotEmpty) {
      try {
        final stage = await widget.api.aliyunProgress();
        if (_stillValid(startEpoch) && _loading && stage != null) {
          setState(() {
            _statusOverride = () => stage.pages != null
                ? tr('Checking official invoice dates · Page {0} of {1}', [
                    stage.page,
                    stage.pages,
                  ])
                : tr('Checking official invoice dates · Page {0}', [
                    stage.page,
                  ]);
          });
        }
      } catch (_) {}
    } else if (!_busy &&
        !_loading &&
        !_checkingLogin &&
        _data.state == 'signin') {
      final req = _seq;
      _checkingLogin = true;
      try {
        final session = await widget.api.aliyunSession();
        if (_stillValid(startEpoch) &&
            !_busy &&
            !_loading &&
            req == _seq &&
            (session == 'ready' || session == 'closed')) {
          await _load(expectedEpoch: startEpoch);
        }
      } catch (_) {
      } finally {
        _checkingLogin = false;
      }
    }
  }

  Future<void> _runAction(
    Future<void> Function(int startEpoch) task,
    ValueGetter<String> busyMsg,
  ) async {
    if (_busy || !mounted) return;
    final startEpoch = widget.api.epoch;
    setState(() {
      _busy = true;
      _seq++;
      _message = busyMsg;
      _showInboxShortcut = false;
    });
    try {
      await task(startEpoch);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    } finally {
      if (_stillValid(startEpoch)) {
        await _load(expectedEpoch: startEpoch);
        if (_stillValid(startEpoch)) {
          setState(() {
            if (_message == busyMsg) _message = null;
            _busy = false;
          });
        }
      } else if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _connect() => _runAction(
    (_) => widget.api.aliyunOpen(resume: _data.state == 'signin'),
    () => tr('Connecting to Alibaba Cloud invoice records in your browser…'),
  );

  Future<void> _goPage(int page) => _runAction(
    (_) => widget.api.aliyunSetPage(page),
    () => tr('Loading invoices on page {0}…', [page]),
  );

  Future<void> _searchMonth() {
    final text = _queryController.text.trim();
    if (text.isEmpty) return Future.value();
    return _runAction(
      (startEpoch) async {
        final foundMonth = await widget.api.aliyunQueryMonth(text);
        if (!_stillValid(startEpoch)) return;
        if (_data.state == 'closed') {
          await widget.api.aliyunOpen();
          if (!_stillValid(startEpoch)) return;
        }
        setState(() {
          _month = foundMonth;
          _picks.clear();
        });
      },
      () => tr(
        'Local Qwen is identifying the month. The browser will check invoice dates on each page…',
      ),
    );
  }

  Future<void> _clearMonth() => _runAction((startEpoch) async {
    if (!_stillValid(startEpoch)) return;
    setState(() {
      _month = '';
      _picks.clear();
      _queryController.clear();
    });
  }, () => tr('Loading invoices…'));

  Future<void> _transfer(String destination) => _runAction(
    (startEpoch) async {
      final selected = _picks.values.toList();
      final errors = <String?>[];
      var pdfs = 0, records = 0, duplicates = 0, staged = 0, alreadyStaged = 0;
      var outside = 0;
      for (var i = 0; i < selected.length; i += 100) {
        if (!_stillValid(startEpoch)) return;
        final chunk = selected
            .skip(i)
            .take(100)
            .map(
              (item) => <String, Object>{
                'id': item.id,
                'page': item.page,
                'record_only': item.recordOnly,
              },
            )
            .toList();
        try {
          final results = await widget.api.aliyunImport(
            selected: chunk,
            destination: destination,
          );
          if (!_stillValid(startEpoch)) return;
          for (final res in results) {
            final kind = res['result'] as String? ?? '';
            if (kind == 'error') {
              errors.add(res['message']?.toString());
              continue;
            }
            _picks.remove(res['id']);
            if (kind == 'staged') {
              staged++;
            } else if (kind == 'already_staged') {
              alreadyStaged++;
            } else if (kind == 'duplicate') {
              duplicates++;
            } else if (kind == 'out_of_scope') {
              outside++;
            } else if (res['attachment'] == 'pdf') {
              pdfs++;
            } else {
              records++;
            }
          }
        } on DesktopStaleWorkspaceException {
          return;
        } on DesktopApiException catch (err) {
          errors.add(err.message);
          break;
        }
      }
      if (!_stillValid(startEpoch)) return;
      setState(() {
        _message = () => [
          if (staged > 0)
            tr('PDFs exported to the intake folder: {0}', [staged]),
          if (alreadyStaged > 0)
            tr('Already in the intake folder: {0}', [alreadyStaged]),
          if (pdfs > 0) tr('Original PDFs imported: {0}', [pdfs]),
          if (records > 0)
            tr('Invoice records saved with source screenshots: {0}', [records]),
          if (duplicates > 0) tr('Already in Billdesk: {0}', [duplicates]),
          if (outside > 0)
            tr('Imported but outside your assigned scope: {0}', [outside]),
          ...errors.map((error) => error ?? tr('Import failed')).toSet(),
        ].join(tr('. '));
        _showInboxShortcut = (pdfs + records + duplicates) > 0;
      });
      if ((pdfs + records + duplicates) > 0 && _stillValid(startEpoch)) {
        await widget.onDocumentsChanged();
      }
    },
    () => destination == 'folder'
        ? tr('Exporting selected originals to the intake folder…')
        : tr('Importing selected Alibaba Cloud invoices…'),
  );

  void _toggleRow(AliyunInvoiceRow row, bool checked) {
    final id = row.id;
    if (id == null) return;
    setState(() {
      if (checked) {
        _picks[id] = (id: id, page: row.page, recordOnly: row.recordOnly);
      } else {
        _picks.remove(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final message = _message?.call() ?? '';
    final eligibleRows = _data.rows.where((r) => r.selectable).toList();
    final pagePickedCount = eligibleRows
        .where((r) => _picks.containsKey(r.id))
        .length;
    final allChecked =
        eligibleRows.isNotEmpty && pagePickedCount == eligibleRows.length;
    final anyRecordOnly = _picks.values.any((item) => item.recordOnly);
    final separator = _month.indexOf('-');
    final scope = _month.isNotEmpty
        ? separator < 0
              ? tr('Month {0}', [_month])
              : tr('{0}-{1}', [
                  _month.substring(0, separator),
                  _month.substring(separator + 1),
                ])
        : tr('This page');
    final statusText =
        _statusOverride?.call() ??
        (_data.connected
            ? _data.unknownDates > 0
                  ? tr(
                      '{0} · Invoice records: {1}. Excluded from this month because the issue date could not be verified: {2}.',
                      [scope, _data.rows.length, _data.unknownDates],
                    )
                  : tr('{0} · Invoice records: {1}', [scope, _data.rows.length])
            : tr('Source · Alibaba Cloud Expenses and Costs'));
    final connectLabel = _data.connected
        ? tr('Reconnect to Alibaba Cloud')
        : _data.state == 'signin'
        ? tr('Show sign-in window')
        : _data.state == 'waiting'
        ? tr('Retry loading')
        : tr('Connect to Alibaba Cloud');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: widget.onBack,
            icon: const Icon(Icons.arrow_back, size: 16),
            label: Text(tr('Back to invoice sources')),
          ),
        ),
        SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border.all(color: context.palette.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 14),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('Issued invoices on Alibaba Cloud'),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(statusText, style: context.deskMeta),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          key: const Key('aliyun-connect-button'),
                          style: OutlinedButton.styleFrom(
                            shape: controlShape,
                            minimumSize: Size(0, 40),
                            side: BorderSide(color: context.palette.hairline),
                            foregroundColor: context.palette.ink,
                          ),
                          onPressed: _busy ? null : _connect,
                          child: Text(connectLabel),
                        ),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            shape: controlShape,
                            minimumSize: Size(0, 40),
                            side: BorderSide(color: context.palette.hairline),
                            foregroundColor: context.palette.ink,
                          ),
                          onPressed: (_busy || !_data.connected)
                              ? null
                              : () => _month.isNotEmpty
                                    ? _runAction(
                                        (_) async {},
                                        () => tr('Checking invoice dates…'),
                                      )
                                    : _goPage(_data.page),
                          child: Text(tr('Refresh list')),
                        ),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            shape: controlShape,
                            minimumSize: Size(0, 40),
                            side: BorderSide(color: context.palette.hairline),
                            foregroundColor: context.palette.ink,
                          ),
                          onPressed:
                              (_busy ||
                                  !_data.connected ||
                                  _picks.isEmpty ||
                                  anyRecordOnly)
                              ? null
                              : () => _transfer('folder'),
                          child: Text(tr('Export to intake folder')),
                        ),
                        FilledButton(
                          key: const Key('aliyun-import-button'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 40),
                            textStyle: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          onPressed:
                              (_busy || !_data.connected || _picks.isEmpty)
                              ? null
                              : () => _transfer('ledger'),
                          child: Text(
                            _picks.isEmpty
                                ? tr('Import selected')
                                : tr('Import selected ({0})', [_picks.length]),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: context.palette.hairline),
              // Month search bar
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Text(tr('Invoice month'), style: context.deskMeta),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 280,
                      child: TextField(
                        controller: _queryController,
                        enabled: !_busy,
                        onSubmitted: (_) => _searchMonth(),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: tr('Example: December invoices'),
                          filled: true,
                          fillColor: context.palette.well,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.all(Radius.circular(2)),
                            borderSide: BorderSide(
                              color: context.palette.hairline,
                            ),
                          ),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        shape: controlShape,
                        minimumSize: Size(0, 38),
                        side: BorderSide(color: context.palette.hairline),
                        foregroundColor: context.palette.ink,
                      ),
                      onPressed: _busy ? null : _searchMonth,
                      child: Text(tr('Search with local Qwen')),
                    ),
                    if (_month.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: _busy ? null : _clearMonth,
                        child: Text(tr('View all')),
                      ),
                    ],
                  ],
                ),
              ),
              if (_loading || _busy) LinearProgressIndicator(minHeight: 2),
              Divider(height: 1, color: context.palette.hairline),
              if (_data.rows.isEmpty)
                _buildEmptyState()
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: 920),
                    child: DataTable(
                      headingRowColor: WidgetStateProperty.all(
                        context.palette.well,
                      ),
                      dataRowMinHeight: 52,
                      dataRowMaxHeight: 60,
                      horizontalMargin: 24,
                      columns: [
                        DataColumn(
                          label: Checkbox(
                            value: allChecked,
                            tristate: false,
                            onChanged: (_busy || eligibleRows.isEmpty)
                                ? null
                                : (checked) {
                                    for (final r in eligibleRows) {
                                      _toggleRow(r, checked ?? false);
                                    }
                                  },
                          ),
                        ),
                        DataColumn(
                          label: Text(tr('Invoice number / Request number')),
                        ),
                        DataColumn(label: Text(tr('Invoice date'))),
                        DataColumn(label: Text(tr('Billed to'))),
                        DataColumn(
                          label: Text(tr('Invoice amount')),
                          numeric: true,
                        ),
                        DataColumn(label: Text(tr('Issuance status'))),
                        DataColumn(label: Text(tr('Available to import'))),
                      ],
                      rows: [
                        for (final row in _data.rows)
                          DataRow(
                            selected:
                                row.id != null && _picks.containsKey(row.id),
                            cells: [
                              DataCell(
                                Checkbox(
                                  value:
                                      row.id != null &&
                                      _picks.containsKey(row.id),
                                  onChanged: (_busy || !row.selectable)
                                      ? null
                                      : (v) => _toggleRow(row, v ?? false),
                                ),
                              ),
                              DataCell(
                                Text(
                                  row.displayNumber,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                              DataCell(Text(row.date.isEmpty ? '—' : row.date)),
                              DataCell(
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 220,
                                  ),
                                  child: Text(
                                    row.buyer.isEmpty ? '—' : row.buyer,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  row.displayAmount,
                                  style: const TextStyle(
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(row.status.isEmpty ? '—' : row.status),
                              ),
                              DataCell(
                                row.importedDocId != null
                                    ? TextButton(
                                        onPressed: () =>
                                            widget.onOpenDocumentReview(
                                              row.importedDocId!,
                                            ),
                                        child: Text(tr('Imported · View')),
                                      )
                                    : Text(
                                        row.id == null
                                            ? tr('Unavailable for import')
                                            : row.hasPdf
                                            ? tr('Original PDF')
                                            : tr('Invoice record only'),
                                        style: context.deskMeta,
                                      ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              if (_data.connected) ...[
                Divider(height: 1, color: context.palette.hairline),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Text(
                        tr('{0} selected', [_picks.length]),
                        style: context.deskMeta,
                      ),
                      const Spacer(),
                      if (_month.isEmpty) ...[
                        TextButton(
                          onPressed: (_busy || _data.page <= 1)
                              ? null
                              : () => _goPage(_data.page - 1),
                          child: Text(tr('Previous page')),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            tr('Page {0}', [_data.page]),
                            style: context.deskMeta,
                          ),
                        ),
                        TextButton(
                          onPressed: (_busy || !_data.hasNext)
                              ? null
                              : () => _goPage(_data.page + 1),
                          child: Text(tr('Next page')),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (message.isNotEmpty)
                Container(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 14),
                  color: context.palette.well,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          message,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      if (_showInboxShortcut)
                        TextButton(
                          onPressed: widget.onOpenInbox,
                          child: Text(tr('View inbox ↗')),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState() {
    final title = _errorHint.isNotEmpty
        ? tr('Unable to load invoices right now')
        : switch (_data.state) {
            'closed' => tr('Not connected to Alibaba Cloud'),
            'signin' => tr('Waiting for Alibaba Cloud sign-in'),
            'waiting' => tr('Waiting for Alibaba Cloud invoice records'),
            _ => tr('No issued invoices on this page'),
          };
    final hint = _errorHint.isNotEmpty
        ? _errorHint
        : switch (_data.state) {
            'closed' => tr(
              'Select “Connect to Alibaba Cloud” to open the official invoice window. After signing in, select invoices to import here.',
            ),
            'signin' => tr(
              'Sign in through the Alibaba Cloud window. Invoices will load automatically when you return to Billdesk.',
            ),
            'waiting' => tr(
              'The Alibaba Cloud list has not loaded yet. Try loading it again.',
            ),
            _ => tr('Refresh the list or go to another page.'),
          };
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 6),
          Text(hint, style: context.deskMeta),
          if (!_data.connected) ...[
            const SizedBox(height: 12),
            TextButton(
              onPressed: () => openExternalUri(
                Uri.parse(
                  'https://help.aliyun.com/zh/user-center/developer-reference/api-bssopenapi-2023-09-30-overview',
                ),
              ),
              child: Text(
                tr(
                  'Why sign in to the official console? (Alibaba Cloud public API documentation ↗)',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _IntakeOutcome {
  final String id;
  final String name;
  final String result;
  final String message;

  const _IntakeOutcome({
    required this.id,
    required this.name,
    required this.result,
    required this.message,
  });
}

/// Workspace import folder panel mirroring `static/intake.js`.
class DesktopIntakePanel extends StatefulWidget {
  final DesktopApiClient api;
  final VoidCallback onBack;
  final VoidCallback onOpenInbox;
  final Future<void> Function() onDocumentsChanged;

  const DesktopIntakePanel({
    super.key,
    required this.api,
    required this.onBack,
    required this.onOpenInbox,
    required this.onDocumentsChanged,
  });

  @override
  State<DesktopIntakePanel> createState() => _DesktopIntakePanelState();
}

class _DesktopIntakePanelState extends State<DesktopIntakePanel> {
  IntakeDirectoryData _data = const IntakeDirectoryData(
    path: '',
    rows: [],
    warnings: [],
  );
  final Set<String> _selected = {};
  Timer? _timer;
  bool _loading = false;
  bool _busy = false;
  ValueGetter<String>? _message;
  bool _showInboxLink = false;
  List<_IntakeOutcome> _outcomes = const [];

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_busy && !_loading) _load();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  bool _stillValid(int startEpoch) => mounted && widget.api.epoch == startEpoch;

  Future<void> _load({int? expectedEpoch}) async {
    final startEpoch = expectedEpoch ?? widget.api.epoch;
    if (_loading || !_stillValid(startEpoch)) return;
    setState(() => _loading = true);
    try {
      final data = await widget.api.listIntake();
      if (!_stillValid(startEpoch)) return;
      final eligibleIds = data.rows
          .where((r) => r.eligible)
          .map((r) => r.id)
          .toSet();
      setState(() {
        _data = data;
        _selected.removeWhere((id) => !eligibleIds.contains(id));
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    } finally {
      if (_stillValid(startEpoch)) setState(() => _loading = false);
    }
  }

  Future<void> _importIds(
    List<String> ids, {
    bool keepSuccesses = false,
  }) async {
    if (ids.isEmpty || _busy || !mounted) return;
    final startEpoch = widget.api.epoch;
    setState(() {
      _busy = true;
      _message = () => tr('Checking selected originals…');
      _showInboxLink = false;
    });
    try {
      final results = <Map<String, dynamic>>[];
      for (var i = 0; i < ids.length; i += 100) {
        if (!_stillValid(startEpoch)) return;
        final batch = await widget.api.importIntake(
          ids.skip(i).take(100).toList(),
        );
        if (!_stillValid(startEpoch)) return;
        results.addAll(batch);
        for (final item in batch) {
          if (item['result'] != 'error') {
            _selected.remove(item['id']);
          }
        }
      }
      if (!_stillValid(startEpoch)) return;
      int count(String kind) =>
          results.where((row) => row['result'] == kind).length;
      final imported = count('imported');
      final duplicates = count('duplicate');
      final metadata = count('metadata');
      final outside = count('out_of_scope');
      final failed = count('error');
      setState(() {
        _message = () => [
          if (imported > 0) tr('Invoices sent for review: {0}', [imported]),
          if (duplicates > 0)
            tr('Duplicate invoices skipped: {0}', [duplicates]),
          if (metadata > 0) tr('Billing periods added: {0}', [metadata]),
          if (outside > 0) tr('Outside your assigned scope: {0}', [outside]),
          if (failed > 0) tr('Invoice imports failed: {0}', [failed]),
        ].join(tr('. '));
        _showInboxLink = results.any((row) => row['doc'] != null);
        final fresh = [
          for (final row in results)
            _IntakeOutcome(
              id: '${row['id'] ?? ''}',
              name: '${row['name'] ?? row['id'] ?? ''}',
              result: '${row['result'] ?? 'error'}',
              message: row['result'] == 'out_of_scope'
                  ? ''
                  : '${row['message'] ?? ''}',
            ),
        ];
        _outcomes = [
          if (keepSuccesses)
            for (final old in _outcomes)
              if (old.result != 'error') old,
          ...fresh,
        ];
      });
      await widget.onDocumentsChanged();
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    } finally {
      if (_stillValid(startEpoch)) {
        setState(() => _busy = false);
        await _load(expectedEpoch: startEpoch);
      } else if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _importSelected() => _importIds(_selected.toList());

  Future<void> _retryFailed() => _importIds([
    for (final item in _outcomes)
      if (item.result == 'error' && item.id.isNotEmpty) item.id,
  ], keepSuccesses: true);

  @override
  Widget build(BuildContext context) {
    final message = _message?.call() ?? '';
    final eligible = _data.rows.where((r) => r.eligible).toList();
    final allChecked =
        eligible.isNotEmpty && _selected.length == eligible.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: widget.onBack,
            icon: const Icon(Icons.arrow_back, size: 16),
            label: Text(tr('Back to invoice sources')),
          ),
        ),
        SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border.all(color: context.palette.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Intake folder · Pending imports'),
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            tr(
                              'Put electronic invoice PDFs or ZIP files with billing period manifests in this folder, then select them for review.',
                            ),
                            style: context.deskMeta,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              SelectableText(
                                _data.path.isEmpty
                                    ? tr('Reading folder…')
                                    : _data.path,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  color: context.palette.ink,
                                ),
                              ),
                              TextButton(
                                onPressed: _data.path.isEmpty
                                    ? null
                                    : () async {
                                        try {
                                          await widget.api.openIntakeFolder();
                                        } on DesktopApiException catch (err) {
                                          if (mounted) {
                                            setState(
                                              () =>
                                                  _message = () => err.message,
                                            );
                                          }
                                        }
                                      },
                                child: Text(tr('Open folder')),
                              ),
                              TextButton(
                                onPressed: _data.path.isEmpty
                                    ? null
                                    : () async {
                                        await Clipboard.setData(
                                          ClipboardData(text: _data.path),
                                        );
                                        if (mounted) {
                                          setState(
                                            () => _message = () => tr(
                                              'Intake folder path copied.',
                                            ),
                                          );
                                        }
                                      },
                                child: Text(tr('Copy path')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        shape: controlShape,
                        minimumSize: Size(0, 40),
                        side: BorderSide(color: context.palette.hairline),
                        foregroundColor: context.palette.ink,
                      ),
                      onPressed: _busy ? null : _load,
                      child: Text(tr('Refresh folder')),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: (_busy || _selected.isEmpty)
                          ? null
                          : _importSelected,
                      child: Text(
                        _selected.isEmpty
                            ? tr('Import selected')
                            : tr('Import selected ({0})', [_selected.length]),
                      ),
                    ),
                  ],
                ),
              ),
              if (_loading || _busy) LinearProgressIndicator(minHeight: 2),
              Divider(height: 1, color: context.palette.hairline),
              if (_data.rows.isEmpty)
                Padding(
                  padding: EdgeInsets.all(32),
                  child: Text(
                    tr('No invoices awaiting import in this folder'),
                    style: context.deskMeta,
                  ),
                )
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: 860),
                    child: DataTable(
                      headingRowColor: WidgetStateProperty.all(
                        context.palette.well,
                      ),
                      horizontalMargin: 24,
                      columns: [
                        DataColumn(
                          label: Checkbox(
                            value: allChecked,
                            onChanged: (_busy || eligible.isEmpty)
                                ? null
                                : (checked) {
                                    setState(() {
                                      _selected.clear();
                                      if (checked ?? false) {
                                        _selected.addAll(
                                          eligible.map((r) => r.id),
                                        );
                                      }
                                    });
                                  },
                          ),
                        ),
                        DataColumn(label: Text(tr('Invoice number / Issuer'))),
                        DataColumn(label: Text(tr('Invoice date'))),
                        DataColumn(
                          label: Text(tr('Face value')),
                          numeric: true,
                        ),
                        DataColumn(label: Text(tr('Billing period'))),
                        DataColumn(label: Text(tr('Status'))),
                      ],
                      rows: [
                        for (final row in _data.rows)
                          DataRow(
                            selected: _selected.contains(row.id),
                            cells: [
                              DataCell(
                                Checkbox(
                                  value: _selected.contains(row.id),
                                  onChanged: (_busy || !row.eligible)
                                      ? null
                                      : (checked) {
                                          setState(() {
                                            if (checked ?? false) {
                                              _selected.add(row.id);
                                            } else {
                                              _selected.remove(row.id);
                                            }
                                          });
                                        },
                                ),
                              ),
                              DataCell(
                                Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      row.number,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(row.seller, style: context.deskMeta),
                                  ],
                                ),
                              ),
                              DataCell(Text(row.date)),
                              DataCell(Text(row.displayAmount)),
                              DataCell(
                                Text(row.periodText(), style: context.deskMeta),
                              ),
                              DataCell(
                                Text(
                                  intakeStatusNames[row.status] ?? row.status,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              if (_data.warnings.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 10),
                  child: Text(
                    _data.warnings.join('\n'),
                    style: TextStyle(
                      color: context.palette.errorInk,
                      fontSize: 13,
                    ),
                  ),
                ),
              if (_outcomes.isNotEmpty)
                Padding(
                  key: const Key('intake-outcomes'),
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final item in _outcomes)
                        Text(
                          item.message.isEmpty
                              ? '${item.name}　${importOutcomeLabel(item.result)}'
                              : '${item.name}　${importOutcomeLabel(item.result)}：${item.message}',
                        ),
                      if (_outcomes.any((item) => item.result == 'error'))
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            key: const Key('retry-failed-intake'),
                            onPressed: _busy ? null : _retryFailed,
                            child: Text(tr('Retry failed files')),
                          ),
                        ),
                    ],
                  ),
                ),
              if (message.isNotEmpty)
                Container(
                  color: context.palette.well,
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 12),
                  child: Row(
                    children: [
                      Expanded(child: Text(message)),
                      if (_showInboxLink)
                        TextButton(
                          onPressed: widget.onOpenInbox,
                          child: Text(tr('View documents awaiting review ↗')),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Shared invoice mailbox (IMAP) panel mirroring `static/mail.js`.
class DesktopMailPanel extends StatefulWidget {
  final DesktopApiClient api;
  final bool isAdmin;
  final Future<void> Function()? onOpenSettings;
  final VoidCallback onBack;
  final VoidCallback onOpenInbox;
  final Future<void> Function() onDocumentsChanged;
  final Duration refreshInterval;

  const DesktopMailPanel({
    super.key,
    required this.api,
    required this.isAdmin,
    this.onOpenSettings,
    required this.onBack,
    required this.onOpenInbox,
    required this.onDocumentsChanged,
    this.refreshInterval = const Duration(seconds: 15),
  });

  @override
  State<DesktopMailPanel> createState() => _DesktopMailPanelState();
}

class _DesktopMailPanelState extends State<DesktopMailPanel> {
  MailStatus? _status;
  int? _historyId;
  int _statusRequest = 0;
  String? _statusError;
  bool _busy = false;
  ValueGetter<String>? _message;
  bool _showInboxLink = false;
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _loadStatus();
    _timer = Timer.periodic(widget.refreshInterval, (_) {
      if (!_busy) _loadStatus();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  bool _stillValid(int startEpoch) => mounted && widget.api.epoch == startEpoch;

  Future<void> _reloadAfterSettings() async {
    setState(() {
      _message = null;
      _showInboxLink = false;
    });
    await _loadStatus();
  }

  Future<void> _loadStatus() async {
    final startEpoch = widget.api.epoch;
    final request = ++_statusRequest;
    try {
      final status = await widget.api.mailStatus();
      if (!_stillValid(startEpoch) || request != _statusRequest) return;
      setState(() {
        _status = status;
        _statusError = null;
        final accounts = status.accounts ?? const [];
        if (accounts.length < 2 || !accounts.any((a) => a.id == _historyId)) {
          _historyId = null;
        }
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch) && request == _statusRequest) {
        setState(() => _statusError = err.message);
      }
    }
  }

  Future<void> _run(Future<void> Function(int startEpoch) task) async {
    if (_busy || !mounted) return;
    final startEpoch = widget.api.epoch;
    setState(() => _busy = true);
    try {
      await task(startEpoch);
    } on DesktopStaleWorkspaceException {
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sync(MailStatus? account) => _run((startEpoch) async {
    final accounts = _status!.accounts;
    final labels = {
      for (final item in accounts ?? const <MailStatus>[]) item.id: item.label,
    };
    setState(() {
      _historyId = account?.id;
      _message = () => tr('Fetching mail…');
      _showInboxLink = false;
    });
    try {
      final result = accounts == null
          ? await widget.api.syncMail()
          : account == null
          ? await widget.api.syncAllMail()
          : await widget.api.syncMailAccount(account.id);
      if (!_stillValid(startEpoch)) return;
      setState(() {
        _message = () => [
          if (account != null && labels.length > 1)
            '${account.label} · ${result.summary}'
          else
            result.summary,
          for (final item in result.results)
            if (item.error.isNotEmpty)
              '${labels[item.id] ?? item.id} · ${item.error}',
        ].join('\n');
        _showInboxLink = result.imported > 0;
      });
      await widget.onDocumentsChanged();
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    }
    if (_stillValid(startEpoch)) await _loadStatus();
  });

  String _emptyHint(MailStatus? status, bool multi) {
    if (multi) {
      return tr('Select a mailbox or fetch all to check for attachments.');
    }
    if (status == null) return '';
    if (status.configured) {
      return tr('Select “Fetch now” or wait for the next scheduled fetch.');
    }
    if (!widget.isAdmin) {
      return tr('Contact an administrator to set up the invoice mailbox.');
    }
    return widget.onOpenSettings != null
        ? tr('Open mailbox settings to add an invoice mailbox.')
        : tr('Enter the invoice mailbox details below and save.');
  }

  Widget _accountRow(MailStatus account) {
    final selected = _historyId == account.id;
    return Container(
      color: selected ? context.palette.well : null,
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  account.label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  [
                    if (account.address != account.label) account.address,
                    account.folder,
                    account.schedule,
                  ].join(' · '),
                  style: context.deskMeta,
                ),
                if (account.lastError.isNotEmpty)
                  Text(
                    tr('Last fetch failed: {0}', [account.lastError]),
                    key: Key('mail-error-${account.id}'),
                    style: context.deskMeta.copyWith(
                      color: context.palette.errorInk,
                    ),
                  )
                else if (account.lastResult != null)
                  Text(account.lastResult!.summary, style: context.deskMeta),
              ],
            ),
          ),
          TextButton(
            key: Key('mail-history-${account.id}'),
            onPressed: _busy
                ? null
                : () => setState(() {
                    _historyId = selected ? null : account.id;
                    _message = null;
                    _showInboxLink = false;
                  }),
            child: Text(selected ? tr('All mailboxes') : tr('Fetch history')),
          ),
          OutlinedButton(
            key: Key('mail-sync-${account.id}'),
            onPressed: _busy || account.running || !account.configured
                ? null
                : () => _sync(account),
            child: Text(account.running ? tr('Fetching…') : tr('Fetch now')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final message = _message?.call() ?? '';
    final accounts = _status?.accounts ?? const <MailStatus>[];
    final multi = accounts.length > 1;
    final single = accounts.singleOrNull;
    final status = single ?? _status;
    final selected = accounts.where((a) => a.id == _historyId).firstOrNull;
    final log = selected?.log ?? _status?.log ?? const <MailLogEntry>[];
    final running =
        (status?.running ?? false) || accounts.any((a) => a.running);
    final canSync =
        !_busy &&
        !running &&
        (multi
            ? accounts.any((a) => a.configured)
            : status?.configured == true);
    final showMailbox =
        selected == null &&
        (multi ||
            log.any(
              (entry) =>
                  entry.mailbox.isNotEmpty && entry.mailbox != single?.address,
            ));
    final showInbox = _showInboxLink || log.any((e) => e.doc != null);
    final labels = {for (final account in accounts) account.id: account.label};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            TextButton.icon(
              onPressed: widget.onBack,
              icon: const Icon(Icons.arrow_back, size: 16),
              label: Text(tr('Back to invoice sources')),
            ),
            const Spacer(),
            if (widget.isAdmin && widget.onOpenSettings != null)
              TextButton.icon(
                key: const Key('mail-open-settings'),
                onPressed: _busy
                    ? null
                    : () async {
                        final epoch = widget.api.epoch;
                        await widget.onOpenSettings!();
                        if (!_stillValid(epoch)) return;
                        await _reloadAfterSettings();
                      },
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: Text(tr('Mailbox settings')),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border.all(color: context.palette.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Invoice mailbox'),
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            status == null
                                ? tr('Reading mailbox status…')
                                : multi
                                ? tr(
                                    'Mailboxes: {0}. Manual fetch includes paused mailboxes.',
                                    [accounts.length],
                                  )
                                : status.line,
                            key: Key('mail-status'),
                            style: context.deskMeta,
                          ),
                        ],
                      ),
                    ),
                    FilledButton(
                      key: const Key('mail-sync'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: canSync ? () => _sync(single) : null,
                      child: Text(
                        running
                            ? tr('Fetching…')
                            : multi
                            ? tr('Fetch all')
                            : tr('Fetch now'),
                      ),
                    ),
                  ],
                ),
              ),
              if (_busy) LinearProgressIndicator(minHeight: 2),
              if (_statusError != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    _statusError!,
                    style: TextStyle(color: context.palette.errorInk),
                  ),
                ),
              if (multi) ...[
                context.palette.rule,
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 340),
                  child: ListView.separated(
                    primary: false,
                    shrinkWrap: true,
                    itemCount: accounts.length,
                    itemBuilder: (_, index) => _accountRow(accounts[index]),
                    separatorBuilder: (_, _) => context.palette.rule,
                  ),
                ),
              ],
              if (!multi && (status?.lastError ?? '').isNotEmpty)
                Container(
                  key: const Key('mail-error'),
                  color: context.palette.errorSurface,
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 10),
                  child: Text(
                    tr('Last fetch failed: {0}', [status!.lastError]),
                    style: TextStyle(
                      color: context.palette.errorInk,
                      fontSize: 13,
                    ),
                  ),
                ),
              Divider(height: 1, color: context.palette.hairline),
              if (message.isNotEmpty || showInbox || selected != null)
                Container(
                  color: context.palette.well,
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          message.isNotEmpty
                              ? message
                              : [
                                  tr('Fetch history'),
                                  if (selected != null) selected.label,
                                ].join(' · '),
                          key: const Key('mail-message'),
                        ),
                      ),
                      if (showInbox)
                        TextButton(
                          onPressed: widget.onOpenInbox,
                          child: Text(tr('View inbox ↗')),
                        ),
                    ],
                  ),
                ),
              if (log.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('No fetch history yet'),
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(_emptyHint(status, multi), style: context.deskMeta),
                    ],
                  ),
                )
              else
                SingleChildScrollView(
                  key: const Key('mail-log'),
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: 860),
                    child: DataTable(
                      headingRowColor: WidgetStateProperty.all(
                        context.palette.well,
                      ),
                      horizontalMargin: 24,
                      columns: [
                        DataColumn(label: Text(tr('Time'))),
                        if (showMailbox)
                          DataColumn(label: Text(tr('Invoice mailbox'))),
                        DataColumn(label: Text(tr('Sender'))),
                        DataColumn(label: Text(tr('Subject'))),
                        DataColumn(label: Text(tr('Attachments'))),
                        DataColumn(label: Text(tr('Result'))),
                      ],
                      rows: [
                        for (final entry in log)
                          DataRow(
                            cells: [
                              DataCell(Text(entry.time)),
                              if (showMailbox)
                                DataCell(
                                  Text(
                                    entry.mailbox.isNotEmpty
                                        ? entry.mailbox
                                        : labels[entry.accountId] ?? '—',
                                  ),
                                ),
                              DataCell(
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 220,
                                  ),
                                  child: Text(
                                    entry.sender,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              DataCell(
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 260,
                                  ),
                                  child: Text(
                                    entry.subject,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  entry.filename.isEmpty ? '—' : entry.filename,
                                ),
                              ),
                              DataCell(
                                Text(
                                  entry.resultText,
                                  style: TextStyle(
                                    color: entry.result == 'failed'
                                        ? context.palette.errorInk
                                        : context.palette.ink,
                                    fontWeight: entry.result == 'imported'
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
                child: Text(mailLinkNote, style: context.deskMeta),
              ),
            ],
          ),
        ),
        if (widget.isAdmin && widget.onOpenSettings == null && status != null)
          DesktopMailboxSettings(
            api: widget.api,
            onSaved: _reloadAfterSettings,
            legacy: _status!.accounts == null,
          ),
      ],
    );
  }
}

class DesktopMailboxSettings extends StatefulWidget {
  final DesktopApiClient api;
  final Future<void> Function()? onSaved;
  final bool legacy;
  const DesktopMailboxSettings({
    super.key,
    required this.api,
    this.onSaved,
    this.legacy = false,
  });

  @override
  State<DesktopMailboxSettings> createState() => _DesktopMailboxSettingsState();
}

class _DesktopMailboxSettingsState extends State<DesktopMailboxSettings> {
  bool _busy = false;
  final _accounts = <MailSettings>[];
  MailSettings? _settings;
  final _name = TextEditingController();
  String _preset = 'exmail';
  bool _enabled = false;
  ValueGetter<String>? _formMessage;
  final _host = TextEditingController();
  final _port = TextEditingController(text: '993');
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _folder = TextEditingController(text: 'INBOX');
  final _interval = TextEditingController(text: '10');
  final _lookback = TextEditingController(text: '30');
  final _linkHosts = TextEditingController();
  final _linkSenders = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _host,
      _port,
      _user,
      _password,
      _folder,
      _interval,
      _lookback,
      _linkHosts,
      _linkSenders,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  bool _stillValid(int startEpoch) => mounted && widget.api.epoch == startEpoch;

  Future<void> _loadSettings() async {
    final startEpoch = widget.api.epoch;
    try {
      if (widget.legacy) {
        final settings = await widget.api.mailSettings();
        if (_stillValid(startEpoch)) _fill(settings);
        return;
      }
      final accounts = await widget.api.mailAccounts();
      if (!_stillValid(startEpoch)) return;
      _accounts.addAll(accounts);
      _fill(accounts.firstOrNull ?? const MailSettings());
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) {
        setState(() => _formMessage = () => err.message);
      }
    }
  }

  void _fill(MailSettings settings) {
    setState(() {
      _settings = settings;
      _formMessage = null;
      _name.text = settings.name;
      _preset = mailPresetForHost(settings.host);
      final preset = mailPresets.firstWhere((p) => p.key == _preset);
      _host.text = settings.host.isEmpty ? preset.host : settings.host;
      _port.text = '${settings.port}';
      _user.text = settings.username;
      _password.clear();
      _folder.text = settings.folder;
      _interval.text = '${settings.intervalMinutes}';
      _lookback.text = '${settings.lookbackDays}';
      _linkHosts.text = settings.linkHosts;
      _linkSenders.text = settings.linkSenders;
      _enabled = settings.enabled;
    });
  }

  Map<String, Object?> _payload() {
    int number(TextEditingController c, int fallback) =>
        int.tryParse(c.text.trim()) ?? fallback;
    final password = _password.text.trim();
    final draft = MailSettings(
      name: _name.text.trim(),
      host: _host.text.trim(),
      port: number(_port, 993),
      username: _user.text.trim(),
      folder: _folder.text.trim().isEmpty ? 'INBOX' : _folder.text.trim(),
      linkHosts: _linkHosts.text.trim(),
      linkSenders: _linkSenders.text.trim(),
      enabled: _enabled,
      intervalMinutes: number(_interval, 10),
      lookbackDays: number(_lookback, 30),
    );
    final body = draft.toJson();
    if (_settings!.linkHosts.isNotEmpty) body['link_hosts'] = draft.linkHosts;
    if (_settings!.linkSenders.isNotEmpty) {
      body['link_senders'] = draft.linkSenders;
    }
    if (widget.legacy) body.remove('name');
    if (password.isNotEmpty) body['password'] = password;
    return body;
  }

  Future<void> _run(Future<void> Function(int startEpoch) task) async {
    if (_busy || !mounted) return;
    final startEpoch = widget.api.epoch;
    setState(() => _busy = true);
    try {
      await task(startEpoch);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) {
        setState(() => _formMessage = () => err.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() => _run((startEpoch) async {
    setState(() => _formMessage = () => tr('Connecting to mailbox…'));
    final result = widget.legacy
        ? await widget.api.testMail(_payload())
        : await widget.api.testMailAccount(_settings!.id, _payload());
    if (_stillValid(startEpoch)) {
      setState(
        () => _formMessage = () => tr('Connected. Messages in “{0}”: {1}.', [
          result.folder,
          result.messages,
        ]),
      );
    }
  });

  Future<void> _save() => _run((startEpoch) async {
    final saved = widget.legacy
        ? await widget.api.saveMailSettings(_payload())
        : await widget.api.saveMailAccount(_settings!.id, _payload());
    if (!_stillValid(startEpoch)) return;
    if (!widget.legacy) {
      final index = _accounts.indexWhere((item) => item.id == saved.id);
      if (index < 0) {
        _accounts.add(saved);
      } else {
        _accounts[index] = saved;
      }
    }
    _fill(saved);
    setState(() => _formMessage = () => tr('Saved.'));
    await widget.onSaved?.call();
  });

  Future<void> _toggle(MailSettings account) => _run((startEpoch) async {
    // Only send saved values, even if another mailbox has an unsaved draft.
    final saved = await widget.api.saveMailAccount(account.id, {
      ...account.toJson(),
      'enabled': !account.enabled,
    });
    if (!_stillValid(startEpoch)) return;
    setState(() {
      _accounts[_accounts.indexOf(account)] = saved;
      if (_settings?.id == saved.id) {
        _settings = saved;
        _enabled = saved.enabled;
      }
      _formMessage = null;
    });
    await widget.onSaved?.call();
  });

  Future<void> _delete(MailSettings account) async {
    final epoch = widget.api.epoch;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.paper,
        shape: controlShape,
        title: Text(tr('Delete mailbox')),
        content: Text(
          tr('Delete “{0}”? Previously imported documents will be kept.', [
            account.name.isEmpty
                ? account.username
                : '${account.name} · ${account.username}',
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const Key('mail-confirm-delete'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !_stillValid(epoch)) return;
    await _run((startEpoch) async {
      await widget.api.deleteMailAccount(account.id);
      if (!_stillValid(startEpoch)) return;
      setState(() => _accounts.remove(account));
      if (_settings?.id == account.id) {
        _fill(_accounts.firstOrNull ?? const MailSettings());
      }
      await widget.onSaved?.call();
    });
  }

  Widget _accountRow(MailSettings account) {
    final selected = _settings?.id == account.id;
    return Container(
      color: selected ? context.palette.well : null,
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  account.label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  [
                    if (account.name.isNotEmpty) account.username,
                    account.folder,
                    account.enabled
                        ? tr('Sync every {0} minutes', [
                            account.intervalMinutes,
                          ])
                        : tr('Automatic sync off'),
                  ].join(' · '),
                  style: context.deskMeta,
                ),
              ],
            ),
          ),
          TextButton(
            key: Key('mail-edit-${account.id}'),
            onPressed: _busy ? null : () => _fill(account),
            child: Text(tr('Edit')),
          ),
          TextButton(
            key: Key('mail-toggle-${account.id}'),
            onPressed: _busy ? null : () => _toggle(account),
            child: Text(account.enabled ? tr('Pause') : tr('Resume')),
          ),
          IconButton(
            key: Key('mail-delete-${account.id}'),
            tooltip: tr('Delete mailbox'),
            color: context.palette.errorInk,
            onPressed: _busy ? null : () => _delete(account),
            icon: const Icon(Icons.delete_outline, size: 19),
          ),
        ],
      ),
    );
  }

  Widget _field(
    String key,
    String label,
    TextEditingController controller, {
    bool obscure = false,
    String? hint,
    String? helper,
    bool number = false,
  }) => SizedBox(
    width: 310,
    child: TextField(
      key: Key(key),
      controller: controller,
      enabled: !_busy,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: number ? TextInputType.number : null,
      inputFormatters: number ? [FilteringTextInputFormatter.digitsOnly] : null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        filled: true,
        fillColor: context.palette.well,
        border: const UnderlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final formMessage = _formMessage?.call() ?? '';
    final unsupported = _preset == 'microsoft';
    final saved = _settings?.hasPassword ?? false;
    return Container(
      key: Key('mail-settings'),
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: context.palette.paper,
        border: Border(
          top: BorderSide(color: context.palette.actionInk, width: 2),
          left: BorderSide(color: context.palette.hairline),
          right: BorderSide(color: context.palette.hairline),
          bottom: BorderSide(color: context.palette.hairline),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(tr('Mailbox settings'), style: context.deskSection),
              ),
              if (!widget.legacy && _accounts.isNotEmpty)
                OutlinedButton.icon(
                  key: const Key('mail-add'),
                  onPressed: _busy ? null : () => _fill(const MailSettings()),
                  icon: const Icon(Icons.add, size: 17),
                  label: Text(tr('Add mailbox')),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              'Administrators can schedule each mailbox. Billdesk checks files before importing invoices and receipts, leaves read status unchanged and does not save message bodies.',
            ),
            style: context.deskMeta,
          ),
          const SizedBox(height: 14),
          if (_settings == null) ...[
            if (formMessage.isEmpty)
              const LinearProgressIndicator(minHeight: 2)
            else
              TextButton(
                onPressed: () => _run((_) => _loadSettings()),
                child: Text(tr('Retry')),
              ),
          ] else ...[
            if (_accounts.isNotEmpty) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 210),
                child: ListView.separated(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: _accounts.length,
                  itemBuilder: (_, index) => _accountRow(_accounts[index]),
                  separatorBuilder: (_, _) => context.palette.rule,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _settings!.id == 0 ? tr('Add mailbox') : tr('Edit mailbox'),
                style: context.deskSection,
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                if (!widget.legacy)
                  _field('mail-name', tr('Mailbox name'), _name),
                SizedBox(
                  width: 310,
                  child: DropdownButtonFormField<String>(
                    key: const Key('mail-preset'),
                    initialValue: _preset,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: tr('Email provider'),
                      filled: true,
                      fillColor: context.palette.well,
                      border: UnderlineInputBorder(),
                    ),
                    items: [
                      for (final preset in mailPresets)
                        DropdownMenuItem(
                          value: preset.key,
                          child: Text(
                            preset.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value == null) return;
                            final preset = mailPresets.firstWhere(
                              (p) => p.key == value,
                            );
                            setState(() {
                              _preset = value;
                              if (preset.host.isNotEmpty) {
                                _host.text = preset.host;
                                _port.text = '${preset.port}';
                              }
                            });
                          },
                  ),
                ),
                _field('mail-host', tr('Incoming mail server (IMAP)'), _host),
                _field('mail-port', tr('Port (SSL)'), _port, number: true),
                _field(
                  'mail-user',
                  tr('Email account'),
                  _user,
                  hint: tr('For example, fapiao@company.com'),
                ),
                _field(
                  'mail-password',
                  tr('Authorization code'),
                  _password,
                  obscure: true,
                  hint: saved
                      ? tr('Saved. Leave blank to keep the current value')
                      : null,
                  helper: saved
                      ? tr('Saved')
                      : tr('No authorization code saved'),
                ),
                _field('mail-folder', tr('Folder'), _folder),
                _field(
                  'mail-interval',
                  tr('Fetch interval (minutes, minimum 5)'),
                  _interval,
                  number: true,
                ),
                _field(
                  'mail-lookback',
                  tr('Days of mail to fetch on first sync'),
                  _lookback,
                  number: true,
                ),
                if (!widget.legacy) ...[
                  _field(
                    'mail-link-hosts',
                    tr('Trusted download hosts (blank to disable)'),
                    _linkHosts,
                    hint: 'bills.example.com',
                  ),
                  _field(
                    'mail-link-senders',
                    tr('Restrict senders (optional)'),
                    _linkSenders,
                    hint: 'billing@example.com',
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Checkbox(
                  key: const Key('mail-enabled'),
                  value: _enabled,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _enabled = value ?? false),
                ),
                Text(
                  tr('Fetch mail automatically'),
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            if (!widget.legacy) ...[
              Text(
                tr(
                  'Enter only trusted invoice provider hostnames, such as bills.example.com. Separate exact hosts or sender addresses with commas. With no sender restriction, anyone can trigger a download from a trusted host.',
                ),
                style: context.deskMeta,
              ),
              const SizedBox(height: 8),
            ],
            Text(mailPresetNote(_preset), style: context.deskMeta),
            const SizedBox(height: 14),
            Row(
              children: [
                OutlinedButton(
                  key: const Key('mail-test'),
                  style: OutlinedButton.styleFrom(
                    shape: controlShape,
                    minimumSize: Size(0, 40),
                    side: BorderSide(color: context.palette.hairline),
                    foregroundColor: context.palette.ink,
                  ),
                  onPressed: (_busy || unsupported) ? null : _test,
                  child: Text(tr('Test connection')),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('mail-save'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: (_busy || unsupported) ? null : _save,
                  child: Text(tr('Save')),
                ),
              ],
            ),
          ],
          if (formMessage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                formMessage,
                key: Key('mail-form-message'),
                style: context.deskMeta.copyWith(color: context.palette.ink),
              ),
            ),
        ],
      ),
    );
  }
}
