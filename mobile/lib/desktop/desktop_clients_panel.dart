import 'package:flutter/material.dart';

import '../client_ledger.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';
import 'desktop_rules.dart';

/// Client catalog for the shared workspace. Members can read it and attribute
/// discovered invoices to existing clients. Admins create and maintain clients.
class DesktopClientsPanel extends StatefulWidget {
  final DesktopApiClient api;
  final bool isAdmin;
  final List<DesktopDoc> docs;
  final Future<void> Function(int docId)? onOpenDocumentReview;
  final ValueChanged<List<LedgerClient>>? onClientsLoaded;

  /// Called after clients or invoice attribution change so docs reload.
  final Future<void> Function()? onChanged;

  const DesktopClientsPanel({
    super.key,
    required this.api,
    required this.isAdmin,
    this.docs = const [],
    this.onOpenDocumentReview,
    this.onClientsLoaded,
    this.onChanged,
  });

  @override
  State<DesktopClientsPanel> createState() => _DesktopClientsPanelState();
}

class _DesktopClientsPanelState extends State<DesktopClientsPanel> {
  final _name = TextEditingController();
  final _taxId = TextEditingController();
  final _editName = TextEditingController();
  final _editTaxId = TextEditingController();
  List<LedgerClient> _clients = const [];
  bool _loading = true;
  bool _absent = false;
  bool _busy = false;
  String _error = '';
  int? _openClientId;
  int? _editingClientId;

  bool _discoverShown = false;
  bool _discovering = false;
  List<DiscoveryCandidate> _candidates = const [];
  String? _openCandidateKey;
  final Set<int> _selectedDocs = {};
  AssignResult? _assignment;
  String _discoverError = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _taxId.dispose();
    _editName.dispose();
    _editTaxId.dispose();
    super.dispose();
  }

  static List<LedgerClient> _activeFirst(List<LedgerClient> clients) {
    return [
      for (final client in clients)
        if (client.active) client,
      for (final client in clients)
        if (!client.active) client,
    ];
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final clients = await widget.api.listClients(all: true);
      if (!mounted) return;
      setState(() {
        _clients = _activeFirst(clients);
        _absent = false;
        _loading = false;
      });
      widget.onClientsLoaded?.call(clients);
    } on DesktopApiException catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _absent = err.statusCode == 404;
        _clients = const [];
        _error = err.statusCode == 404 ? '' : err.message;
      });
    }
  }

  Future<void> _setDefaultCompany(int? id) async {
    if (_busy || _loading) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.api.setDefaultCompany(id);
      if (mounted) await _load();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _notifyChanged() async {
    await widget.onChanged?.call();
  }

  Future<void> _create() async {
    if (_busy || !widget.isAdmin) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a company name.');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final created = await widget.api.createClient(
        name: name,
        taxId: _taxId.text.trim(),
      );
      if (!mounted) return;
      _name.clear();
      _taxId.clear();
      setState(() {
        _clients = _activeFirst([
          created,
          for (final client in _clients)
            if (client.id != created.id) client,
        ]);
        _absent = false;
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleClient(int id) {
    setState(() {
      _openClientId = _openClientId == id ? null : id;
      _editingClientId = null;
    });
  }

  String _clientName(LedgerClient client) =>
      client.name.isEmpty ? tr('Company {0}', [client.id]) : client.name;

  /// Runs an admin change, then reloads the catalog and the parent docs.
  Future<bool> _mutate(Future<void> Function() action) async {
    if (_busy || !widget.isAdmin) return false;
    setState(() {
      _busy = true;
      _error = '';
    });
    var ok = false;
    try {
      await action();
      ok = true;
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (ok && mounted) {
      await _load();
      await _notifyChanged();
    }
    return ok;
  }

  void _startEdit(LedgerClient client) {
    _editName.text = client.name;
    _editTaxId.text = client.taxId;
    setState(() {
      _editingClientId = client.id;
      _error = '';
    });
  }

  Future<void> _saveEdit(LedgerClient client) async {
    final name = _editName.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a company name.');
      return;
    }
    final ok = await _mutate(
      () => widget.api.updateClient(
        client.id,
        name: name,
        taxId: _editTaxId.text.trim(),
      ),
    );
    if (ok && mounted) setState(() => _editingClientId = null);
  }

  Future<void> _setActive(LedgerClient client, bool active) async {
    await _mutate(() => widget.api.updateClient(client.id, active: active));
  }

  Future<bool> _confirm({
    required String message,
    required String action,
    required Key confirmKey,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: confirmKey,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _merge(LedgerClient source, int count, int targetId) async {
    final target = _clients.where((c) => c.id == targetId).firstOrNull;
    if (target == null) return;
    final a = _clientName(source);
    final b = _clientName(target);
    final ok = await _confirm(
      message: tr(
        'Merge the {1} documents from “{0}” into “{2}”? “{0}” will be deleted after the merge.',
        [a, count, b],
      ),
      action: tr('Merge'),
      confirmKey: const Key('client-merge-confirm'),
    );
    if (!ok || !mounted) return;
    final merged = await _mutate(
      () => widget.api.mergeClient(source.id, target.id),
    );
    if (merged && mounted) setState(() => _openClientId = target.id);
  }

  Future<void> _delete(LedgerClient client) async {
    final ok = await _confirm(
      message: tr('Delete company “{0}”?', [_clientName(client)]),
      action: tr('Delete'),
      confirmKey: const Key('client-delete-confirm'),
    );
    if (!ok || !mounted) return;
    final deleted = await _mutate(() => widget.api.deleteClient(client.id));
    if (deleted && mounted) setState(() => _openClientId = null);
  }

  Future<void> _discover() async {
    if (_discovering) return;
    setState(() {
      _discoverShown = true;
      _discovering = true;
      _discoverError = '';
    });
    try {
      final candidates = await widget.api.discoverClients();
      if (!mounted) return;
      setState(() {
        _candidates = candidates;
        final open = candidates
            .where((c) => c.key == _openCandidateKey)
            .firstOrNull;
        if (open == null) {
          _openCandidateKey = null;
          _selectedDocs.clear();
        } else {
          _selectDefault(open);
        }
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _discoverError = err.message);
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  void _selectDefault(DiscoveryCandidate candidate) {
    _selectedDocs
      ..clear()
      ..addAll([
        for (final doc in candidate.docs)
          if (doc.selectable && !doc.needsConsent) doc.id,
      ]);
  }

  void _toggleCandidate(DiscoveryCandidate candidate) {
    setState(() {
      if (_openCandidateKey == candidate.key) {
        _openCandidateKey = null;
        _selectedDocs.clear();
      } else {
        _openCandidateKey = candidate.key;
        _selectDefault(candidate);
      }
    });
  }

  Future<void> _assign(DiscoveryCandidate candidate) async {
    if (_busy) return;
    final docs = [
      for (final doc in candidate.docs)
        if (doc.selectable && _selectedDocs.contains(doc.id)) doc,
    ];
    if (docs.isEmpty) return;
    if (candidate.clientId == null && !widget.isAdmin) return;
    final allowTwoClient = docs.any((doc) => doc.needsConsent);
    setState(() {
      _busy = true;
      _discoverError = '';
      _assignment = null;
    });
    try {
      final result = candidate.clientId != null
          ? await widget.api.assignClients(
              clientId: candidate.clientId,
              docs: docs,
              allowTwoClient: allowTwoClient,
            )
          : await widget.api.assignClients(
              name: candidate.name,
              taxId: candidate.taxId,
              docs: docs,
              allowTwoClient: allowTwoClient,
            );
      if (!mounted) return;
      setState(() {
        _assignment = result;
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _discoverError = err.message);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    await _load();
    await _discover();
    await _notifyChanged();
  }

  @override
  Widget build(BuildContext context) {
    final byClient = <String, List<DesktopDoc>>{};
    for (final doc in widget.docs) {
      final id = doc.fields['client_id'] ?? '';
      if (id.isNotEmpty) (byClient[id] ??= []).add(doc);
    }
    return Container(
      key: Key('client-catalog'),
      color: context.palette.paper,
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr(
              'The assigned company bears the expense or receives the income. Use tags for projects and sources to avoid counting amounts twice.',
            ),
            style: context.deskMeta,
          ),
          const SizedBox(height: 16),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else if (_absent)
            Text(
              tr(
                'This workspace has no company directory. You can still review and export existing documents.',
              ),
              key: const Key('client-catalog-absent'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            )
          else ...[
            _defaultCompanyPicker(),
            const SizedBox(height: 16),
            if (widget.isAdmin) ...[
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 280,
                    child: TextField(
                      key: const Key('client-name-field'),
                      controller: _name,
                      decoration: InputDecoration(
                        labelText: tr('Company name'),
                        isDense: true,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: TextField(
                      key: const Key('client-tax-field'),
                      controller: _taxId,
                      decoration: InputDecoration(
                        labelText: tr('Tax ID'),
                        isDense: true,
                      ),
                    ),
                  ),
                  FilledButton(
                    key: const Key('client-create-button'),
                    onPressed: _busy ? null : _create,
                    child: Text(_busy ? tr('Adding…') : tr('Add company')),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ] else
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  tr(
                    'Members can view the directory. Only administrators can add companies.',
                  ),
                  style: context.deskMeta,
                ),
              ),
            Wrap(
              spacing: 10,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.rule),
                  label: Text(tr('Rule center')),
                  onPressed: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => DesktopRulesDialog(api: widget.api),
                  ),
                ),
                OutlinedButton(
                  key: const Key('client-discover-button'),
                  style: OutlinedButton.styleFrom(
                    shape: controlShape,
                    minimumSize: Size(0, 40),
                    side: BorderSide(color: context.palette.hairline),
                    foregroundColor: context.palette.ink,
                  ),
                  onPressed: _discovering ? null : _discover,
                  child: Text(
                    _discovering
                        ? tr('Searching…')
                        : tr('Find companies in existing invoices'),
                  ),
                ),
              ],
            ),
            if (_discoverShown) _discoverySection(),
            const SizedBox(height: 16),
            if (_clients.isEmpty)
              Text(
                tr('No companies yet.'),
                key: const Key('client-catalog-empty'),
              )
            else
              for (final client in _clients)
                _clientBlock(client, byClient['${client.id}'] ?? const []),
          ],
          if (_error.isNotEmpty) ...[
            SizedBox(height: 12),
            Text(
              tr(_error),
              key: const Key('client-catalog-error'),
              style: TextStyle(color: context.palette.errorInk),
            ),
          ],
        ],
      ),
    );
  }

  Widget _defaultCompanyPicker() {
    final active = _clients.where((client) => client.active);
    final selected = active.where((client) => client.isDefault).firstOrNull;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: InputDecorator(
          decoration: InputDecoration(labelText: tr('My default company')),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              key: const Key('default-company-picker'),
              isExpanded: true,
              isDense: true,
              value: selected?.id ?? 0,
              items: [
                DropdownMenuItem(
                  value: 0,
                  child: Text(tr('No default company')),
                ),
                for (final client in active)
                  DropdownMenuItem(
                    value: client.id,
                    child: Text(client.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy || active.isEmpty
                  ? null
                  : (value) {
                      if (value != (selected?.id ?? 0)) {
                        _setDefaultCompany(value == 0 ? null : value);
                      }
                    },
            ),
          ),
        ),
      ),
    );
  }

  Widget _discoverySection() {
    return Container(
      key: const Key('client-discovery'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      decoration: BoxDecoration(
        border: Border.all(color: context.palette.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Find companies in existing invoices'),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              'These buyers and sellers appear on invoices that have no assigned company.',
            ),
            style: context.deskMeta,
          ),
          const SizedBox(height: 10),
          if (_discovering && _candidates.isEmpty)
            const LinearProgressIndicator(minHeight: 2)
          else if (_candidates.isEmpty && _discoverError.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                tr('No invoices awaiting assignment.'),
                key: Key('client-discovery-empty'),
                style: context.deskMeta,
              ),
            )
          else
            for (final candidate in _candidates) _candidateBlock(candidate),
          if (_assignment case final result?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                [
                  tr('Invoices assigned: {0}', [result.assigned.length]),
                  for (final skip in result.skipped)
                    if (skip.reason.isNotEmpty) skip.reason,
                ].join(tr('; ')),
                key: Key('client-discovery-result'),
                style: TextStyle(
                  color: context.palette.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (_discoverError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _discoverError,
                key: Key('client-discovery-error'),
                style: TextStyle(color: context.palette.errorInk),
              ),
            ),
        ],
      ),
    );
  }

  Widget _candidateBlock(DiscoveryCandidate candidate) {
    final open = _openCandidateKey == candidate.key;
    final known = candidate.clientId != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: Material(
              color: context.palette.well,
              child: Ink(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      width: 3,
                      color: open
                          ? context.palette.orange
                          : context.palette.hairline,
                    ),
                  ),
                ),
                child: InkWell(
                  key: Key('discover-candidate-${candidate.key}'),
                  onTap: () => _toggleCandidate(candidate),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          open ? Icons.expand_more : Icons.chevron_right,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                candidate.name.isEmpty
                                    ? tr('Name missing')
                                    : candidate.name,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: context.palette.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                tr('{0}  As buyer: {1} · As seller: {2}', [
                                  candidate.taxId.isEmpty
                                      ? tr('Tax ID missing')
                                      : tr('Tax ID  {0}', [candidate.taxId]),
                                  candidate.buyerCount,
                                  candidate.sellerCount,
                                ]),
                                style: context.deskMeta,
                              ),
                            ],
                          ),
                        ),
                        if (known) _tag(tr('Already in directory')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (open) _candidateDocs(candidate),
        ],
      ),
    );
  }

  Widget _tag(String text, {Key? key}) => Container(
    key: key,
    margin: const EdgeInsets.only(left: 8),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: context.palette.paper,
      border: Border.all(color: context.palette.hairline),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: context.palette.ink,
      ),
    ),
  );

  Widget _candidateDocs(DiscoveryCandidate candidate) {
    final count = candidate.docs
        .where((doc) => doc.selectable && _selectedDocs.contains(doc.id))
        .length;
    final known = candidate.clientId != null;
    final allowed = known || widget.isAdmin;
    final label = known
        ? tr('Assign to this company ({0})', [count])
        : widget.isAdmin
        ? tr('Add company and assign ({0})', [count])
        : tr('Only administrators can add companies');
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 6, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final doc in candidate.docs) ...[
            _discoveryDocRow(doc),
            Divider(height: 1, thickness: 1, color: context.palette.hairline),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              key: Key('discover-assign-${candidate.key}'),
              onPressed: allowed && count > 0 && !_busy
                  ? () => _assign(candidate)
                  : null,
              child: Text(label),
            ),
          ),
        ],
      ),
    );
  }

  Widget _discoveryDocRow(DiscoveryDoc doc) {
    final counterparty = (doc.role == 'buyer' ? doc.supplier : doc.buyer)
        .trim();
    final number = doc.number.trim();
    final total = doc.total.trim();
    final currency = doc.currency.trim().toUpperCase();
    final amount = total.isEmpty
        ? '—'
        : currency == 'CNY'
        ? '¥ $total'
        : '${currency.isEmpty ? tr('Unspecified') : currency} $total';
    final role = switch (doc.role) {
      'buyer' => tr('Buyer'),
      'seller' => tr('Seller'),
      _ => doc.role,
    };
    final status = desktopStatusNames[doc.status] ?? doc.status;
    final note = doc.note.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: doc.selectable
                ? Checkbox(
                    key: Key('discover-doc-check-${doc.id}'),
                    value: _selectedDocs.contains(doc.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        _selectedDocs.add(doc.id);
                      } else {
                        _selectedDocs.remove(doc.id);
                      }
                    }),
                  )
                : null,
          ),
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  counterparty.isEmpty ? '—' : counterparty,
                  key: Key('discover-doc-${doc.id}'),
                  style: TextStyle(
                    color: context.palette.ink,
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
                if (note.isNotEmpty)
                  Text(
                    note,
                    key: Key('discover-doc-note-${doc.id}'),
                    style: doc.locked
                        ? TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            color: context.palette.orange,
                          )
                        : context.deskMeta.copyWith(fontSize: 12, height: 1.3),
                  ),
              ],
            ),
          ),
          SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: Text(number.isEmpty ? '—' : number, style: context.deskMeta),
          ),
          SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: Text(
              amount,
              textAlign: TextAlign.right,
              style: context.deskMeta.copyWith(
                color: context.palette.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          SizedBox(width: 24),
          SizedBox(width: 56, child: Text(role, style: context.deskMeta)),
          SizedBox(width: 60, child: Text(status, style: context.deskMeta)),
        ],
      ),
    );
  }

  Widget _clientBlock(LedgerClient client, List<DesktopDoc> rows) {
    final open = _openClientId == client.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: Material(
              color: context.palette.well,
              child: Ink(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      width: 3,
                      color: open
                          ? context.palette.orange
                          : context.palette.hairline,
                    ),
                  ),
                ),
                child: InkWell(
                  key: Key('client-row-${client.id}'),
                  onTap: () => _toggleClient(client.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          open ? Icons.expand_more : Icons.chevron_right,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  _clientName(client),
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: client.active
                                        ? context.palette.ink
                                        : context.palette.secondaryInk,
                                  ),
                                ),
                              ),
                              if (!client.active)
                                _tag(
                                  tr('Disabled'),
                                  key: Key('client-inactive-${client.id}'),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          tr('Documents: {0}', [rows.length]),
                          key: Key('client-invoice-count-${client.id}'),
                          style: context.deskMeta,
                        ),
                        const SizedBox(width: 18),
                        Text(
                          client.taxId.isEmpty
                              ? tr('Tax ID missing')
                              : tr('Tax ID  {0}', [client.taxId]),
                          style: context.deskMeta,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 6, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.isAdmin) _clientActions(client, rows.length),
                  if (rows.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        tr('This company has no documents yet.'),
                        key: Key('client-invoices-empty-${client.id}'),
                        style: context.deskMeta,
                      ),
                    )
                  else ...[
                    DefaultTextStyle(
                      style: context.deskMeta.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                      child: _invoiceColumns(
                        Text(tr('Supplier')),
                        Text(tr('Invoice number')),
                        Text(tr('Total incl. tax'), textAlign: TextAlign.right),
                        Text(tr('Status')),
                      ),
                    ),
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: context.palette.hairline,
                    ),
                    for (final doc in rows) ...[
                      _invoiceRow(doc),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: context.palette.hairline,
                      ),
                    ],
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _clientActions(LedgerClient client, int invoiceCount) {
    final id = client.id;
    final buttonStyle = OutlinedButton.styleFrom(
      shape: controlShape,
      minimumSize: Size(0, 36),
      side: BorderSide(color: context.palette.hairline),
      foregroundColor: context.palette.ink,
    );
    if (_editingClientId == id) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 260,
              child: TextField(
                key: Key('client-edit-name-$id'),
                controller: _editName,
                decoration: InputDecoration(
                  labelText: tr('Company name'),
                  isDense: true,
                ),
              ),
            ),
            SizedBox(
              width: 220,
              child: TextField(
                key: Key('client-edit-tax-$id'),
                controller: _editTaxId,
                decoration: InputDecoration(
                  labelText: tr('Tax ID'),
                  isDense: true,
                ),
              ),
            ),
            FilledButton(
              key: Key('client-edit-save-$id'),
              onPressed: _busy ? null : () => _saveEdit(client),
              child: Text(tr('Save')),
            ),
            OutlinedButton(
              key: Key('client-edit-cancel-$id'),
              style: buttonStyle,
              onPressed: _busy
                  ? null
                  : () => setState(() => _editingClientId = null),
              child: Text(tr('Cancel')),
            ),
          ],
        ),
      );
    }
    final targets = [
      for (final other in _clients)
        if (other.active && other.id != id) other,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton(
            key: Key('client-edit-$id'),
            style: buttonStyle,
            onPressed: _busy ? null : () => _startEdit(client),
            child: Text(tr('Edit')),
          ),
          OutlinedButton(
            key: Key('client-toggle-active-$id'),
            style: buttonStyle,
            onPressed: _busy ? null : () => _setActive(client, !client.active),
            child: Text(client.active ? tr('Disable') : tr('Enable')),
          ),
          Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: context.palette.paper,
              border: Border.all(color: context.palette.hairline),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                key: Key('client-merge-$id'),
                value: null,
                hint: Text(
                  tr('Merge into…'),
                  style: TextStyle(color: context.palette.ink),
                ),
                dropdownColor: context.palette.paper,
                items: [
                  for (final target in targets)
                    DropdownMenuItem(
                      value: target.id,
                      child: Text(_clientName(target)),
                    ),
                ],
                onChanged: _busy || targets.isEmpty
                    ? null
                    : (targetId) {
                        if (targetId != null) {
                          _merge(client, invoiceCount, targetId);
                        }
                      },
              ),
            ),
          ),
          OutlinedButton(
            key: Key('client-delete-$id'),
            style: buttonStyle,
            onPressed: _busy || invoiceCount > 0 ? null : () => _delete(client),
            child: Text(tr('Delete')),
          ),
          if (invoiceCount > 0)
            Text(
              tr(
                'Companies with documents can be merged or disabled but cannot be deleted.',
              ),
              style: context.deskMeta,
            ),
        ],
      ),
    );
  }

  Widget _invoiceColumns(
    Widget supplier,
    Widget number,
    Widget amount,
    Widget status,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Row(
        children: [
          Expanded(flex: 5, child: supplier),
          const SizedBox(width: 12),
          Expanded(flex: 3, child: number),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: amount),
          const SizedBox(width: 24),
          SizedBox(width: 76, child: status),
        ],
      ),
    );
  }

  Widget _invoiceRow(DesktopDoc doc) {
    final vendor = (doc.fields['supplier'] ?? '').trim();
    final number = (doc.fields['number'] ?? '').trim();
    final amountCents = doc.totalCents;
    final status = doc.mismatch
        ? tr('Original file conflict')
        : (desktopStatusNames[doc.status] ?? doc.status);
    return InkWell(
      key: Key('client-invoice-${doc.id}'),
      onTap: doc.isProcessing || widget.onOpenDocumentReview == null
          ? null
          : () {
              widget.onOpenDocumentReview!(doc.id);
            },
      child: _invoiceColumns(
        Text(
          vendor.isEmpty ? doc.name : vendor,
          key: Key('client-invoice-vendor-${doc.id}'),
          style: TextStyle(
            color: context.palette.ink,
            fontSize: 14,
            height: 1.4,
          ),
        ),
        Text(
          number.isEmpty ? '—' : number,
          key: Key('client-invoice-number-${doc.id}'),
          style: context.deskMeta,
        ),
        Text(
          amountCents == null
              ? '—'
              : formatOriginalAmount(doc.currencyCode, amountCents),
          key: Key('client-invoice-amount-${doc.id}'),
          textAlign: TextAlign.right,
          style: context.deskMeta.copyWith(
            color: context.palette.ink,
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          status,
          key: Key('client-invoice-status-${doc.id}'),
          style: context.deskMeta,
        ),
      ),
    );
  }
}

class ClientHintSelection {
  final int? id;
  final String name;

  const ClientHintSelection({required this.id, required this.name});
}

/// Loads the catalog, then lets the operator pick an optional upload hint.
Future<ClientHintSelection?> pickUploadClientHint(
  BuildContext context, {
  required DesktopApiClient api,
  required int? selectedId,
}) {
  return showDialog<ClientHintSelection>(
    context: context,
    builder: (context) => _UploadClientDialog(api: api, selectedId: selectedId),
  );
}

class _UploadClientDialog extends StatefulWidget {
  final DesktopApiClient api;
  final int? selectedId;

  const _UploadClientDialog({required this.api, required this.selectedId});

  @override
  State<_UploadClientDialog> createState() => _UploadClientDialogState();
}

class _UploadClientDialogState extends State<_UploadClientDialog> {
  List<LedgerClient> _clients = const [];
  bool _loading = true;
  bool _absent = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final clients = await widget.api.listClients();
      if (!mounted) return;
      setState(() {
        _clients = [
          for (final client in clients)
            if (client.active) client,
        ];
        _loading = false;
      });
    } on DesktopApiException catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _absent = err.statusCode == 404;
        _error = err.statusCode == 404 ? '' : err.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Company for upload')),
      content: SizedBox(
        width: 420,
        child: _loading
            ? const LinearProgressIndicator(minHeight: 2)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_absent)
                    Text(
                      tr(
                        'This workspace has no company directory. You can continue uploading without a company.',
                      ),
                      key: const Key('upload-catalog-absent'),
                    )
                  else ...[
                    Text(
                      tr(
                        'Used only as a recognition hint. If the document shows a different company, you must confirm the change manually.',
                      ),
                      style: context.deskMeta,
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('No company')),
                      onTap: () => Navigator.pop(
                        context,
                        const ClientHintSelection(id: null, name: ''),
                      ),
                    ),
                    for (final client in _clients)
                      ListTile(
                        key: Key('upload-client-${client.id}'),
                        contentPadding: EdgeInsets.zero,
                        selected: widget.selectedId == client.id,
                        title: Text(
                          client.name.isEmpty
                              ? tr('Company {0}', [client.id])
                              : client.name,
                        ),
                        subtitle: client.taxId.isEmpty
                            ? null
                            : Text(client.taxId),
                        onTap: () => Navigator.pop(
                          context,
                          ClientHintSelection(id: client.id, name: client.name),
                        ),
                      ),
                    if (_clients.isEmpty)
                      Text(
                        tr('The directory has no companies yet.'),
                        style: context.deskMeta,
                      ),
                  ],
                  if (_error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _error,
                        style: TextStyle(color: context.palette.errorInk),
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
      ],
    );
  }
}
