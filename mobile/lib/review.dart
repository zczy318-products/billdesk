import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';

import 'bill.dart';
import 'client_ledger.dart';
import 'client_review_section.dart';
import 'desk_style.dart';
import 'l10n.dart';
import 'ledger.dart';

class ReviewPage extends StatefulWidget {
  final Ledger book;
  final Bill bill;
  final List<LedgerClient> catalog;
  final ClientCatalogPresence catalogPresence;
  const ReviewPage({
    super.key,
    required this.book,
    required this.bill,
    this.catalog = const [],
    this.catalogPresence = ClientCatalogPresence.unknown,
  });
  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  late Bill bill;
  late final Map<String, TextEditingController> inputs;
  String? category;
  String note = '';
  bool working = false;
  String _clientId = '';
  String _direction = '';
  late final TextEditingController _invoiceKind;
  late final TextEditingController _tags;
  late final TextEditingController _ruleKeyword;
  bool _confirmClient = false;
  bool _rememberRule = false;
  late List<LedgerClient> _catalog;
  late ClientCatalogPresence _catalogPresence;
  bool _refreshingCatalog = false;

  @override
  void initState() {
    super.initState();
    bill = widget.bill;
    inputs = {
      for (final k in labels.keys.where((k) => k != 'category'))
        k: TextEditingController(text: bill.fields[k] ?? ''),
      'currency': TextEditingController(text: initialCurrency(bill.fields)),
    };
    category = categories.contains(bill.fields['category'])
        ? bill.fields['category']
        : null;
    _catalog = List<LedgerClient>.of(widget.catalog);
    _catalogPresence = widget.catalogPresence;
    _invoiceKind = TextEditingController();
    _tags = TextEditingController();
    _ruleKeyword = TextEditingController();
    _applyClassification(bill);
    note =
        documentProblem(bill.raw) ??
        intakeWarning(bill.fields, raw: bill.raw) ??
        (bill.ocrFailed ? '' : serviceLabel(bill.error));
  }

  @override
  void dispose() {
    for (final c in inputs.values) {
      c.dispose();
    }
    _invoiceKind.dispose();
    _tags.dispose();
    _ruleKeyword.dispose();
    super.dispose();
  }

  void _applyClassification(Bill next) {
    _clientId = displayedClientId(
      fields: next.fields,
      classification: next.classification,
    );
    _direction = (next.fields['direction'] ?? '').trim();
    _invoiceKind.text = next.fields['invoice_kind'] ?? '';
    _tags.text = next.fields['tags'] ?? '';
    _confirmClient = false;
    _rememberRule = false;
    _ruleKeyword.clear();
  }

  bool get _showClassification =>
      documentShowsClassification(bill.fields, bill.classification);

  Map<String, String> _editedFields() {
    final fields = <String, String>{
      for (final entry in inputs.entries) entry.key: entry.value.text,
      'category': category ?? '',
    };
    if (_showClassification) {
      final choices = clientChoices(
        selectedId: _clientId,
        selectedName: bill.fields['client_name'] ?? '',
        candidates: bill.classification?.candidates ?? const [],
        catalog: _catalog,
      );
      fields['client_id'] = _clientId.trim();
      fields['client_name'] = clientNameFor(
        _clientId,
        choices,
        bill.fields['client_name'] ?? '',
      );
      fields['direction'] = _direction.trim();
      fields['invoice_kind'] = _invoiceKind.text.trim();
      fields['tags'] = normalizeTagList(_tags.text);
    }
    return fields;
  }

  Future<void> save(bool approve) async {
    if (working) return;
    FocusScope.of(context).unfocus();
    setState(() {
      working = true;
      note = '';
    });
    try {
      final fields = _editedFields();
      if (_showClassification && _rememberRule && widget.book.remote != null) {
        if (!canRememberClientRule(
          clientId: fields['client_id'] ?? '',
          supplier: fields['supplier'] ?? '',
          keyword: _ruleKeyword.text,
        )) {
          throw FormatException(
            tr(
              'To save a rule, select a company and enter a supplier and an item keyword',
            ),
          );
        }
      }
      final resolution = clientResolutionBlock(
        approve: approve,
        confirmClient: _confirmClient,
        classificationStatus: bill.classification?.status,
        originalClientId: bill.fields['client_id'] ?? '',
        editedClientId: fields['client_id'] ?? '',
      );
      if (resolution != null) throw FormatException(resolution);
      final outcome = await widget.book.save(
        bill.id,
        fields,
        approve: approve,
        expectedRevision: bill.remoteRevision,
        confirmClient: _showClassification && _confirmClient,
        rememberRule:
            _showClassification && _rememberRule && widget.book.remote != null,
        ruleKeyword: _ruleKeyword.text,
      );
      if (mounted) Navigator.pop(context, outcome);
    } catch (e) {
      if (mounted) {
        setState(() => note = errorText(e));
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(note)));
      }
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> retryOcr() async {
    if (working) return;
    setState(() => working = true);
    try {
      await widget.book.recognize(bill, (msg) {
        if (mounted) setState(() => note = msg);
      });
      final refreshed = await widget.book.byId(bill.id);
      if (!mounted) return;
      setState(() {
        bill = refreshed;
        for (final entry in inputs.entries) {
          entry.value.text = bill.fields[entry.key] ?? '';
        }
        category = categories.contains(bill.fields['category'])
            ? bill.fields['category']
            : null;
        _applyClassification(bill);
        note =
            documentProblem(bill.raw) ??
            intakeWarning(bill.fields, raw: bill.raw) ??
            (bill.ocrFailed ? '' : serviceLabel(bill.error));
      });
    } catch (e) {
      if (mounted) setState(() => note = errorText(e));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _refreshCatalog() async {
    if (_refreshingCatalog || widget.book.remote == null) return;
    setState(() => _refreshingCatalog = true);
    try {
      final snapshot = await widget.book.refreshClientCatalog();
      if (!mounted || snapshot == null) return;
      setState(() {
        _catalog = snapshot.clients;
        _catalogPresence = snapshot.presence;
        if (snapshot.presence == ClientCatalogPresence.absent) {
          note = tr(
            'This workspace has no company directory. You can still review documents on this device.',
          );
        }
      });
    } catch (e) {
      if (mounted) setState(() => note = errorText(e));
    } finally {
      if (mounted) setState(() => _refreshingCatalog = false);
    }
  }

  Future<void> retrySync() async {
    if (working || widget.book.remote == null) return;
    setState(() {
      working = true;
      note = '';
    });
    try {
      await widget.book.retrySync(bill.id);
      final refreshed = await widget.book.byId(bill.id);
      if (!mounted) return;
      setState(() => bill = refreshed);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('Synced to shared workspace'))));
    } catch (e) {
      final refreshed = await widget.book.byId(bill.id);
      if (!mounted) return;
      setState(() {
        bill = refreshed;
        note = errorText(e);
      });
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> preview() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => OriginalPage(book: widget.book, bill: bill),
    ),
  );

  bool get locked => bill.approved || working;

  Widget textInput(String key, {String? hint, TextStyle? style}) => Semantics(
    label: serviceLabel(labels[key] ?? tr('Currency')),
    child: TextField(
      controller: inputs[key],
      readOnly: locked,
      onChanged: key == 'currency' ? (_) => setState(() {}) : null,
      keyboardType: key == 'total' || key == 'tax'
          ? const TextInputType.numberWithOptions(decimal: true)
          : key == 'date'
          ? TextInputType.datetime
          : TextInputType.text,
      style:
          style ??
          const TextStyle(
            color: ink,
            fontSize: 16,
            fontWeight: FontWeight.w500,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
      decoration: InputDecoration(
        border: InputBorder.none,
        isDense: true,
        constraints: const BoxConstraints(minHeight: 48),
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        hintText: bill.approved ? '—' : hint,
        hintStyle: const TextStyle(
          color: secondaryInk,
          fontSize: 14,
          fontWeight: FontWeight.w400,
        ),
      ),
    ),
  );

  String _activeCurrency() => canonicalCurrency(inputs['currency']?.text ?? '');

  List<Widget> _retainedFacts() {
    final rows = <(String, String)>[
      if ((bill.fields['buyer'] ?? '').trim().isNotEmpty)
        (tr('Buyer'), bill.fields['buyer']!.trim()),
      if ((bill.fields['subtotal'] ?? '').trim().isNotEmpty)
        (tr('Subtotal before tax'), bill.fields['subtotal']!.trim()),
      if ((bill.fields['paid'] ?? '').trim().isNotEmpty)
        (tr('Amount paid'), bill.fields['paid']!.trim()),
      if ((bill.fields['balance'] ?? '').trim().isNotEmpty)
        (tr('Balance due'), bill.fields['balance']!.trim()),
    ];
    return [for (final row in rows) fieldRow(row.$1, Text(row.$2))];
  }

  String _amountCaption(String key) {
    final code = _activeCurrency();
    final label = serviceLabel(labels[key] ?? key);
    if (code.isEmpty) return label;
    if (code == 'CNY') return tr('{0} (CNY)', [label]);
    return tr('{0} ({1})', [label, code]);
  }

  Widget amountInput(String key, double size) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ExcludeSemantics(child: Text(_amountCaption(key), style: metaStyle)),
      LayoutBuilder(
        builder: (context, box) => ValueListenableBuilder<TextEditingValue>(
          valueListenable: inputs[key]!,
          builder: (context, value, _) {
            final digits = math.max(4, value.text.length);
            final fitted = math.min(size, (box.maxWidth - 25) / digits * 1.85);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (_activeCurrency().isNotEmpty)
                  ExcludeSemantics(
                    child: Text(
                      _activeCurrency() == 'CNY' ? '¥' : _activeCurrency(),
                      style: figureStyle.copyWith(fontSize: size * .52),
                    ),
                  ),
                const SizedBox(width: 5),
                Expanded(
                  child: textInput(
                    key,
                    hint: key == 'total' ? tr('Enter amount') : tr('Optional'),
                    style: figureStyle.copyWith(
                      fontSize: math.max(15, fitted).toDouble(),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget fieldRow(String label, Widget input) {
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 22;
    final caption = ExcludeSemantics(child: Text(label, style: metaStyle));
    return Column(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 51),
          child: stacked
              ? Padding(
                  padding: const EdgeInsets.only(top: 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [caption, input],
                  ),
                )
              : Row(
                  children: [
                    SizedBox(width: 86, child: caption),
                    Expanded(child: input),
                  ],
                ),
        ),
        rule,
      ],
    );
  }

  Widget _statusBanner({
    required IconData icon,
    required Color accent,
    required String title,
    required String body,
    String? actionLabel,
    VoidCallback? onAction,
  }) => Container(
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    decoration: BoxDecoration(
      color: paper,
      border: Border(left: BorderSide(color: accent, width: 3)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: accent, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (body.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(body, style: metaStyle),
              ],
            ],
          ),
        ),
        if (actionLabel != null && onAction != null)
          TextButton(
            onPressed: working ? null : onAction,
            child: Text(actionLabel),
          ),
      ],
    ),
  );

  Widget _buildAttributionCard() {
    final shared = widget.book.remote != null;
    if (bill.approved) {
      final stamp = bill.approvedAt.replaceFirst('T', ' ').split('.').first;
      final String operatorLine;
      if (shared) {
        if (bill.approvedByVerified && bill.approvedBy.isNotEmpty) {
          operatorLine = tr('Reviewer: {0} (verified workspace member)', [
            bill.approvedBy,
          ]);
        } else {
          operatorLine = tr(
            'Reviewer: No verified member recorded (older workspace version or historical record)',
          );
        }
      } else {
        operatorLine = bill.approvedBy.isNotEmpty
            ? tr(
                'Offline review by {0} (local record only, membership unverified)',
                [bill.approvedBy],
              )
            : tr('Offline review (local record only, membership unverified)');
      }
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(14),
        color: paper,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              operatorLine,
              style: const TextStyle(
                color: ink,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (stamp.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(tr('Review time: {0}', [stamp]), style: metaStyle),
            ],
          ],
        ),
      );
    }

    if (shared) {
      final remote = widget.book.remote!;
      if (remote.operatorVerified && remote.operatorEmail.isNotEmpty) {
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            tr('Reviewing as {0} (verified workspace member)', [
              remote.operatorEmail,
            ]),
            style: metaStyle,
          ),
        );
      }
      return _statusBanner(
        icon: Icons.badge_outlined,
        accent: orange,
        title: tr('This device is not linked to a workspace member'),
        body: tr(
          'You can save drafts. Before confirming a review, ask an administrator to link this device to a member account under “Connect phone” in Billdesk on the computer.',
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Text(
        tr(
          'Offline mode: Reviews are stored only on this device and do not verify company membership.',
        ),
        style: metaStyle,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final largeType = MediaQuery.textScalerOf(context).scale(16) > 22;
    final shared = widget.book.remote != null;
    final statusHeading = switch (bill.state) {
      'approved' => tr('Reviewed'),
      'failed' => tr('Recognition failed · Check manually'),
      _ => tr('Pending review'),
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(
          bill.approved ? tr('Reviewed document') : tr('Review document'),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 5, 16, 24),
          children: [
            Material(
              color: paper,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _OriginalLink(book: widget.book, bill: bill, onTap: preview),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: rule,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 15, 16, 7),
                    child: LayoutBuilder(
                      builder: (context, box) {
                        if (largeType || box.maxWidth < 265) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              amountInput('total', 42),
                              rule,
                              const SizedBox(height: 10),
                              amountInput('tax', 30),
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 3, child: amountInput('total', 44)),
                            const SizedBox(width: 14),
                            Expanded(flex: 2, child: amountInput('tax', 32)),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            if (bill.ocrFailed)
              _statusBanner(
                icon: Icons.document_scanner_outlined,
                accent: orange,
                title: tr('Text recognition incomplete'),
                body: bill.error.isEmpty
                    ? tr(
                        'Could not extract fields automatically. Enter them from the original or retry recognition.',
                      )
                    : serviceLabel(bill.error),
                actionLabel: bill.remoteId == null
                    ? tr('Retry recognition')
                    : null,
                onAction: bill.remoteId == null ? retryOcr : null,
              ),
            if (shared && bill.remoteId == null)
              _statusBanner(
                icon: bill.syncFailed
                    ? Icons.cloud_off_outlined
                    : Icons.cloud_upload_outlined,
                accent: bill.syncFailed ? orange : actionInk,
                title: switch (bill.syncState) {
                  'sending' => tr('Sending to shared workspace'),
                  'failed' => tr(
                    'Transfer failed (original and recognized text saved)',
                  ),
                  _ => tr('Waiting to send to shared workspace'),
                },
                body: bill.syncFailed
                    ? (bill.syncError.isEmpty
                          ? tr(
                              'Could not connect to the workspace. Try again later.',
                            )
                          : serviceLabel(bill.syncError))
                    : tr(
                        'Sending will resume automatically when the workspace is reachable. You can also retry manually.',
                      ),
                actionLabel: tr('Retry sending'),
                onAction: retrySync,
              ),
            SheetHeading(tr('Document details'), statusHeading),
            ColoredBox(
              color: paper,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    fieldRow(
                      tr('Currency'),
                      textInput(
                        'currency',
                        hint: tr('Example: USD. Leave blank if unknown'),
                      ),
                    ),
                    if ((bill.fields['document_type'] ?? '').trim().isNotEmpty)
                      fieldRow(
                        tr('Document type'),
                        Text(documentTypeLabel(bill.fields['document_type']!)),
                      ),
                    ..._retainedFacts(),
                    fieldRow(
                      serviceLabel(labels['supplier']!),
                      textInput('supplier', hint: tr('Enter supplier')),
                    ),
                    fieldRow(
                      serviceLabel(labels['date']!),
                      textInput('date', hint: 'YYYY-MM-DD'),
                    ),
                    fieldRow(
                      serviceLabel(labels['category']!),
                      Semantics(
                        label: serviceLabel(labels['category']!),
                        child: bill.approved
                            ? Text(categoryLabel(category ?? '—'))
                            : DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: category,
                                  isExpanded: true,
                                  dropdownColor: paper,
                                  hint: Text(
                                    tr('Select category'),
                                    style: metaStyle,
                                  ),
                                  icon: const Icon(
                                    Icons.keyboard_arrow_down,
                                    size: 20,
                                  ),
                                  items: categories
                                      .map(
                                        (v) => DropdownMenuItem(
                                          value: v,
                                          child: Text(categoryLabel(v)),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: working
                                      ? null
                                      : (v) => setState(() => category = v),
                                ),
                              ),
                      ),
                    ),
                    fieldRow(
                      serviceLabel(labels['number']!),
                      textInput('number', hint: tr('Optional')),
                    ),
                    fieldRow(
                      serviceLabel(labels['item']!),
                      textInput('item', hint: tr('Optional')),
                    ),
                    ClientReviewSection(
                      locked: locked,
                      classification: bill.classification,
                      fields: bill.fields,
                      clientId: _clientId,
                      direction: _direction,
                      invoiceKind: _invoiceKind,
                      tags: _tags,
                      confirmClient: _confirmClient,
                      rememberRule: _rememberRule,
                      ruleKeyword: _ruleKeyword,
                      catalog: _catalog,
                      catalogPresence: _catalogPresence,
                      allowRememberRule: widget.book.remote != null,
                      onClientId: (value) => setState(() {
                        _clientId = value;
                        _confirmClient = false;
                      }),
                      onDirection: (value) =>
                          setState(() => _direction = value),
                      onConfirm: (value) =>
                          setState(() => _confirmClient = value),
                      onRemember: (value) =>
                          setState(() => _rememberRule = value),
                      onEdited: () => setState(() {}),
                      refreshingCatalog: _refreshingCatalog,
                      onRefreshCatalog: widget.book.remote == null
                          ? null
                          : _refreshCatalog,
                    ),
                  ],
                ),
              ),
            ),
            _buildAttributionCard(),
            if (note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.info_outline, color: ink, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          note,
                          style: const TextStyle(color: ink, fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 10),
            if (bill.history.isNotEmpty) ...[
              Material(
                color: paper,
                child: ExpansionTile(
                  shape: const Border(),
                  collapsedShape: const Border(),
                  iconColor: ink,
                  collapsedIconColor: ink,
                  title: Text(
                    tr('Activity history ({0})', [bill.history.length]),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  children: [
                    for (final entry in bill.history)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    serviceLabel(entry.action),
                                    style: const TextStyle(
                                      color: ink,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    [
                                      entry.stamp
                                          .replaceFirst('T', ' ')
                                          .split('.')
                                          .first,
                                      if (entry.actorEmail.isNotEmpty)
                                        entry.actorEmail,
                                      if (entry.actorDevice.isNotEmpty)
                                        entry.actorDevice,
                                    ].join('  ·  '),
                                    style: metaStyle,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            Material(
              color: paper,
              child: ExpansionTile(
                shape: const Border(),
                collapsedShape: const Border(),
                iconColor: ink,
                collapsedIconColor: ink,
                title: Text(
                  tr('Recognized text'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: SelectableText(
                      bill.raw.isEmpty ? tr('No text available') : bill.raw,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: bill.approved
          ? null
          : Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Material(
                color: paper,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 1,
                          child: TextButton(
                            onPressed: working ? null : () => save(false),
                            child: Text(tr('Save draft')),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: working ? null : () => save(true),
                            icon: const Icon(Icons.check, size: 20),
                            label: Text(tr('Confirm review')),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _OriginalLink extends StatefulWidget {
  final Ledger book;
  final Bill bill;
  final VoidCallback onTap;
  const _OriginalLink({
    required this.book,
    required this.bill,
    required this.onTap,
  });
  @override
  State<_OriginalLink> createState() => _OriginalLinkState();
}

class _OriginalLinkState extends State<_OriginalLink> {
  late final Future<Uint8List?>? thumbnail = widget.bill.isPdf
      ? pdfThumbnail()
      : null;

  Future<Uint8List?> pdfThumbnail() async {
    final doc = await PdfDocument.openFile(
      widget.book.original(widget.bill).path,
    );
    try {
      final page = await doc.getPage(1);
      try {
        final scale = 200 / math.max(page.width, page.height);
        return (await page.render(
          width: page.width * scale,
          height: page.height * scale,
          format: PdfPageImageFormat.png,
          backgroundColor: '#FFFFFF',
        ))?.bytes;
      } finally {
        await page.close();
      }
    } finally {
      await doc.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bill = widget.bill;
    final fallback = Icon(
      bill.isPdf ? Icons.description_outlined : Icons.image_outlined,
      color: secondaryInk,
    );
    final name =
        RegExp(
          r'^(scaled_|image_picker|[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-)',
        ).hasMatch(bill.name)
        ? tr('Original photo')
        : bill.name;
    final sourceText = sourceKindLabel(bill.sourceKind);
    return Semantics(
      button: true,
      label: tr('View original, {0}', [name]),
      onTap: widget.onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 52,
                  height: 62,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: well,
                    border: Border.all(color: hairline),
                  ),
                  child: bill.isPdf
                      ? FutureBuilder<Uint8List?>(
                          future: thumbnail,
                          builder: (_, snapshot) => snapshot.data == null
                              ? fallback
                              : Image.memory(
                                  snapshot.data!,
                                  fit: BoxFit.contain,
                                ),
                        )
                      : Image.file(
                          widget.book.original(bill),
                          cacheWidth: 180,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => fallback,
                        ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('View original'),
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      sourceText.isEmpty ? name : '$name · $sourceText',
                      style: metaStyle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.open_in_full, size: 19),
            ],
          ),
        ),
      ),
    );
  }
}

class OriginalPage extends StatefulWidget {
  final Ledger book;
  final Bill bill;
  const OriginalPage({super.key, required this.book, required this.bill});
  @override
  State<OriginalPage> createState() => _OriginalPageState();
}

class _OriginalPageState extends State<OriginalPage> {
  PdfControllerPinch? pdf;
  int page = 1, pages = 0;
  @override
  void initState() {
    super.initState();
    if (widget.bill.isPdf) {
      pdf = PdfControllerPinch(
        document: PdfDocument.openFile(widget.book.original(widget.bill).path),
      );
    }
  }

  @override
  void dispose() {
    pdf?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: well,
    appBar: AppBar(
      title: Text(
        pages > 0
            ? tr('Original document {0} / {1}', [page, pages])
            : tr('Original document'),
      ),
    ),
    body: SafeArea(
      child: pdf != null
          ? PdfViewPinch(
              controller: pdf!,
              onDocumentLoaded: (doc) {
                if (mounted) setState(() => pages = doc.pagesCount);
              },
              onPageChanged: (v) => setState(() => page = v),
            )
          : Center(
              child: InteractiveViewer(
                maxScale: 6,
                child: Image.file(
                  widget.book.original(widget.bill),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) =>
                      Text(tr('Cannot preview this photo')),
                ),
              ),
            ),
    ),
  );
}
