import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../bill.dart';
import '../client_ledger.dart';
import '../client_review_section.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';
import 'desktop_links.dart';
import 'desktop_models.dart';
import 'desktop_platform.dart';

/// Desktop side-by-side review dialog pairing original invoice preview with editable fields.
class DesktopReviewDialog extends StatefulWidget {
  final DesktopApiClient api;
  final DesktopDoc initialDoc;
  final OdooVendorBillResult? initialOdoo;
  final bool Function()? isWorkspaceCurrent;
  final List<LedgerClient> catalog;
  final ClientCatalogPresence catalogPresence;
  final AiStatus aiStatus;

  const DesktopReviewDialog({
    super.key,
    required this.api,
    required this.initialDoc,
    this.initialOdoo,
    this.isWorkspaceCurrent,
    this.catalog = const [],
    this.catalogPresence = ClientCatalogPresence.unknown,
    this.aiStatus = AiStatus.off,
  });

  @override
  State<DesktopReviewDialog> createState() => _DesktopReviewDialogState();
}

enum _PreviewTab { original, transcript, history }

class _DesktopReviewDialogState extends State<DesktopReviewDialog> {
  late DesktopDoc _doc;
  late final Map<String, TextEditingController> _controllers;
  final Map<String, String> _fieldErrors = {};
  late String _documentType;
  String? _category;
  String _categoryBasis = '';
  bool _categoryManual = false;
  String _clientId = '';
  String _direction = '';
  bool _directionEdited = false;
  bool _ownershipEdited = false;
  String _expenseKind = '';
  final _advancedBy = TextEditingController();
  late final TextEditingController _invoiceKind;
  late final TextEditingController _tags;
  late final TextEditingController _ruleKeyword;
  bool _confirmClient = false;
  bool _rememberRule = false;
  List<LedgerClient> _catalog = const [];
  ClientCatalogPresence _catalogPresence = ClientCatalogPresence.unknown;
  bool _refreshingCatalog = false;
  List<String> _serverIssues = const [];
  String Function()? _formMessage;
  bool _stale = false;
  bool _saving = false;
  bool _suggesting = false;
  bool _aiFilling = false;
  // Fields last filled by AI fill, with the printed line that supports each.
  final Map<String, String> _aiMarks = {};
  AiFillResult? _aiAnalysis;
  bool _checkingVision = false;
  List<VisionComparison> _comparisons = const [];
  String? _visionError;
  OdooVendorBillResult? _odoo;
  bool _odooLoaded = false;
  bool _odooSending = false;
  String _odooDetail = '';
  int _odooTicket = 0;

  _PreviewTab _tab = _PreviewTab.original;
  int _currentPage = 1;
  bool _loadingPreview = true;
  Uint8List? _previewBytes;
  String _previewError = '';
  Map<String, dynamic>? _transcript;
  bool _loadingTranscript = false;
  final TransformationController _zoomController = TransformationController();

  @override
  void initState() {
    super.initState();
    _doc = widget.initialDoc;
    _controllers = {
      for (final key in {
        ...labels.keys.where((k) => k != 'category'),
        ...desktopPartyFields.keys,
        ...desktopOptionalAmounts.keys,
      })
        key: TextEditingController(text: _doc.fields[key] ?? ''),
      'currency': TextEditingController(text: initialCurrency(_doc.fields)),
    };
    _category = categories.contains(_doc.fields['category'])
        ? _doc.fields['category']
        : null;
    _categoryBasis = _doc.categoryBasis;
    _categoryManual = _doc.categoryManual;
    _invoiceKind = TextEditingController();
    _tags = TextEditingController();
    _ruleKeyword = TextEditingController();
    _applyClassification(_doc);
    _catalog = List<LedgerClient>.of(widget.catalog);
    _catalogPresence = widget.catalogPresence;
    _serverIssues = List<String>.of(_doc.issues);
    _formMessage = () =>
        documentProblem(_doc.raw) ??
        intakeWarning(_doc.fields, raw: _doc.raw) ??
        _doc.detail;
    _odoo = _doc.isApproved ? widget.initialOdoo : null;
    _odooLoaded = !_doc.isApproved || widget.initialOdoo != null;
    _loadPreview();
    _refreshCatalog(automatic: true);
    if (_doc.isApproved) _loadOdoo();
  }

  bool _workspaceOpen() => widget.isWorkspaceCurrent?.call() ?? true;

  Future<void> _loadOdoo() async {
    if (!_doc.isApproved || !_workspaceOpen()) return;
    final ticket = _odooTicket;
    try {
      final rows = await widget.api.odooVendorBillStatus([_doc.id]);
      if (!mounted || !_workspaceOpen() || _odooTicket != ticket) return;
      final match = rows.where((row) => row.docId == _doc.id).firstOrNull;
      setState(() {
        if (match != null) _odoo = match;
        _odooLoaded = true;
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (!mounted || !_workspaceOpen() || _odooTicket != ticket) return;
      setState(() {
        _odooLoaded = true;
        if (_odoo == null) _odooDetail = err.message;
      });
    }
  }

  Future<void> _sendOdoo() async {
    if (_odooSending || !_doc.isApproved || !_workspaceOpen()) return;
    if (_odoo != null && !_odoo!.retry) return;
    final ticket = ++_odooTicket;
    setState(() {
      _odooSending = true;
      _odooDetail = '';
    });
    try {
      final rows = await widget.api.sendOdooVendorBill(_doc.id);
      if (!mounted || !_workspaceOpen() || _odooTicket != ticket) return;
      final match = rows.where((row) => row.docId == _doc.id).firstOrNull;
      setState(() {
        if (match != null) {
          _odoo = match;
        } else {
          _odooDetail = 'No response received from Odoo.';
        }
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (!mounted || !_workspaceOpen() || _odooTicket != ticket) return;
      setState(() => _odooDetail = err.message);
    } finally {
      if (mounted && _odooTicket == ticket) {
        setState(() => _odooSending = false);
      }
    }
  }

  String _odooHeadline() {
    if (_odooSending) return tr('Sending to Odoo…');
    if (_odoo != null) return _odoo!.headline;
    if (_odooDetail.isNotEmpty) return tr(_odooDetail);
    if (!_odooLoaded) return tr('Loading Odoo status…');
    return tr('Not sent to Odoo yet.');
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _advancedBy.dispose();
    _invoiceKind.dispose();
    _tags.dispose();
    _ruleKeyword.dispose();
    _zoomController.dispose();
    super.dispose();
  }

  void _applyClassification(DesktopDoc doc) {
    _documentType = doc.fields['document_type'] ?? '';
    _clientId = displayedClientId(
      fields: doc.fields,
      classification: doc.classification,
    );
    _direction = (doc.fields['direction'] ?? '').trim();
    _directionEdited = false;
    _ownershipEdited = false;
    final kind = doc.fields['expense_kind'] ?? '';
    _expenseKind = expenseKindLabels.containsKey(kind) ? kind : '';
    _advancedBy.text = doc.fields['advanced_by'] ?? '';
    _invoiceKind.text = doc.fields['invoice_kind'] ?? '';
    _tags.text = doc.fields['tags'] ?? '';
    _confirmClient = false;
    _rememberRule = false;
    _ruleKeyword.clear();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _loadingPreview = true;
      _previewError = '';
      _zoomController.value = Matrix4.identity();
    });
    if (_doc.isStructuredInvoice) {
      if (!mounted) return;
      setState(() {
        _previewError = '';
        _loadingPreview = false;
      });
      return;
    }
    try {
      final bytes = _doc.isPdf
          ? await widget.api.docPdfPage(_doc.id, _currentPage)
          : await widget.api.docOriginal(_doc.id);
      if (!mounted) return;
      setState(() {
        _previewBytes = bytes;
        _loadingPreview = false;
      });
    } on DesktopApiException catch (err) {
      if (!mounted) return;
      setState(() {
        _previewError = err.message;
        _loadingPreview = false;
      });
    }
  }

  Future<void> _loadTranscriptIfNeeded() async {
    const electronicInvoiceMarker = '\u7535\u5b50\u53d1\u7968';
    if (_transcript != null || _loadingTranscript) return;
    if (!_doc.isPdf ||
        _doc.pages > 1 ||
        !_doc.raw
            .replaceAll(RegExp(r'\s+'), '')
            .contains(electronicInvoiceMarker)) {
      return;
    }
    setState(() => _loadingTranscript = true);
    try {
      final data = await widget.api.docTranscript(_doc.id);
      if (mounted) {
        setState(() {
          _transcript = data;
          _loadingTranscript = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingTranscript = false);
    }
  }

  Future<void> _openExternally([
    int? attachmentId,
    DesktopDoc? original,
  ]) async {
    final doc = original ?? _doc;
    try {
      final bytes = attachmentId == null
          ? await widget.api.docOriginal(doc.id)
          : await widget.api.docAttachment(doc.id, attachmentId);
      final filename = attachmentId == null
          ? doc.name
          : doc.attachments[attachmentId]!;
      final dir = await Directory.systemTemp.createTemp('billdesk-view-');
      final safeName = p.basename(filename).isEmpty
          ? 'doc-${doc.id}${doc.isPdf ? '.pdf' : '.png'}'
          : p.basename(filename);
      final target = File(p.join(dir.path, safeName));
      await target.writeAsBytes(bytes, flush: true);
      await openLocalFile(target.path);
    } catch (err) {
      if (mounted) {
        setState(
          () =>
              _formMessage = () =>
                  tr('Could not open the original externally: {0}', [err]),
        );
      }
    }
  }

  bool get _showClassification =>
      _catalog.any((client) => client.active) ||
      _expenseKind.isNotEmpty ||
      documentShowsClassification(_doc.fields, _doc.classification);

  String get _originalClientId => (_doc.fields['client_id'] ?? '').trim();
  bool get _clientChanged => _clientId != _originalClientId;
  bool get _needsClientConfirmation =>
      _clientChanged || _doc.classification?.needsExplicitResolution == true;
  bool get _isPersonalExpense =>
      _expenseKind.isNotEmpty && _expenseKind != 'pending';
  String get _effectiveDirection =>
      _isPersonalExpense ? 'purchase' : _direction;

  void _setClient(String id) {
    _ownershipEdited = true;
    if (_clientId == id) return;
    _clientId = id;
    _confirmClient = false;
    _inferDirection();
  }

  void _inferDirection() {
    if (_directionEdited || _doc.isApproved) return;
    final stored = (_doc.fields['direction'] ?? '').trim();
    if (!_clientChanged && stored.isNotEmpty) {
      _direction = stored;
      return;
    }
    final client = _pickerCatalog
        .where((c) => '${c.id}' == _clientId)
        .firstOrNull;
    if (client == null) {
      _direction = stored;
      return;
    }
    String nameKey(String? value) =>
        (value ?? '').replaceAll(RegExp(r'\s+'), '').toLowerCase();
    String taxKey(String? value) =>
        (value ?? '').replaceAll(RegExp(r'[\s–—-]+'), '').toUpperCase();
    bool matches(String side) {
      final tax = taxKey(_controllers['${side}_tax_id']!.text);
      final clientTax = taxKey(client.taxId);
      if (tax.isNotEmpty && clientTax.isNotEmpty) return tax == clientTax;
      final companyName = nameKey(client.name);
      return companyName.isNotEmpty &&
          companyName == nameKey(_controllers[side]!.text);
    }

    final buyer = matches('buyer');
    final supplier = matches('supplier');
    _direction = buyer == supplier ? stored : (buyer ? 'purchase' : 'sale');
  }

  void _applyDefaultCompany() {
    final classification = _doc.classification;
    if (_saving ||
        _ownershipEdited ||
        _doc.status != 'review' ||
        _clientId.isNotEmpty ||
        (_doc.fields['client_name'] ?? '').trim().isNotEmpty ||
        _expenseKind.isNotEmpty ||
        classification?.status != 'unassigned' ||
        classification!.candidates.isNotEmpty ||
        classification.hintId != null) {
      return;
    }
    final preferred = _catalog
        .where((c) => c.active && c.isDefault)
        .firstOrNull;
    if (preferred != null) _clientId = '${preferred.id}';
  }

  /// Active clients, plus the saved client of this invoice even when it is
  /// deactivated so the current selection stays visible.
  List<LedgerClient> get _pickerCatalog {
    final saved = int.tryParse((_doc.fields['client_id'] ?? '').trim());
    return [
      for (final client in _catalog)
        if (client.active || client.id == saved) client,
    ];
  }

  Map<String, String> _collectFields() {
    final overlay = <String, String>{
      for (final entry in _controllers.entries)
        entry.key: entry.value.text.trim(),
      'category': _category ?? '',
      'document_type': _documentType,
    };
    if (_showClassification) {
      final choices = clientChoices(
        selectedId: _clientId,
        selectedName: _doc.fields['client_name'] ?? '',
        candidates: _doc.classification?.candidates ?? const [],
        catalog: _pickerCatalog,
      );
      overlay['client_id'] = _clientId.trim();
      overlay['client_name'] = clientNameFor(
        _clientId,
        choices,
        _doc.fields['client_name'] ?? '',
      );
      overlay['direction'] = _effectiveDirection;
      if (_doc.fields.containsKey('expense_kind') || _expenseKind.isNotEmpty) {
        overlay['expense_kind'] = _expenseKind;
      }
      if (_doc.fields.containsKey('advanced_by') ||
          expenseRequiresAdvance(_expenseKind)) {
        overlay['advanced_by'] = expenseRequiresAdvance(_expenseKind)
            ? _advancedBy.text.trim()
            : '';
      }
      overlay['invoice_kind'] = _invoiceKind.text.trim();
      overlay['tags'] = normalizeTagList(_tags.text);
    }
    return mergeBillFields(_doc.fields, overlay, raw: _doc.raw);
  }

  String _moneyPrefix() {
    final code = canonicalCurrency(_controllers['currency']?.text ?? '');
    if (code.isEmpty) return '';
    if (code == 'CNY') return '¥ ';
    return '$code ';
  }

  String _periodAmount(String value) {
    final code = canonicalCurrency(_controllers['currency']?.text ?? '');
    if (code.isEmpty) return value;
    if (code == 'CNY') return '¥$value';
    return '$code $value';
  }

  List<String> _visibleIssues() {
    final local = approvalIssues(_collectFields(), raw: _doc.raw);
    final seen = local.toSet();
    return [
      ...local,
      for (final item in _serverIssues)
        if (seen.add(item)) item,
    ];
  }

  bool _validateBeforeApprove(Map<String, String> f) {
    final errors = <String, String>{};
    if ((f['supplier'] ?? '').isEmpty) {
      errors['supplier'] = 'Enter a supplier name';
    }
    if (billDate(f['date'] ?? '') == null) {
      errors['date'] = 'Enter a valid date, such as 2026-12-01';
    }
    if (!categories.contains(f['category'])) {
      errors['category'] = 'Select an expense category';
    }
    final gross = cents(f['total']);
    if (gross == null) {
      errors['total'] = currencyCodeOf(f) == 'CNY'
          ? 'Enter a nonnegative CNY amount with up to two decimal places'
          : 'Enter a nonnegative amount with up to two decimal places';
    }
    if (currencyCodeOf(f).isEmpty && needsCurrencyReview(_doc.raw)) {
      errors['currency'] = 'Enter a currency, such as USD';
    }
    if ((f['tax'] ?? '').isNotEmpty) {
      final tax = cents(f['tax']);
      if (tax == null || (gross != null && tax > gross)) {
        errors['tax'] = 'Tax must be between zero and the total including tax';
      }
    }
    for (final key in desktopOptionalAmounts.keys) {
      if ((f[key] ?? '').isNotEmpty && cents(f[key]) == null) {
        errors[key] =
            'Enter a nonnegative amount with up to two decimal places';
      }
    }
    final docIssue =
        documentProblem(_doc.raw) ?? intakeWarning(f, raw: _doc.raw);
    setState(() {
      _fieldErrors
        ..clear()
        ..addAll(errors);
      if (docIssue != null) {
        _formMessage = () => docIssue;
      }
    });
    return errors.isEmpty && docIssue == null;
  }

  Future<void> _save({required bool approve}) async {
    if (_saving || _stale || _doc.isApproved) return;
    final fields = _collectFields();
    final advancedBy = (fields['advanced_by'] ?? '').trim();
    final ownershipIssue = switch (_expenseKind) {
      'pending' when approve =>
        'Unassigned expenses can only be saved as drafts.',
      _
          when approve &&
              expenseRequiresAdvance(_expenseKind) &&
              advancedBy.isEmpty =>
        'Enter the name of the person who paid.',
      _ when approve && _isPersonalExpense && _clientId.isEmpty =>
        'Select a company before confirming.',
      _ => null,
    };
    if (ownershipIssue != null) {
      setState(() => _formMessage = () => tr(ownershipIssue));
      return;
    }
    if (_showClassification && _rememberRule) {
      if (!canRememberClientRule(
        clientId: fields['client_id'] ?? '',
        supplier: fields['supplier'] ?? '',
        keyword: _ruleKeyword.text,
      )) {
        setState(
          () => _formMessage = () => tr(
            'Select a company and enter a supplier and item keyword to save this rule',
          ),
        );
        return;
      }
    }
    final resolution = clientResolutionBlock(
      approve: approve || _clientChanged,
      confirmClient: _confirmClient,
      classificationStatus: _doc.classification?.status,
      originalClientId: _originalClientId,
      editedClientId: fields['client_id'] ?? '',
    );
    if (resolution != null) {
      setState(() => _formMessage = () => resolution);
      return;
    }
    if (approve) {
      if (!_validateBeforeApprove(fields)) return;
      fields['date'] = normalizeDate(billDate(fields['date']!)!);
      _controllers['date']!.text = fields['date']!;
    }
    setState(() {
      _saving = true;
      _formMessage = null;
      _fieldErrors.clear();
    });
    try {
      if (approve) {
        try {
          final serverIssues = await widget.api.previewIssues(
            _doc.id,
            fields,
            confirmClient: _showClassification && _confirmClient,
          );
          if (!mounted || !_workspaceOpen()) return;
          if (serverIssues.isNotEmpty) {
            setState(() {
              _serverIssues = serverIssues;
              _formMessage = () =>
                  tr('Resolve the issues below before confirming the review.');
            });
            return;
          }
          _serverIssues = const [];
        } on DesktopStaleWorkspaceException {
          return;
        } on DesktopApiException {
          // The review request repeats validation when preview is unavailable.
        }
      }
      if (!mounted || !_workspaceOpen()) return;
      await widget.api.reviewDoc(
        id: _doc.id,
        revision: _doc.revision,
        fields: fields,
        approve: approve,
        categoryManual: _categoryManual,
        confirmClient: _showClassification && _confirmClient,
        rememberRule: _showClassification && _rememberRule,
        ruleKeyword: _ruleKeyword.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(approve ? 'approved' : 'draft');
    } on DesktopApiException catch (err) {
      if (!mounted) return;
      if (err.statusCode == 409) {
        setState(() {
          _stale = true;
          _formMessage = () => tr(
            'This document was updated elsewhere. Your input is still here. Load the latest version to continue.',
          );
        });
      } else {
        setState(() => _formMessage = () => err.message);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reloadLatest() async {
    setState(() => _saving = true);
    try {
      final latest = await widget.api.docDetail(_doc.id);
      if (!mounted) return;
      setState(() {
        _doc = latest;
        _stale = false;
        _fieldErrors.clear();
        _aiMarks.clear();
        _aiAnalysis = null;
        _comparisons = const [];
        _visionError = null;
        for (final entry in _controllers.entries) {
          entry.value.text = entry.key == 'currency'
              ? initialCurrency(latest.fields)
              : (latest.fields[entry.key] ?? '');
        }
        _category = categories.contains(latest.fields['category'])
            ? latest.fields['category']
            : null;
        _categoryBasis = latest.categoryBasis;
        _categoryManual = latest.categoryManual;
        _applyClassification(latest);
        _inferDirection();
        _serverIssues = List<String>.of(latest.issues);
        _formMessage = () =>
            documentProblem(latest.raw) ??
            intakeWarning(latest.fields, raw: latest.raw) ??
            latest.detail;
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _formMessage = () => err.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _refreshCatalog({bool automatic = false}) async {
    if (_refreshingCatalog) return;
    setState(() => _refreshingCatalog = true);
    try {
      // All clients so a deactivated current client can be labelled.
      final clients = await widget.api.listClients(all: true);
      if (!mounted || !_workspaceOpen()) return;
      setState(() {
        _catalog = clients;
        _catalogPresence = ClientCatalogPresence.present;
        _applyDefaultCompany();
        _inferDirection();
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (!mounted || !_workspaceOpen()) return;
      setState(() {
        if (err.statusCode == 404) {
          _catalog = const [];
          _catalogPresence = ClientCatalogPresence.absent;
        }
        if (!automatic) {
          _formMessage = () => err.statusCode == 404
              ? tr(
                  'This workspace has no company directory. You can still review existing documents.',
                )
              : err.message;
        }
      });
    } finally {
      if (mounted) setState(() => _refreshingCatalog = false);
    }
  }

  Future<void> _suggestWithAi() async {
    if (_suggesting || _doc.isApproved) return;
    setState(() {
      _suggesting = true;
      _formMessage = null;
    });
    try {
      final suggestions = await widget.api.suggestFields(_doc.id);
      if (!mounted) return;
      setState(() {
        _categoryBasis = suggestions.basis;
        if (suggestions.manual || _categoryManual) {
          _categoryManual = _categoryManual || suggestions.manual;
          _formMessage = () => suggestions.basis;
          return;
        }
        for (final entry in suggestions.fields.entries) {
          if (entry.key == 'category') continue;
          if (_controllers.containsKey(entry.key) &&
              _controllers[entry.key]!.text.trim().isEmpty) {
            _controllers[entry.key]!.text = entry.value;
          }
        }
        _inferDirection();
        if ((_category == null || _category!.isEmpty) &&
            categories.contains(suggestions.category)) {
          _category = suggestions.category;
        } else if ((_category == null || _category!.isEmpty) &&
            categories.contains(suggestions.fields['category'])) {
          _category = suggestions.fields['category'];
        }
        _formMessage = () => suggestions.basis.isEmpty
            ? tr('Blank fields checked. Review against the original.')
            : suggestions.basis;
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _formMessage = () => err.message);
    } finally {
      if (mounted) setState(() => _suggesting = false);
    }
  }

  Map<String, String> _aiValues() => {
    // Older workspaces omit the extended fields from document details.
    for (final entry in _controllers.entries)
      if (labels.containsKey(entry.key) || _doc.fields.containsKey(entry.key))
        entry.key: entry.value.text,
    'category': _category ?? '',
  };

  Future<void> _fillWithAi() async {
    if (_aiFilling || _doc.isApproved) return;
    final blank = aiBlankKeys(_aiValues());
    final doc = _doc;
    setState(() {
      _aiFilling = true;
      _formMessage = null;
    });
    try {
      final result = await widget.api.aiFill(doc.id, blank);
      if (!mounted || !_workspaceOpen() || !identical(_doc, doc)) return;
      setState(() {
        _aiAnalysis = result;
        final keys = aiApplicableKeys(
          _aiValues(),
          result,
          categories,
        ).where(blank.contains).toList();
        for (final key in keys) {
          final value = result.fields[key]!.trim();
          if (key == 'category') {
            _category = value;
            _categoryBasis = '';
          } else {
            _controllers[key]!.text = value;
          }
          _fieldErrors.remove(key);
          _aiMarks[key] = result.evidence[key] ?? '';
        }
        if (keys.any(desktopPartyFields.containsKey)) _inferDirection();
        _formMessage = () => result.message(keys.length);
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _formMessage = () => err.message);
    } finally {
      if (mounted) setState(() => _aiFilling = false);
    }
  }

  Future<void> _checkVision(VisionTarget vision) async {
    if (_checkingVision || !_workspaceOpen() || _stale) return;
    final doc = _doc;
    final epoch = widget.api.epoch;
    bool current() =>
        mounted &&
        _workspaceOpen() &&
        identical(_doc, doc) &&
        widget.api.epoch == epoch;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Check image')),
        content: Text(
          tr(
            'Send images of all {0} page(s) of this document to {1} (model {2})? Images may contain names, tax IDs and amounts. The check leaves your form unchanged.',
            [doc.pages, vision.host, vision.model],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('vision-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const Key('vision-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Send images')),
          ),
        ],
      ),
    );
    if (confirmed != true || !current()) return;
    setState(() {
      _checkingVision = true;
      _comparisons = const [];
      _visionError = null;
    });
    try {
      final rows = await widget.api.checkVision(
        doc,
        vision,
        confirmImage: true,
      );
      if (current()) setState(() => _comparisons = rows);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (current()) setState(() => _visionError = err.message);
    } finally {
      if (mounted) setState(() => _checkingVision = false);
    }
  }

  Widget _visionResults() {
    final error = _visionError;
    if (error != null) {
      return Text(switch (error) {
        'vision_changed' => tr(
          'The document or model settings changed. Reopen the review and confirm again.',
        ),
        'vision_unavailable' => tr(
          'Could not prepare the document images. Check the recognition results and file. PDFs can have up to 5 pages.',
        ),
        'vision_invalid_result' => tr(
          'The vision model returned no usable fields. Check the original manually.',
        ),
        _ => tr(
          'Image check failed. Check the model settings and network, then try again.',
        ),
      }, style: TextStyle(color: context.palette.orange));
    }
    final names = {
      ...desktopPartyFields,
      ...desktopOptionalAmounts,
      'date': 'Document date',
      'number': 'Document / invoice number',
      'item': 'Goods or services',
      'currency': 'Currency',
      'total': 'Total',
      'tax': 'Tax',
    };
    final count = _comparisons.where((row) => row.different).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr(
            'OCR vs. vision model · Differences: {0}. Verify against the original. Your form is unchanged.',
            [count],
          ),
          style: context.deskMeta,
        ),
        for (final row in _comparisons)
          if (names[row.field] case final name?)
            ListTile(
              key: Key('vision-${row.field}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: row.different
                  ? Icon(Icons.warning_amber, color: context.palette.orange)
                  : const Icon(Icons.check),
              title: Text(
                row.different ? tr('Difference · {0}', [tr(name)]) : tr(name),
              ),
              subtitle: SelectableText(
                tr('OCR: {0} · Vision: {1}', [
                  row.ocr.isEmpty ? tr('Not detected') : row.ocr,
                  row.vision.isEmpty ? tr('Not detected') : row.vision,
                ]),
              ),
            ),
      ],
    );
  }

  Widget _fieldLabel(String keyName, String label) {
    if (!_aiMarks.containsKey(keyName)) {
      return Text(label, style: context.deskMeta);
    }
    return Wrap(
      spacing: 6,
      children: [
        Text(label, style: context.deskMeta),
        Container(
          key: Key('review-ai-tag-$keyName'),
          padding: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            border: Border.all(color: context.palette.actionInk),
          ),
          child: Text(
            tr('AI suggestion'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: context.palette.actionInk,
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _aiEvidence(String keyName) {
    final evidence = _aiMarks[keyName] ?? '';
    if (evidence.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          tr('Source text: {0}', [evidence]),
          key: Key('review-ai-evidence-$keyName'),
          style: context.deskMeta,
        ),
      ),
    ];
  }

  Future<void> _pickDate() async {
    final current = billDate(_controllers['date']!.text) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        _controllers['date']!.text = normalizeDate(picked);
        _fieldErrors.remove('date');
        _aiMarks.remove('date');
      });
    }
  }

  void _scaleZoom(double factor) {
    final next = _zoomController.value.clone()
      ..scaleByDouble(factor, factor, 1, 1);
    _zoomController.value = next;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width * 0.92).clamp(880.0, 1260.0);
    final dialogHeight = (size.height * 0.88).clamp(560.0, 900.0);
    final locked = _doc.isApproved || _saving;

    return Dialog(
      backgroundColor: context.palette.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: context.palette.hairline),
      ),
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            // Header bar
            Container(
              padding: const EdgeInsets.fromLTRB(24, 14, 16, 14),
              decoration: BoxDecoration(
                color: context.palette.paper,
                border: Border(
                  bottom: BorderSide(color: context.palette.hairline),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${serviceLabel(_doc.origin)} · ${desktopStatusNames[_doc.status] ?? _doc.status}',
                          style: context.deskMeta,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _doc.displayTitle,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: context.palette.ink,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.compare_arrows),
                    label: Text(tr('Receipt links and duplicate comparison')),
                    onPressed:
                        _saving || _aiFilling || _suggesting || _odooSending
                        ? null
                        : () async {
                            final result = await showDialog<String>(
                              context: context,
                              barrierDismissible: false,
                              builder: (_) => DesktopLinksDialog(
                                api: widget.api,
                                doc: _doc,
                                openOriginal: (doc) =>
                                    _openExternally(null, doc),
                                isCurrent: _workspaceOpen,
                              ),
                            );
                            if (context.mounted &&
                                result != null &&
                                _workspaceOpen()) {
                              Navigator.pop(context, result);
                            }
                          },
                  ),
                  IconButton(
                    tooltip: tr('Close review'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            // Split body: Left Original/Transcript/History, Right Editable Review Form
            Expanded(
              child: Row(
                children: [
                  Expanded(flex: 11, child: _buildLeftPane()),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: context.palette.hairline,
                  ),
                  Expanded(flex: 9, child: _buildRightForm(locked)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeftPane() {
    final originalLabel = _doc.isSourceScreenshot
        ? tr('Source screenshot')
        : tr('Original document');
    final transcriptLabel = _doc.isSourceScreenshot
        ? tr('Invoice history')
        : tr('Recognized text');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: context.palette.well,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 6,
                children: [
                  _tabButton(_PreviewTab.original, originalLabel),
                  _tabButton(_PreviewTab.transcript, transcriptLabel),
                  _tabButton(
                    _PreviewTab.history,
                    tr('Activity ({0})', [_doc.history.length]),
                  ),
                ],
              ),
              if (_tab == _PreviewTab.original)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_doc.isPdf && _doc.pages > 1) ...[
                      IconButton(
                        tooltip: tr('Previous page'),
                        onPressed: _currentPage > 1 && !_loadingPreview
                            ? () {
                                _currentPage--;
                                _loadPreview();
                              }
                            : null,
                        icon: const Icon(Icons.chevron_left, size: 20),
                      ),
                      Text(
                        '$_currentPage / ${_doc.pages}',
                        style: context.deskMeta,
                      ),
                      IconButton(
                        tooltip: tr('Next page'),
                        onPressed: _currentPage < _doc.pages && !_loadingPreview
                            ? () {
                                _currentPage++;
                                _loadPreview();
                              }
                            : null,
                        icon: const Icon(Icons.chevron_right, size: 20),
                      ),
                    ],
                    IconButton(
                      tooltip: tr('Zoom out'),
                      onPressed: () => _scaleZoom(0.85),
                      icon: const Icon(Icons.zoom_out, size: 19),
                    ),
                    IconButton(
                      tooltip: tr('Zoom in'),
                      onPressed: () => _scaleZoom(1.2),
                      icon: const Icon(Icons.zoom_in, size: 19),
                    ),
                    IconButton(
                      tooltip: tr('Reset zoom'),
                      onPressed: () =>
                          _zoomController.value = Matrix4.identity(),
                      icon: const Icon(Icons.fit_screen_outlined, size: 19),
                    ),
                    if (_doc.attachments.isNotEmpty)
                      PopupMenuButton<int>(
                        tooltip: tr('Open linked original'),
                        icon: const Icon(Icons.attach_file),
                        itemBuilder: (context) => [
                          for (final entry in _doc.attachments.entries)
                            PopupMenuItem(
                              value: entry.key,
                              child: Text(entry.value),
                            ),
                        ],
                        onSelected: _openExternally,
                      ),
                    TextButton.icon(
                      onPressed: () => _openExternally(),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: Text(tr('Open separately')),
                    ),
                  ],
                ),
            ],
          ),
        ),
        Divider(height: 1, color: context.palette.hairline),
        Expanded(
          child: ColoredBox(
            color: context.palette.well,
            child: switch (_tab) {
              _PreviewTab.original => _buildOriginalPreview(),
              _PreviewTab.transcript => _buildTranscriptView(),
              _PreviewTab.history => _buildHistoryView(),
            },
          ),
        ),
      ],
    );
  }

  Widget _tabButton(_PreviewTab target, String label) {
    final active = _tab == target;
    return TextButton(
      style: TextButton.styleFrom(
        minimumSize: Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        backgroundColor: active ? context.palette.paper : Colors.transparent,
        foregroundColor: active
            ? context.palette.ink
            : context.palette.secondaryInk,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(2),
          side: BorderSide(
            color: active ? context.palette.hairline : Colors.transparent,
          ),
        ),
      ),
      onPressed: () {
        setState(() => _tab = target);
        if (target == _PreviewTab.transcript) {
          _loadTranscriptIfNeeded();
        }
      },
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildOriginalPreview() {
    if (_loadingPreview) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_doc.isStructuredInvoice) {
      if (_doc.kind.contains('xml') && _doc.raw.trim().isNotEmpty) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(_doc.raw),
        );
      }
      if (_doc.kind.contains('ofd') && _doc.raw.trim().isNotEmpty) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  'OFD layout preview is unavailable here. The text below was extracted from the original. Click “Open separately” to check the file.',
                ),
                style: context.deskMeta,
              ),
              const SizedBox(height: 12),
              SelectableText(_doc.raw),
            ],
          ),
        );
      }
      return Center(
        child: Text(
          tr('Original saved. Click “Open separately” to view it.'),
          style: context.deskMeta,
        ),
      );
    }
    if (_previewError.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _previewError,
                style: TextStyle(color: context.palette.errorInk),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: _loadPreview,
                child: Text(tr('Retry loading original')),
              ),
            ],
          ),
        ),
      );
    }
    if (_previewBytes == null) {
      return Center(
        child: Text(
          tr('No original available for preview'),
          style: context.deskMeta,
        ),
      );
    }
    return InteractiveViewer(
      transformationController: _zoomController,
      minScale: 0.5,
      maxScale: 6.0,
      boundaryMargin: const EdgeInsets.all(48),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.palette.paper,
              border: Border.all(color: context.palette.hairline),
            ),
            child: Image.memory(
              _previewBytes!,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  tr(
                    'Cannot render this original. Click “Open separately” in the upper right.',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTranscriptView() {
    if (_doc.raw.trim().isEmpty) {
      return Center(
        child: Text(tr('No recognized text'), style: context.deskMeta),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (_loadingTranscript)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              tr('Organizing e-invoice details…'),
              style: context.deskMeta,
            ),
          ),
        if (_transcript != null) _buildStructuredInvoiceSheet(_transcript!),
        Container(
          color: context.palette.paper,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Recognized text by line'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
              SizedBox(height: 10),
              SelectableText(
                _doc.raw,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.55,
                  color: context.palette.ink,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStructuredInvoiceSheet(Map<String, dynamic> inv) {
    final buyer = inv['buyer'] as Map<String, dynamic>? ?? const {};
    final seller = inv['seller'] as Map<String, dynamic>? ?? const {};
    final items = (inv['items'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.palette.paper,
        border: Border.all(color: context.palette.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            inv['title']?.toString() ?? tr('Electronic invoice'),
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 24,
            runSpacing: 6,
            children: [
              Text(
                tr('Invoice number: {0}', [inv['number'] ?? '—']),
                style: context.deskMeta,
              ),
              Text(
                tr('Invoice date: {0}', [inv['date'] ?? '—']),
                style: context.deskMeta,
              ),
              Text(
                tr('Total including tax: {0}', [inv['total'] ?? '—']),
                style: context.deskMeta,
              ),
              Text(
                tr('Total tax: {0}', [inv['tax'] ?? '—']),
                style: context.deskMeta,
              ),
            ],
          ),
          SizedBox(height: 10),
          Text(
            tr('Buyer: {0} ({1})', [
              buyer['name'] ?? '—',
              buyer['tax_id'] ?? '—',
            ]),
            style: context.deskMeta,
          ),
          Text(
            tr('Seller: {0} ({1})', [
              seller['name'] ?? '—',
              seller['tax_id'] ?? '—',
            ]),
            style: context.deskMeta,
          ),
          if (items.isNotEmpty) ...[
            SizedBox(height: 10),
            Divider(height: 1, color: context.palette.hairline),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item['item']?.toString() ?? '—',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    Text(
                      tr('Amount {0}  Tax rate {1}  Tax {2}', [
                        item['net'] ?? '—',
                        item['rate'] ?? '—',
                        item['tax'] ?? '—',
                      ]),
                      style: context.deskMeta,
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildHistoryView() {
    if (_doc.history.isEmpty) {
      return Center(
        child: Text(tr('No activity yet'), style: context.deskMeta),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: _doc.history.length,
      separatorBuilder: (_, _) =>
          Divider(height: 1, color: context.palette.hairline),
      itemBuilder: (_, index) {
        final item = _doc.history[index];
        final actorParts = [
          if (item.actorEmail.isNotEmpty) item.actorEmail,
          if (item.actorDevice.isNotEmpty) item.actorDevice,
        ];
        return Container(
          color: context.palette.paper,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(formatTimestamp(item.stamp), style: context.deskMeta),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(serviceLabel(item.action)),
                    if (actorParts.isNotEmpty)
                      Text(actorParts.join(' · '), style: context.deskMeta),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRightForm(bool locked) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            key: const Key('review-field-list'),
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
            child: ListBody(
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      tr('Check fields'),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (!_doc.isApproved && _doc.raw.trim().isNotEmpty)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.aiStatus.enabled)
                            TextButton(
                              key: const Key('review-ai-fill'),
                              onPressed: (_aiFilling || _saving)
                                  ? null
                                  : _fillWithAi,
                              child: Text(
                                _aiFilling ? tr('Filling…') : tr('AI fill'),
                              ),
                            ),
                          TextButton.icon(
                            onPressed: (_suggesting || _saving)
                                ? null
                                : _suggestWithAi,
                            icon: const Icon(
                              Icons.auto_awesome_outlined,
                              size: 16,
                            ),
                            label: Text(
                              _suggesting
                                  ? tr('Suggesting…')
                                  : tr('Suggest category'),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                if (widget.aiStatus.enabled &&
                    _doc.status == 'review' &&
                    _doc.raw.trim().isNotEmpty &&
                    _doc.pages > 0 &&
                    _doc.pages <= 5 &&
                    const {
                      'image/png',
                      'image/jpeg',
                      'image/webp',
                      'application/pdf',
                    }.contains(_doc.kind))
                  if (widget.aiStatus.vision case final vision?)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('review-ai-vision'),
                        onPressed: locked || _stale || _checkingVision
                            ? null
                            : () => _checkVision(vision),
                        icon: const Icon(Icons.compare_outlined, size: 16),
                        label: Text(
                          _checkingVision
                              ? tr('Checking image…')
                              : tr('Check image'),
                        ),
                      ),
                    ),
                if (_comparisons.isNotEmpty || _visionError != null)
                  _visionResults(),
                const SizedBox(height: 12),
                // Carbon-style prominent money inputs
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: _buildMoneyField(
                        keyName: 'total',
                        label: _moneyPrefix() == '¥ '
                            ? tr('Total incl. tax (CNY)')
                            : tr('Total incl. tax (original currency)'),
                        locked: locked,
                        fontSize: 32,
                        hint: '0.00',
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      flex: 2,
                      child: _buildMoneyField(
                        keyName: 'tax',
                        label: _moneyPrefix() == '¥ '
                            ? tr('Tax (CNY)')
                            : tr('Tax (original currency)'),
                        locked: locked,
                        fontSize: 26,
                        hint: tr('Optional'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _fieldRow([
                  _buildTextField(
                    keyName: 'currency',
                    label: tr('Currency'),
                    hint: tr('e.g. USD, leave blank if unknown'),
                    locked: locked,
                  ),
                  _buildDocumentType(locked),
                ]),
                const SizedBox(height: 14),
                _fieldRow([
                  for (final entry in desktopOptionalAmounts.entries)
                    _buildMoneyField(
                      keyName: entry.key,
                      label: tr(entry.value),
                      locked: locked,
                      fontSize: 15,
                      hint: tr('Optional'),
                    ),
                ]),
                for (final side in ['supplier', 'buyer']) ...[
                  const SizedBox(height: 14),
                  _fieldRow([
                    for (final key in [side, '${side}_tax_id'])
                      _buildTextField(
                        keyName: key,
                        label: tr(desktopPartyFields[key]!),
                        hint: key == 'supplier'
                            ? tr('Enter the issuer or supplier name')
                            : tr('Optional'),
                        locked: locked,
                      ),
                  ]),
                ],
                const SizedBox(height: 14),
                _buildTextField(
                  keyName: 'date',
                  label: tr('Document date'),
                  hint: 'YYYY-MM-DD',
                  locked: locked,
                  suffix: locked
                      ? null
                      : IconButton(
                          tooltip: tr('Select date'),
                          onPressed: _pickDate,
                          icon: const Icon(
                            Icons.calendar_today_outlined,
                            size: 17,
                          ),
                        ),
                ),
                const SizedBox(height: 14),
                _buildCategoryField(locked),
                const SizedBox(height: 14),
                _buildTextField(
                  keyName: 'number',
                  label: tr('Document / invoice number'),
                  hint: tr('Optional'),
                  locked: locked,
                ),
                const SizedBox(height: 14),
                _buildTextField(
                  keyName: 'item',
                  label: tr('Goods or services'),
                  hint: tr('Optional'),
                  locked: locked,
                ),
                if (_aiAnalysis case final result?)
                  _buildAiAnalysis(result, locked),
                ClientReviewSection(
                  showSection: _showClassification,
                  showConfirmation: _needsClientConfirmation,
                  ownershipDetails: _buildExpenseFields(locked),
                  locked: locked,
                  classification: _doc.classification,
                  fields: _doc.fields,
                  clientId: _clientId,
                  direction: _effectiveDirection,
                  invoiceKind: _invoiceKind,
                  tags: _tags,
                  confirmClient: _confirmClient,
                  rememberRule: _rememberRule,
                  ruleKeyword: _ruleKeyword,
                  catalog: _pickerCatalog,
                  catalogPresence: _catalogPresence,
                  allowRememberRule: true,
                  onClientId: _expenseKind == 'pending'
                      ? null
                      : (value) => setState(() => _setClient(value)),
                  onDirection: _isPersonalExpense
                      ? null
                      : (value) => setState(() {
                          _direction = value;
                          _directionEdited = true;
                        }),
                  onConfirm: (value) => setState(() => _confirmClient = value),
                  onRemember: (value) => setState(() => _rememberRule = value),
                  onEdited: () => setState(() {}),
                  refreshingCatalog: _refreshingCatalog,
                  onRefreshCatalog: locked ? null : _refreshCatalog,
                ),
                if (_doc.periods.isNotEmpty) ...[
                  SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: context.palette.well,
                      border: Border.all(color: context.palette.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('Billing period allocation'),
                          style: TextStyle(
                            fontSize: 12,
                            color: context.palette.secondaryInk,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            for (final entry in _doc.periods.entries)
                              Text(
                                '${entry.key}  ${_periodAmount(entry.value)}',
                                style: context.deskMeta.copyWith(
                                  color: context.palette.ink,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                if (_doc.isApproved) ...[
                  const SizedBox(height: 16),
                  Text(
                    [
                      tr('Reviewed at: {0}', [formatTimestamp(_doc.approved)]),
                      if (_doc.approvedBy.isNotEmpty)
                        tr('Reviewed by: {0}', [_doc.approvedBy]),
                    ].join('  ·  '),
                    style: context.deskMeta,
                  ),
                ],
                if (_visibleIssues().isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    key: const Key('review-issues'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: context.palette.errorSurface,
                      border: Border.all(color: context.palette.errorInk),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final issue in _visibleIssues())
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              serviceLabel(issue),
                              style: TextStyle(
                                color: context.palette.errorInk,
                                fontSize: 13,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_formMessage?.call() case final message? when message.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _stale
                    ? context.palette.warningSurface
                    : context.palette.errorSurface,
                border: Border.all(
                  color: _stale
                      ? context.palette.orange
                      : context.palette.errorInk,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    message,
                    style: TextStyle(
                      fontSize: 13,
                      color: _stale
                          ? context.palette.ink
                          : context.palette.errorInk,
                    ),
                  ),
                  if (_stale)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: TextButton(
                        onPressed: _saving ? null : _reloadLatest,
                        child: Text(tr('Load latest version')),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (_doc.isApproved)
          Container(
            key: Key('odoo-detail-bar'),
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 14),
            decoration: BoxDecoration(
              color: context.palette.paper,
              border: Border(top: BorderSide(color: context.palette.hairline)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _odooHeadline(),
                        key: const Key('odoo-detail-status'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: _odoo != null && _odoo!.needsAttention
                              ? context.palette.errorInk
                              : context.palette.ink,
                        ),
                      ),
                      if (_odoo != null &&
                          _odoo!.detail.isNotEmpty &&
                          _odoo!.detail != _odoo!.headline)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            _odoo!.detail,
                            style: context.deskMeta,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
                if (_odoo == null || _odoo!.retry) ...[
                  const SizedBox(width: 12),
                  AbsorbPointer(
                    absorbing: _odooSending,
                    child: OutlinedButton(
                      key: const Key('odoo-detail-send'),
                      style: OutlinedButton.styleFrom(
                        shape: controlShape,
                        minimumSize: Size(120, 42),
                        side: BorderSide(color: context.palette.hairline),
                        foregroundColor: context.palette.ink,
                      ),
                      onPressed: (_odooSending || !_odooLoaded)
                          ? null
                          : _sendOdoo,
                      child: Text(
                        _odooSending ? tr('Sending…') : tr('Send to Odoo'),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          )
        else
          Container(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 14),
            decoration: BoxDecoration(
              color: context.palette.paper,
              border: Border(top: BorderSide(color: context.palette.hairline)),
            ),
            child: Row(
              children: [
                OutlinedButton(
                  key: const Key('review-save-draft-button'),
                  style: OutlinedButton.styleFrom(
                    shape: controlShape,
                    minimumSize: Size(110, 46),
                    side: BorderSide(color: context.palette.hairline),
                    foregroundColor: context.palette.ink,
                  ),
                  onPressed: (_saving || _stale)
                      ? null
                      : () => _save(approve: false),
                  child: Text(tr('Save draft')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('review-approve-button'),
                    onPressed: (_saving || _stale)
                        ? null
                        : () => _save(approve: true),
                    icon: const Icon(Icons.check, size: 18),
                    label: Text(
                      _saving ? tr('Submitting…') : tr('Confirm review'),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildExpenseFields(bool locked) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: 8),
        Text(tr('Expense assignment'), style: context.deskMeta),
        DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const Key('review-expense-kind'),
            value: _expenseKind,
            isExpanded: true,
            items: [
              for (final entry in expenseKindLabels.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            onChanged: locked
                ? null
                : (value) => setState(() {
                    _expenseKind = value ?? '';
                    _ownershipEdited = true;
                    if (_expenseKind == 'pending') {
                      _setClient(_originalClientId);
                    }
                  }),
          ),
        ),
        if (expenseRequiresAdvance(_expenseKind))
          TextField(
            key: const Key('review-advanced-by'),
            controller: _advancedBy,
            readOnly: locked,
            maxLength: 80,
            decoration: InputDecoration(
              isDense: true,
              labelText: tr('Name of person who paid'),
            ),
          ),
        if (_expenseKind == 'pending')
          Text(tr('Drafts only.'), style: context.deskMeta),
      ],
    );
  }

  Widget _buildAiAnalysis(AiFillResult result, bool locked) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (result.anomalies.isNotEmpty) ...[
          SizedBox(height: 12),
          Text(tr('Invoice anomalies'), style: context.deskMeta),
          for (final item in result.anomalies)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.warning_amber, color: context.palette.orange),
              title: Text(item['message'] ?? ''),
              subtitle: Text(item['evidence'] ?? ''),
            ),
        ],
        if (result.companySuggestions.isNotEmpty) ...[
          SizedBox(height: 12),
          Text(tr('Suggested companies'), style: context.deskMeta),
          for (final item in result.companySuggestions)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(item['name'] ?? ''),
              subtitle: Text(item['evidence'] ?? ''),
              trailing: TextButton(
                key: Key("review-ai-company-${item['client_id']}"),
                onPressed:
                    locked ||
                        _expenseKind == 'pending' ||
                        !_catalog.any(
                          (company) =>
                              company.active &&
                              '${company.id}' == item['client_id'],
                        )
                    ? null
                    : () => setState(() => _setClient(item['client_id']!)),
                child: Text(
                  item['client_id'] == _clientId
                      ? tr('Selected')
                      : tr('Select'),
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _fieldRow(List<Widget> fields) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 12,
    children: [for (final field in fields) Expanded(child: field)],
  );

  Widget _buildDocumentType(bool locked) {
    final options = documentTypeLabels;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Document type'), style: context.deskMeta),
        const SizedBox(height: 4),
        DropdownButton<String>(
          key: const Key('review-field-document_type'),
          value: _documentType,
          isExpanded: true,
          items: [
            DropdownMenuItem(value: '', child: Text(tr('To confirm'))),
            for (final entry in options.entries)
              DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            if (_documentType.isNotEmpty && !options.containsKey(_documentType))
              DropdownMenuItem(
                value: _documentType,
                child: Text(_documentType),
              ),
          ],
          onChanged: locked
              ? null
              : (value) => setState(() => _documentType = value ?? ''),
        ),
      ],
    );
  }

  Widget _buildMoneyField({
    required String keyName,
    required String label,
    required bool locked,
    required double fontSize,
    required String hint,
  }) {
    final err = _fieldErrors[keyName];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel(keyName, label),
        const SizedBox(height: 4),
        TextField(
          key: Key('review-field-$keyName'),
          controller: _controllers[keyName],
          readOnly: locked,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: context.deskFigure.copyWith(fontSize: fontSize),
          onChanged: (_) => setState(() {
            _fieldErrors.remove(keyName);
            _aiMarks.remove(keyName);
          }),
          decoration: InputDecoration(
            prefixText: _moneyPrefix(),
            prefixStyle: context.deskFigure.copyWith(
              fontSize: fontSize * 0.65,
              color: context.palette.secondaryInk,
            ),
            hintText: locked ? '—' : hint,
            hintStyle: context.deskMeta,
            filled: true,
            fillColor: context.palette.well,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            border: UnderlineInputBorder(
              borderSide: BorderSide(color: context.palette.hairline),
            ),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(
                color: err != null
                    ? context.palette.errorInk
                    : context.palette.hairline,
                width: err != null ? 2 : 1,
              ),
            ),
            focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(
                color: err != null
                    ? context.palette.errorInk
                    : context.palette.ink,
                width: 2.5,
              ),
            ),
          ),
        ),
        ..._aiEvidence(keyName),
        if (err != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              tr(err),
              style: TextStyle(color: context.palette.errorInk, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _buildTextField({
    required String keyName,
    required String label,
    required String hint,
    required bool locked,
    Widget? suffix,
  }) {
    final err = _fieldErrors[keyName];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel(keyName, label),
        const SizedBox(height: 4),
        TextField(
          key: Key('review-field-$keyName'),
          controller: _controllers[keyName],
          readOnly: locked,
          style: TextStyle(
            fontSize: 15,
            color: context.palette.ink,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
          onChanged: (_) => setState(() {
            _fieldErrors.remove(keyName);
            _aiMarks.remove(keyName);
            if (desktopPartyFields.containsKey(keyName)) _inferDirection();
          }),
          decoration: InputDecoration(
            hintText: locked ? '—' : hint,
            hintStyle: context.deskMeta,
            suffixIcon: suffix,
            filled: true,
            fillColor: context.palette.well,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 11,
            ),
            border: UnderlineInputBorder(
              borderSide: BorderSide(color: context.palette.hairline),
            ),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(
                color: err != null
                    ? context.palette.errorInk
                    : context.palette.hairline,
                width: err != null ? 2 : 1,
              ),
            ),
            focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(
                color: err != null
                    ? context.palette.errorInk
                    : context.palette.ink,
                width: 2.5,
              ),
            ),
          ),
        ),
        ..._aiEvidence(keyName),
        if (err != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              tr(err),
              style: TextStyle(color: context.palette.errorInk, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _buildCategoryField(bool locked) {
    final err = _fieldErrors['category'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel('category', tr('Expense category')),
        SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: context.palette.well,
            border: Border(
              bottom: BorderSide(
                color: err != null
                    ? context.palette.errorInk
                    : context.palette.hairline,
                width: err != null ? 2 : 1,
              ),
            ),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: Key('review-field-category'),
              value: _category,
              isExpanded: true,
              dropdownColor: context.palette.paper,
              hint: Text(
                locked ? '—' : tr('Choose an expense category'),
                style: context.deskMeta,
              ),
              items: categories
                  .map(
                    (c) => DropdownMenuItem(
                      value: c,
                      child: Text(categoryLabel(c)),
                    ),
                  )
                  .toList(),
              onChanged: locked
                  ? null
                  : (value) => setState(() {
                      _category = value;
                      _categoryManual = value != null && value.isNotEmpty;
                      _categoryBasis = _categoryManual
                          ? 'Manually selected expense category retained'
                          : _doc.categoryBasis;
                      _fieldErrors.remove('category');
                      _aiMarks.remove('category');
                    }),
            ),
          ),
        ),
        ..._aiEvidence('category'),
        if (err != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              tr(err),
              style: TextStyle(color: context.palette.errorInk, fontSize: 12),
            ),
          ),
        if (_categoryBasis.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              classificationReasonLabel(tr(_categoryBasis)),
              key: Key('review-category-basis'),
              style: context.deskMeta,
            ),
          ),
      ],
    );
  }
}
