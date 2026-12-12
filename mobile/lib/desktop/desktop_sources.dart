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

  Future<void> _loadStatus() async {
    final startEpoch = widget.api.epoch;
    try {
      final status = await widget.api.mailStatus();
      if (_stillValid(startEpoch)) setState(() => _status = status);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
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

  Future<void> _sync() => _run((startEpoch) async {
    setState(() {
      _message = () => tr('Fetching mail…');
      _showInboxLink = false;
    });
    try {
      final result = await widget.api.syncMail();
      if (!_stillValid(startEpoch)) return;
      setState(() {
        _message = () => result.summary;
        _showInboxLink = result.imported > 0;
      });
      await widget.onDocumentsChanged();
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    }
    if (_stillValid(startEpoch)) await _loadStatus();
  });

  @override
  Widget build(BuildContext context) {
    final message = _message?.call() ?? '';
    final status = _status;
    final log = status?.log ?? const <MailLogEntry>[];
    final running = status?.running ?? false;
    final canSync = !_busy && !running && (status?.configured ?? false);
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
                      onPressed: canSync ? _sync : null,
                      child: Text(running ? tr('Fetching…') : tr('Fetch now')),
                    ),
                  ],
                ),
              ),
              if (_busy) LinearProgressIndicator(minHeight: 2),
              if ((status?.lastError ?? '').isNotEmpty)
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
                      Text(
                        (status?.configured ?? false)
                            ? tr(
                                'Select “Fetch now” or wait for the next scheduled fetch.',
                              )
                            : widget.isAdmin
                            ? tr(
                                'Enter the invoice mailbox details below and save.',
                              )
                            : tr(
                                'Contact an administrator to set up the invoice mailbox.',
                              ),
                        style: context.deskMeta,
                      ),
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
              if (message.isNotEmpty)
                Container(
                  color: context.palette.well,
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(message, key: const Key('mail-message')),
                      ),
                      if (_showInboxLink)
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
        if (widget.isAdmin && widget.onOpenSettings != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () async {
                await widget.onOpenSettings!();
                if (mounted) await _loadStatus();
              },
              icon: const Icon(Icons.settings_outlined),
              label: Text(tr('Mailbox settings')),
            ),
          )
        else if (widget.isAdmin)
          DesktopMailboxSettings(api: widget.api, onSaved: _loadStatus),
      ],
    );
  }
}

class DesktopMailboxSettings extends StatefulWidget {
  final DesktopApiClient api;
  final Future<void> Function()? onSaved;
  const DesktopMailboxSettings({super.key, required this.api, this.onSaved});

  @override
  State<DesktopMailboxSettings> createState() => _DesktopMailboxSettingsState();
}

class _DesktopMailboxSettingsState extends State<DesktopMailboxSettings> {
  bool _busy = false;
  MailSettings? _settings;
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

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    for (final controller in [
      _host,
      _port,
      _user,
      _password,
      _folder,
      _interval,
      _lookback,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  bool _stillValid(int startEpoch) => mounted && widget.api.epoch == startEpoch;

  Future<void> _loadSettings() async {
    final startEpoch = widget.api.epoch;
    try {
      final settings = await widget.api.mailSettings();
      if (_stillValid(startEpoch)) _fill(settings);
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
      _preset = mailPresetForHost(settings.host);
      final preset = mailPresets.firstWhere((p) => p.key == _preset);
      _host.text = settings.host.isEmpty ? preset.host : settings.host;
      _port.text = '${settings.port}';
      _user.text = settings.username;
      _password.clear();
      _folder.text = settings.folder;
      _interval.text = '${settings.intervalMinutes}';
      _lookback.text = '${settings.lookbackDays}';
      _enabled = settings.enabled;
    });
  }

  Map<String, Object?> _payload() {
    int number(TextEditingController c, int fallback) =>
        int.tryParse(c.text.trim()) ?? fallback;
    final password = _password.text.trim();
    return {
      'host': _host.text.trim(),
      'port': number(_port, 993),
      'username': _user.text.trim(),
      'folder': _folder.text.trim().isEmpty ? 'INBOX' : _folder.text.trim(),
      'enabled': _enabled,
      'interval_minutes': number(_interval, 10),
      'lookback_days': number(_lookback, 30),
      if (password.isNotEmpty) 'password': password,
    };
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

  Future<void> _test() => _run((startEpoch) async {
    setState(() => _formMessage = () => tr('Connecting to mailbox…'));
    try {
      final result = await widget.api.testMail(_payload());
      if (_stillValid(startEpoch)) {
        setState(
          () => _formMessage = () => tr('Connected. Messages in “{0}”: {1}.', [
            result.folder,
            result.messages,
          ]),
        );
      }
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) {
        setState(() => _formMessage = () => err.message);
      }
    }
  });

  Future<void> _save() => _run((startEpoch) async {
    try {
      final saved = await widget.api.saveMailSettings(_payload());
      if (!_stillValid(startEpoch)) return;
      _fill(saved);
      setState(() => _formMessage = () => tr('Saved.'));
      await widget.onSaved?.call();
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) {
        setState(() => _formMessage = () => err.message);
      }
    }
  });

  Widget _field(
    String key,
    String label,
    TextEditingController controller, {
    bool obscure = false,
    String? hint,
    String? helper,
    bool number = false,
  }) => SizedBox(
    width: 360,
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
          Text(
            tr('Mailbox settings'),
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              'An administrator sets this up once. Billdesk checks for attachments and scans their contents, importing only invoices and receipts into the inbox. It leaves read status unchanged and does not store message bodies.',
            ),
            style: context.deskMeta,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 16,
            runSpacing: 12,
            children: [
              SizedBox(
                width: 360,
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
                helper: saved ? tr('Saved') : tr('No authorization code saved'),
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
