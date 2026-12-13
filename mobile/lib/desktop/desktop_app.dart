import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import '../l10n.dart';

import '../bill.dart';
import '../client_ledger.dart';
import '../desk_style.dart';
import 'backend_manager.dart';
import 'desktop_admin_panels.dart';
import 'desktop_api.dart';
import 'desktop_auth.dart';
import 'desktop_batch.dart';
import 'desktop_clients_panel.dart';
import 'desktop_dashboard.dart';
import 'desktop_models.dart';
import 'desktop_monthly_export.dart';
import 'desktop_platform.dart';
import 'desktop_preferences.dart';
import 'desktop_review_dialog.dart';
import 'desktop_settings.dart';
import 'desktop_sources.dart';
import 'desktop_shell.dart';
import 'desktop_updater.dart';

typedef DesktopFilesPicker = Future<List<XFile>> Function();
typedef DesktopSaveLocationPicker =
    Future<String?> Function(String suggestedName);

/// Top-level Flutter Desktop application using the shared Kerf Ledger visual system.
class DesktopWorkbenchApp extends StatelessWidget {
  final DesktopBackendManager? backend;
  final DesktopApiClient? api;
  final DesktopUpdater? updater;
  final DesktopFilesPicker? filesPicker;
  final DesktopSaveLocationPicker? saveLocationPicker;

  const DesktopWorkbenchApp({
    super.key,
    this.backend,
    this.api,
    this.updater,
    this.filesPicker,
    this.saveLocationPicker,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        appLocale,
        desktopThemeMode,
        desktopAppearance,
      ]),
      builder: (context, _) => MaterialApp(
        title: tr('Billdesk · Desktop'),
        debugShowCheckedModeBanner: false,
        locale: appLocale.value,
        supportedLocales: const [chinese, english],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: deskTheme(appearance: desktopAppearance.value),
        darkTheme: deskTheme(dark: true, appearance: desktopAppearance.value),
        themeMode: desktopThemeMode.value,
        themeAnimationDuration: Duration.zero,
        home: DesktopWorkbenchHome(
          backend: backend,
          api: api,
          updater: updater,
          filesPicker: filesPicker,
          saveLocationPicker: saveLocationPicker,
        ),
      ),
    );
  }
}

enum _DesktopSection {
  overview,
  inbox,
  sources,
  aliyun,
  mail,
  intake,
  ledger,
  clients,
  members,
}

class DesktopWorkbenchHome extends StatefulWidget {
  final DesktopBackendManager? backend;
  final DesktopApiClient? api;
  final DesktopUpdater? updater;
  final DesktopFilesPicker? filesPicker;
  final DesktopSaveLocationPicker? saveLocationPicker;

  const DesktopWorkbenchHome({
    super.key,
    this.backend,
    this.api,
    this.updater,
    this.filesPicker,
    this.saveLocationPicker,
  });

  @override
  State<DesktopWorkbenchHome> createState() => _DesktopWorkbenchHomeState();
}

class _DesktopWorkbenchHomeState extends State<DesktopWorkbenchHome>
    with WidgetsBindingObserver {
  late final DesktopBackendManager _backend;
  late final DesktopApiClient _api;
  late final DesktopUpdater _updater;
  late final bool _ownsBackend;

  bool _booting = true;
  String _bootStatus = tr('Opening ledger…');
  String _bootError = '';
  String _authNotice = '';
  AuthStatus? _auth;

  _DesktopSection _section = _DesktopSection.overview;
  String _overviewMonth = '';
  List<DesktopDoc> _docs = [];
  String _sourceFilter = '';
  String _filterClientId = '';
  String _filterDirection = '';
  String _filterCategory = '';
  final TextEditingController _filterKind = TextEditingController();
  final TextEditingController _filterTag = TextEditingController();
  int? _uploadClientId;
  String _uploadClientName = '';
  final TextEditingController _searchController = TextEditingController();
  bool _importing = false;
  bool _exporting = false;
  bool _loadingSamples = false;
  String _listError = '';
  final Map<int, OdooVendorBillResult> _odooByDoc = {};
  final Set<int> _odooSending = {};
  final Map<int, int> _odooTickets = {};
  bool _odooStatusReady = false;
  List<_FileOutcome> _fileOutcomes = const [];
  ReviewQueueData? _queue;
  String _queueKind = '';
  String? _docsSignature;
  int _queueTicket = 0;
  Timer? _pollTimer;
  int _workspaceGeneration = 0;
  StreamSubscription<ProcessSignal>? _sigtermSub;
  StreamSubscription<ProcessSignal>? _sigintSub;
  bool _shuttingDown = false;
  static const _menu = MethodChannel('billdesk/desktop-menu');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleSettingsShortcut);
    if (Platform.isMacOS) {
      _menu.setMethodCallHandler((call) async {
        if (call.method == 'settings') unawaited(_openSettings());
      });
    }
    _ownsBackend = widget.backend == null;
    _backend = widget.backend ?? DesktopBackendManager();
    _api =
        widget.api ??
        DesktopApiClient(
          baseUri: _backend.targetOrigin,
          onUnauthorized: _handleUnauthorized,
        );
    _updater = widget.updater ?? DesktopUpdater.fromEnvironment();
    if (_ownsBackend && !Platform.isWindows) {
      _sigtermSub = ProcessSignal.sigterm.watch().listen(
        (_) => unawaited(_shutdownAndExit()),
      );
      _sigintSub = ProcessSignal.sigint.watch().listen(
        (_) => unawaited(_shutdownAndExit()),
      );
    }
    _bootstrap();
  }

  Future<void> _shutdownAndExit() async {
    if (_shuttingDown) return;
    _shuttingDown = true;
    _pollTimer?.cancel();
    if (_ownsBackend) {
      await _backend.shutdown();
    }
    exit(0);
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    unawaited(_sigtermSub?.cancel());
    unawaited(_sigintSub?.cancel());
    _searchController.dispose();
    _filterKind.dispose();
    _filterTag.dispose();
    if (Platform.isMacOS) _menu.setMethodCallHandler(null);
    HardwareKeyboard.instance.removeHandler(_handleSettingsShortcut);
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsBackend) {
      unawaited(_backend.dispose());
    }
    super.dispose();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    _pollTimer?.cancel();
    if (_ownsBackend) {
      await _backend.shutdown();
    }
    return AppExitResponse.exit;
  }

  void _clearOdoo() {
    _odooByDoc.clear();
    _odooSending.clear();
    _odooTickets.clear();
    _odooStatusReady = false;
  }

  void _resetWorkspaceNavigation() {
    _section = _DesktopSection.overview;
    _overviewMonth = '';
    _clearViewFilters();
    _uploadClientId = null;
    _uploadClientName = '';
    _queue = null;
    _queueKind = '';
    _docsSignature = null;
    _queueTicket++;
  }

  void _abandonWorkspaceSurfaces() {
    _pollTimer?.cancel();
    if (!mounted) return;
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    if (navigator == null) return;
    navigator.popUntil((route) => route.isFirst);
  }

  DocFilter _currentFilter() => DocFilter(
    clientId: _filterClientId,
    invoiceKind: _filterKind.text.trim(),
    direction: _filterDirection,
    category: _filterCategory,
    tag: _filterTag.text.trim(),
  );

  void _handleUnauthorized(String reason) {
    if (!mounted) return;
    _workspaceGeneration++;
    _abandonWorkspaceSurfaces();
    leaveAccountAppearance();
    setState(() {
      _auth = AuthStatus(
        initialized: _auth?.initialized ?? true,
        authenticated: false,
      );
      _docs = [];
      _clearOdoo();
      _resetWorkspaceNavigation();
      _fileOutcomes = const [];
      _authNotice = reason;
    });
  }

  Future<void> _maybeRunAutoUpdate() async {
    if (Platform.environment['BILLDESK_UPDATE_AUTO_APPLY']?.trim() != '1') {
      return;
    }
    final resultFile =
        Platform.environment['BILLDESK_UPDATE_RESULT_FILE']?.trim() ?? '';

    void recordRejection(String message) {
      if (resultFile.isEmpty) return;
      try {
        File(resultFile).writeAsStringSync(
          jsonEncode({'status': 'rejected', 'detail': message}),
          flush: true,
        );
      } catch (_) {}
    }

    try {
      final release = await _updater.checkForUpdate();
      if (release == null) {
        recordRejection('no_newer_release');
        if (_ownsBackend) await _backend.shutdown();
        exit(0);
      }
      await _updater.performSafeMacOsUpdate(
        release: release,
        backend: _backend,
        beforeExit: () async {
          _pollTimer?.cancel();
          if (_ownsBackend) await _backend.shutdown();
        },
        resultFilePath: resultFile.isEmpty ? null : resultFile,
      );
    } catch (err) {
      recordRejection(err.toString());
      if (_ownsBackend) await _backend.shutdown();
      exit(2);
    }
  }

  Future<void> _bootstrap() async {
    final gen = ++_workspaceGeneration;
    _pollTimer?.cancel();
    setState(() {
      _booting = true;
      _bootError = '';
      _bootStatus = tr('Opening ledger…');
      _docs = [];
      _clearOdoo();
      _resetWorkspaceNavigation();
      _fileOutcomes = const [];
    });
    try {
      await _backend.ensureRunning(
        onProgress: (msg) {
          if (mounted && gen == _workspaceGeneration) {
            setState(() => _bootStatus = msg);
          }
        },
      );
      if (!mounted || gen != _workspaceGeneration) return;
      await _api.setBaseUri(_backend.targetOrigin);
      if (!mounted || gen != _workspaceGeneration) return;
      await _maybeRunAutoUpdate();
      if (!mounted || gen != _workspaceGeneration) return;
      final status = await _api.authStatus();
      if (!mounted || gen != _workspaceGeneration) return;
      await _loadAppearance(status);
      if (!mounted || gen != _workspaceGeneration) return;
      setState(() {
        _auth = status;
        _booting = false;
      });
      if (status.authenticated) {
        await _enterWorkspace(gen);
      }
    } on DesktopStaleWorkspaceException {
      return;
    } catch (err) {
      if (!mounted || gen != _workspaceGeneration) return;
      setState(() {
        _booting = false;
        _bootError = err.toString();
      });
    }
  }

  Future<void> _switchWorkspace(Uri nextOrigin) async {
    final gen = ++_workspaceGeneration;
    _abandonWorkspaceSurfaces();
    leaveAccountAppearance();
    setState(() {
      _booting = true;
      _bootStatus = tr('Connecting to ledger…');
      _authNotice = '';
      _docs = [];
      _clearOdoo();
      _resetWorkspaceNavigation();
      _fileOutcomes = const [];
      _auth = null;
    });
    try {
      await _backend.switchOrigin(nextOrigin);
    } catch (err) {
      if (mounted && gen == _workspaceGeneration) {
        setState(() {
          _booting = false;
          _bootError = err.toString();
        });
      }
      return;
    }
    if (mounted && gen == _workspaceGeneration) await _bootstrap();
  }

  Future<void> _loadAppearance(AuthStatus auth) async {
    final user = auth.user;
    if (!auth.authenticated || user == null) {
      leaveAccountAppearance();
      return;
    }
    final account = user.appearanceId.isEmpty
        ? '${user.id}:${user.email}'
        : user.appearanceId;
    await restoreAccountAppearance(
      '${_api.baseUri.origin}/$account',
      modernDefault: user.modernDefault,
    );
  }

  Future<void> _enterWorkspace(int gen) async {
    await _refreshDocs(generation: gen);
    if (!mounted || gen != _workspaceGeneration) return;
    _schedulePolling();
  }

  void _schedulePolling() {
    _pollTimer?.cancel();
    final gen = _workspaceGeneration;
    final hasProcessing = _docs.any((d) => d.isProcessing);
    _pollTimer = Timer.periodic(Duration(seconds: hasProcessing ? 2 : 8), (_) {
      if (mounted &&
          gen == _workspaceGeneration &&
          (_auth?.authenticated ?? false)) {
        unawaited(_refreshDocs(silent: true, generation: gen));
      }
    });
  }

  Future<void> _refreshDocs({
    bool silent = false,
    int? generation,
    bool forceQueue = false,
  }) async {
    final gen = generation ?? _workspaceGeneration;
    try {
      final rows = await _api.listDocs();
      if (!mounted || gen != _workspaceGeneration) return;
      final hadProcessing = _docs.any((d) => d.isProcessing);
      final nowProcessing = rows.any((d) => d.isProcessing);
      final signature = [
        for (final d in rows) '${d.id}:${d.revision}:${d.status}',
      ].join(',');
      final docsChanged = signature != _docsSignature;
      _docsSignature = signature;
      setState(() {
        _docs = rows;
        _listError = '';
        if (_sourceFilter.isNotEmpty &&
            !rows.any((d) => d.origin == _sourceFilter)) {
          _sourceFilter = '';
        }
      });
      if (hadProcessing != nowProcessing) {
        _schedulePolling();
      }
      if (docsChanged || forceQueue) await _refreshQueue(gen);
      await _refreshOdooStatus(gen, rows);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (!silent && mounted && gen == _workspaceGeneration) {
        setState(() => _listError = err.message);
      }
    }
  }

  /// Loads the exception queue. Older servers without the route show no chips.
  Future<void> _refreshQueue(int gen) async {
    final ticket = ++_queueTicket;
    ReviewQueueData? data;
    try {
      data = await _api.reviewQueue();
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException {
      data = null;
    }
    if (!mounted || gen != _workspaceGeneration || ticket != _queueTicket) {
      return;
    }
    setState(() {
      _queue = data;
      if (_queueKind.isNotEmpty && (data?.counts[_queueKind] ?? 0) == 0) {
        _queueKind = '';
      }
    });
  }

  void _clearViewFilters() {
    _sourceFilter = '';
    _searchController.clear();
    _filterClientId = '';
    _filterDirection = '';
    _filterCategory = '';
    _filterKind.clear();
    _filterTag.clear();
  }

  void _openEntityFromOverview(String clientId) {
    setState(() {
      _clearViewFilters();
      _filterClientId = clientId.isEmpty
          ? DocFilter.unassignedClient
          : clientId;
      _section = _DesktopSection.ledger;
    });
  }

  void _openSourceFromOverview(String key) {
    final target = switch (key) {
      'mail' => _DesktopSection.mail,
      'drop' => _DesktopSection.intake,
      'aliyun' => _DesktopSection.aliyun,
      _ => _DesktopSection.sources,
    };
    setState(() => _section = target);
  }

  void _enterInbox({String? overviewKind}) {
    final entering = _section != _DesktopSection.inbox;
    setState(() {
      if (overviewKind != null) {
        _clearViewFilters();
        _queueKind = overviewKind;
      }
      _section = _DesktopSection.inbox;
    });
    if (entering) unawaited(_refreshQueue(_workspaceGeneration));
  }

  /// Next queue item of [kind] after [currentId] in the order seen before the
  /// review, wrapping to the top of the refreshed queue.
  int? _nextInQueue(String kind, int currentId, List<int> before) {
    final remaining = [
      for (final item in _queue?.itemsOfKind(kind) ?? const <ReviewQueueItem>[])
        if (item.id != currentId) item.id,
    ];
    if (remaining.isEmpty) return null;
    final at = before.indexOf(currentId);
    if (at >= 0) {
      final later = before.sublist(at + 1).toSet();
      for (final id in remaining) {
        if (later.contains(id)) return id;
      }
    }
    return remaining.first;
  }

  Future<void> _refreshOdooStatus(int gen, List<DesktopDoc> rows) async {
    final ids = [
      for (final row in rows)
        if (row.isApproved) row.id,
    ];
    if (!mounted || gen != _workspaceGeneration) return;
    if (ids.isEmpty) {
      setState(() {
        _odooByDoc.clear();
        _odooStatusReady = true;
      });
      return;
    }
    final tickets = Map<int, int>.from(_odooTickets);
    try {
      final fetched = <OdooVendorBillResult>[];
      for (var start = 0; start < ids.length; start += 200) {
        final end = start + 200 > ids.length ? ids.length : start + 200;
        fetched.addAll(
          await _api.odooVendorBillStatus(ids.sublist(start, end)),
        );
        if (!mounted || gen != _workspaceGeneration) return;
      }
      if (!mounted || gen != _workspaceGeneration) return;
      setState(() {
        for (final result in fetched) {
          if ((_odooTickets[result.docId] ?? 0) !=
              (tickets[result.docId] ?? 0)) {
            continue;
          }
          _odooByDoc[result.docId] = result;
        }
        _odooByDoc.removeWhere((id, _) => !ids.contains(id));
        _odooStatusReady = true;
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException {
      if (mounted && gen == _workspaceGeneration) {
        setState(() => _odooStatusReady = true);
      }
    }
  }

  Future<void> _sendDocToOdoo(int docId) async {
    if (_odooSending.contains(docId)) return;
    final existing = _odooByDoc[docId];
    if (existing != null && !existing.retry) return;
    final doc = _docs.where((item) => item.id == docId).firstOrNull;
    if (doc == null || !doc.isApproved) return;
    final gen = _workspaceGeneration;
    final ticket = (_odooTickets[docId] ?? 0) + 1;
    _odooTickets[docId] = ticket;
    setState(() => _odooSending.add(docId));
    try {
      final results = await _api.sendOdooVendorBill(docId);
      if (!mounted ||
          gen != _workspaceGeneration ||
          _odooTickets[docId] != ticket) {
        return;
      }
      final match = results.where((item) => item.docId == docId).firstOrNull;
      setState(() {
        if (match != null) _odooByDoc[docId] = match;
      });
      _toast(
        match == null
            ? tr('No response from Odoo.')
            : (match.detail.isEmpty ? match.headline : match.detail),
      );
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (mounted &&
          gen == _workspaceGeneration &&
          _odooTickets[docId] == ticket) {
        _toast(err.message);
      }
    } finally {
      if (mounted &&
          gen == _workspaceGeneration &&
          _odooTickets[docId] == ticket) {
        setState(() => _odooSending.remove(docId));
      }
    }
  }

  void _toast(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: action,
          behavior: SnackBarBehavior.floating,
          width: 560,
        ),
      );
  }

  Future<List<XFile>> _defaultPickFiles() => openFiles(
    acceptedTypeGroups: [
      XTypeGroup(
        label: tr('PDF, receipt images, XML and OFD'),
        extensions: ['pdf', 'png', 'jpg', 'jpeg', 'webp', 'xml', 'ofd'],
        mimeTypes: [
          'application/pdf',
          'image/png',
          'image/jpeg',
          'image/webp',
          'application/xml',
          'text/xml',
          'application/ofd',
        ],
        uniformTypeIdentifiers: [
          'com.adobe.pdf',
          'public.png',
          'public.jpeg',
          'org.webmproject.webp',
          'public.xml',
          // OFD has no system UTI. public.data lets the panel offer it;
          // other extensions are marked unsupported after selection.
          'public.data',
        ],
      ),
    ],
  );

  Future<String?> _defaultPickSaveLocation(String suggestedName) async {
    final csv = suggestedName.toLowerCase().endsWith('.csv');
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [
        if (csv)
          const XTypeGroup(
            label: 'CSV (.csv)',
            extensions: ['csv'],
            mimeTypes: ['text/csv'],
          )
        else
          XTypeGroup(
            label: tr('Excel workbook (.xlsx)'),
            extensions: ['xlsx'],
            mimeTypes: [
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ],
          ),
      ],
    );
    return location?.path;
  }

  void _syncUploadClient(List<LedgerClient> clients) {
    if (_uploadClientId == null) return;
    final current = clients
        .where((client) => client.active && client.id == _uploadClientId)
        .firstOrNull;
    if (current != null && current.name == _uploadClientName) return;
    setState(() {
      _uploadClientId = current?.id;
      _uploadClientName = current?.name ?? '';
    });
  }

  Future<void> _pickUploadClient() async {
    final gen = _workspaceGeneration;
    final picked = await pickUploadClientHint(
      context,
      api: _api,
      selectedId: _uploadClientId,
    );
    if (picked == null || !mounted || gen != _workspaceGeneration) return;
    setState(() {
      _uploadClientId = picked.id;
      _uploadClientName = picked.name;
    });
  }

  Future<void> _pickAndUploadFiles() async {
    if (_importing) return;
    final gen = _workspaceGeneration;
    final picker = widget.filesPicker ?? _defaultPickFiles;
    final files = await picker();
    if (files.isEmpty || !mounted || gen != _workspaceGeneration) return;
    await _uploadFiles(files, replace: true);
  }

  Future<void> _retryFailedFiles() async {
    final failed = [
      for (final item in _fileOutcomes)
        if (item.file != null) item.file!,
    ];
    if (failed.isEmpty || _importing) return;
    await _uploadFiles(failed, replace: false);
  }

  Future<void> _uploadFiles(List<XFile> files, {required bool replace}) async {
    if (_importing) return;
    final gen = _workspaceGeneration;
    if (_section == _DesktopSection.sources ||
        _section == _DesktopSection.overview) {
      setState(() => _section = _DesktopSection.inbox);
    }
    setState(() => _importing = true);
    if (_uploadClientId != null) {
      try {
        final clients = await _api.listClients();
        if (!mounted) return;
        if (gen != _workspaceGeneration) {
          setState(() => _importing = false);
          return;
        }
        _syncUploadClient(clients);
      } on DesktopApiException catch (err) {
        if (mounted) {
          setState(() => _importing = false);
          if (gen == _workspaceGeneration) _toast(err.message);
        }
        return;
      }
    }
    var added = 0;
    var skipped = 0;
    var outside = 0;
    var unsupported = 0;
    final outcomes = <_FileOutcome>[];
    for (final file in files) {
      if (!mounted || gen != _workspaceGeneration) break;
      final extension = _fileExtension(file.name);
      const uploadable = {
        '.pdf',
        '.png',
        '.jpg',
        '.jpeg',
        '.webp',
        '.xml',
        '.ofd',
      };
      if (!uploadable.contains(extension)) {
        unsupported++;
        outcomes.add(
          _FileOutcome(
            name: file.name,
            result: 'unsupported',
            detail: tr('Only PDF, images, XML and OFD are supported'),
          ),
        );
        continue;
      }
      try {
        final bytes = await file.readAsBytes();
        if (bytes.length > 20 * 1024 * 1024) {
          outcomes.add(
            _FileOutcome(
              name: file.name,
              result: 'error',
              detail: tr('Maximum file size is 20 MB'),
              file: file,
            ),
          );
          continue;
        }
        final res = await _api.importFile(
          filename: file.name,
          bytes: bytes,
          clientHint: _uploadClientId,
        );
        final duplicate =
            res['duplicate'] == true || res['result'] == 'duplicate';
        final failed = res['result'] == 'error';
        final rejected =
            res['result'] == 'unsupported' || res['unsupported'] == true;
        if (res['result'] == 'out_of_scope') {
          outside++;
          outcomes.add(_FileOutcome(name: file.name, result: 'out_of_scope'));
        } else if (duplicate) {
          skipped++;
          outcomes.add(_FileOutcome(name: file.name, result: 'duplicate'));
        } else if (rejected) {
          unsupported++;
          outcomes.add(
            _FileOutcome(
              name: file.name,
              result: 'unsupported',
              detail: '${res['message'] ?? res['detail'] ?? ''}',
            ),
          );
        } else if (failed) {
          outcomes.add(
            _FileOutcome(
              name: file.name,
              result: 'error',
              detail: '${res['message'] ?? ''}',
              file: file,
            ),
          );
        } else {
          added++;
          outcomes.add(_FileOutcome(name: file.name, result: 'imported'));
        }
      } on DesktopStaleWorkspaceException {
        if (mounted) setState(() => _importing = false);
        return;
      } on DesktopApiException catch (err) {
        outcomes.add(
          _FileOutcome(
            name: file.name,
            result: 'error',
            detail: err.message,
            file: file,
          ),
        );
      } catch (err) {
        outcomes.add(
          _FileOutcome(
            name: file.name,
            result: 'error',
            detail: '$err',
            file: file,
          ),
        );
      }
    }
    if (mounted && gen == _workspaceGeneration) {
      setState(() {
        _importing = false;
        _fileOutcomes = [
          if (!replace)
            for (final old in _fileOutcomes)
              if (!files.any((file) => identical(file, old.file))) old,
          ...outcomes,
        ];
      });
      await _refreshDocs(generation: gen);
      if (!mounted || gen != _workspaceGeneration) return;
      _schedulePolling();
      final failed = outcomes.where((item) => item.result == 'error').length;
      final summary = [
        tr('Imported {0}', [added]),
        if (skipped > 0) tr('Skipped {0} duplicates', [skipped]),
        if (outside > 0) tr('Outside your scope: {0}', [outside]),
        if (unsupported > 0) tr('Unsupported: {0}', [unsupported]),
        if (failed > 0) tr('Failed imports: {0}', [failed]),
      ].join('；');
      _toast(summary);
    } else if (mounted) {
      setState(() => _importing = false);
    }
  }

  Future<void> _loadSamples() async {
    if (_loadingSamples) return;
    final gen = _workspaceGeneration;
    setState(() => _loadingSamples = true);
    try {
      final result = await _api.loadSamples();
      if (!mounted || gen != _workspaceGeneration) return;
      final fresh = result.where((r) => r['duplicate'] != true).length;
      await _refreshDocs(generation: gen);
      if (!mounted || gen != _workspaceGeneration) return;
      _schedulePolling();
      _toast(tr('Loaded {0} new samples.', [fresh]));
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (mounted && gen == _workspaceGeneration) _toast(err.message);
    } finally {
      if (mounted) setState(() => _loadingSamples = false);
    }
  }

  Future<void> _openBatch(List<DesktopDoc> docs) async {
    final gen = _workspaceGeneration;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DesktopBatchDialog(api: _api, docs: docs),
    );
    if (mounted && gen == _workspaceGeneration) {
      await _refreshDocs(generation: gen, forceQueue: true);
    }
  }

  Future<void> _openReviewById(int id) async {
    final gen = _workspaceGeneration;
    final kind = _section == _DesktopSection.inbox ? _queueKind : '';
    final queueOrder = kind.isEmpty
        ? const <int>[]
        : [
            for (final item
                in _queue?.itemsOfKind(kind) ?? const <ReviewQueueItem>[])
              item.id,
          ];
    try {
      final aiStatus = _api.aiStatus().then<AiStatus>(
        (status) => status,
        onError: (_) => AiStatus.off,
      );
      final detail = await _api.docDetail(id);
      final ai = await aiStatus;
      if (!mounted || gen != _workspaceGeneration) return;
      final outcome = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => DesktopReviewDialog(
          api: _api,
          initialDoc: detail,
          aiStatus: ai,
          initialOdoo: detail.isApproved ? _odooByDoc[id] : null,
          isWorkspaceCurrent: () => mounted && gen == _workspaceGeneration,
        ),
      );
      if (!mounted || gen != _workspaceGeneration) return;
      final saved = outcome == 'approved' || outcome == 'draft';
      final links = outcome == 'links' || outcome == 'linksConflict';
      await _refreshDocs(
        generation: gen,
        forceQueue: links || (kind.isNotEmpty && saved),
      );
      if (!mounted || gen != _workspaceGeneration) return;
      if (links) {
        _toast(
          outcome == 'linksConflict'
              ? tr('Document changed. Please review it again.')
              : tr('Document links updated.'),
        );
        if (_docs.any((doc) => doc.id == id)) await _openReviewById(id);
        return;
      }
      if (kind.isNotEmpty && saved) {
        final next = _nextInQueue(kind, id, queueOrder);
        if (next == null) {
          setState(() => _queueKind = '');
          _toast(tr('All issues of this type resolved'));
          return;
        }
        await _openReviewById(next);
        return;
      }
      if (outcome == 'approved') {
        _toast(
          tr('Approved. You can export the invoice from the reviewed ledger.'),
        );
      } else if (outcome == 'draft') {
        _toast(tr('Draft saved.'));
      }
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (mounted && gen == _workspaceGeneration) _toast(err.message);
    }
  }

  Future<void> _exportLedger({required bool csv}) {
    final filter = _currentFilter();
    return _saveExport(
      label: csv ? 'CSV' : 'Excel',
      suggested: csv ? 'billdesk-reviewed.csv' : 'billdesk-reviewed.xlsx',
      fetch: () => csv
          ? _api.exportCsv(filter: filter)
          : _api.exportExcel(filter: filter),
    );
  }

  Future<void> _exportMonthly() async {
    if (_exporting) return;
    final gen = _workspaceGeneration;
    final filter = _currentFilter();
    final choice = await showMonthlyExportDialog(
      context,
      loadMonths: () => _api.exportMonths(filter: filter),
      filtered: !filter.isBlank,
    );
    if (choice == null || !mounted || gen != _workspaceGeneration) return;
    await _saveExport(
      label: tr('Monthly summary'),
      suggested: monthlyExportFilename(choice.month, choice.basis),
      fetch: () => _api.exportMonthly(
        month: choice.month,
        basis: choice.basis,
        filter: filter,
      ),
    );
  }

  Future<void> _saveExport({
    required String label,
    required String suggested,
    required Future<List<int>> Function() fetch,
  }) async {
    if (_exporting) return;
    final gen = _workspaceGeneration;
    setState(() => _exporting = true);
    try {
      final bytes = await fetch();
      if (!mounted || gen != _workspaceGeneration) return;
      final savePicker = widget.saveLocationPicker ?? _defaultPickSaveLocation;
      final targetPath = await savePicker(suggested);
      if (targetPath == null ||
          targetPath.isEmpty ||
          !mounted ||
          gen != _workspaceGeneration) {
        return;
      }
      final extension = suggested.substring(suggested.lastIndexOf('.'));
      final normalized = targetPath.toLowerCase().endsWith(extension)
          ? targetPath
          : '$targetPath$extension';
      final file = File(normalized);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted || gen != _workspaceGeneration) return;
      _toast(
        tr('Exported {0} to {1}', [label, normalized]),
        action: SnackBarAction(
          label: tr('Open file'),
          onPressed: () => openLocalFile(normalized),
        ),
      );
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (mounted && gen == _workspaceGeneration) _toast(err.message);
    } catch (err) {
      if (mounted && gen == _workspaceGeneration) {
        _toast(tr('Export failed: {0}', [err]));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _logout() async {
    _workspaceGeneration++;
    _abandonWorkspaceSurfaces();
    leaveAccountAppearance();
    await _api.logout();
    if (!mounted) return;
    setState(() {
      _auth = AuthStatus(
        initialized: _auth?.initialized ?? true,
        authenticated: false,
      );
      _docs = [];
      _clearOdoo();
      _resetWorkspaceNavigation();
      _fileOutcomes = const [];
      _authNotice = tr('Signed out of this workspace.');
    });
  }

  Future<void> _findInvoices() async {
    final gen = _workspaceGeneration;
    final id = await searchDeskInvoices(context, _docs);
    if (id != null && mounted && gen == _workspaceGeneration) {
      await _openReviewById(id);
    }
  }

  // A route can lose primary focus when login is replaced by the workbench.
  bool _handleSettingsShortcut(KeyEvent event) {
    final search =
        event.logicalKey == LogicalKeyboardKey.keyK &&
        _auth?.authenticated == true &&
        context.palette.modern;
    if (event is! KeyDownEvent ||
        (!search && event.logicalKey != LogicalKeyboardKey.comma)) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isAltPressed ||
        keys.isShiftPressed ||
        keys.isMetaPressed != Platform.isMacOS ||
        keys.isControlPressed == Platform.isMacOS ||
        _booting ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    unawaited(search ? _findInvoices() : _openSettings());
    return true;
  }

  Future<void> _openSettings([
    SettingsPage initial = SettingsPage.general,
  ]) async {
    if (_booting || ModalRoute.of(context)?.isCurrent != true) return;
    final generation = _workspaceGeneration;
    final user = _auth?.authenticated == true ? _auth?.user : null;
    final ledger = await showDialog<bool>(
      context: context,
      builder: (_) => DesktopSettings(
        user: user,
        backend: _backend,
        api: _api,
        updater: _updater,
        initialPage: initial,
        onConnect: _openConnectionSettings,
        onPair: _openPairDialog,
        onService: _openServiceDialog,
        onRestored: () {
          if (mounted && generation == _workspaceGeneration) {
            _abandonWorkspaceSurfaces();
            setState(() {
              _workspaceGeneration++;
              _docs = [];
              _fileOutcomes = const [];
              _clearOdoo();
              _resetWorkspaceNavigation();
            });
            unawaited(_enterWorkspace(_workspaceGeneration));
          }
        },
      ),
    );
    if (!mounted || generation != _workspaceGeneration) return;
    if (ledger == true && user?.isAdmin == true) {
      setState(() {
        _clearViewFilters();
        _section = _DesktopSection.ledger;
      });
    }
  }

  Future<void> _openPairDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => DesktopPairPhoneDialog(api: _api),
    );
  }

  Future<void> _openServiceDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => DesktopServiceDialog(
        backend: _backend,
        updater: _updater,
        onPrepareExit: () async {
          if (_ownsBackend) {
            await _backend.shutdown();
          }
        },
      ),
    );
  }

  Future<void> _openConnectionSettings() async {
    final next = await showDialog<Uri>(
      context: context,
      builder: (_) => _ConnectionSettingsDialog(
        origin: _backend.targetOrigin,
        connectionError: _bootError,
      ),
    );
    if (!mounted || next == null) return;
    if (next != _backend.targetOrigin || _bootError.isNotEmpty) {
      await _switchWorkspace(next);
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    if (_booting) {
      return _buildBootScreen();
    }
    if (_bootError.isNotEmpty) {
      return _buildBootErrorScreen();
    }
    final auth = _auth;
    if (auth == null || !auth.authenticated || auth.user == null) {
      return DesktopAuthGate(
        api: _api,
        backend: _backend,
        initialized: auth?.initialized ?? true,
        initialNotice: _authNotice,
        onConnectionSettings: _openConnectionSettings,
        onAuthenticated: (next) async {
          final gen = ++_workspaceGeneration;
          await _loadAppearance(next);
          if (!mounted || gen != _workspaceGeneration) return;
          setState(() {
            _auth = next;
            _authNotice = '';
            _docs = [];
            _clearOdoo();
            _resetWorkspaceNavigation();
            _fileOutcomes = const [];
          });
          unawaited(_enterWorkspace(gen));
        },
      );
    }
    return _buildWorkbenchShell(auth.user!);
  }

  Widget _buildBootScreen() => Scaffold(
    backgroundColor: context.palette.desk,
    body: Center(
      child: Container(
        width: 440,
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: context.palette.paper,
          border: Border.all(color: context.palette.hairline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Image.asset(
                  'assets/brand/ledger-mark.png',
                  width: 28,
                  height: 28,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    tr('Billdesk · Desktop'),
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            ),
            SizedBox(height: 20),
            const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 12),
            Text(_bootStatus, style: context.deskMeta),
          ],
        ),
      ),
    ),
  );

  Widget _buildBootErrorScreen() => Scaffold(
    backgroundColor: context.palette.desk,
    body: Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 540),
        child: Container(
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border.all(color: context.palette.hairline),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Cannot open ledger'),
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 12),
              Text(
                _backend.isLocalTarget
                    ? tr(
                        'Retry or select another workspace in connection settings.',
                      )
                    : tr(
                        'Make sure the workstation is on and connected to your office network.',
                      ),
                style: context.deskMeta,
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                children: [
                  FilledButton(
                    onPressed: _bootstrap,
                    child: Text(tr('Retry connection')),
                  ),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      shape: controlShape,
                      minimumSize: Size(0, 48),
                      side: BorderSide(color: context.palette.hairline),
                      foregroundColor: context.palette.ink,
                    ),
                    onPressed: _openConnectionSettings,
                    child: Text(tr('Connection settings')),
                  ),
                  TextButton(
                    onPressed: _openServiceDialog,
                    child: Text(tr('View service status')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildWorkbenchShell(WorkspaceUser user) {
    final approvedDocs = _docs.where((d) => d.isApproved).toList();
    final totals = totalsByCurrency(approvedDocs.map((doc) => doc.fields));

    final p = context.palette;
    final narrow = MediaQuery.sizeOf(context).width < 1120;
    final nav = _buildNavigation(user, narrow);
    final gap = p.compact
        ? 16.0
        : p.modern
        ? (narrow ? 20.0 : 32.0)
        : 40.0;
    // Keep the content subtree in place when navigation moves between axes.
    return Scaffold(
      backgroundColor: p.desk,
      body: Row(
        children: [
          SizedBox(
            width: p.modern ? (narrow ? 68 : 218) : 0,
            child: p.modern ? nav : null,
          ),
          Expanded(
            child: _buildContent(
              p.modern
                  ? DeskHeader(
                      identity: user.email,
                      workspace: _auth?.domain?.isNotEmpty == true
                          ? _auth!.domain!
                          : _api.baseUri.host,
                      search: _findInvoices,
                      appearance: () => _openSettings(SettingsPage.appearance),
                      settings: () => _openSettings(),
                      logout: _logout,
                    )
                  : nav,
              user,
              totals,
              gap,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(
    Widget header,
    WorkspaceUser user,
    List<CurrencyTotal> totals,
    double gap,
  ) {
    final p = context.palette;
    return ColoredBox(
      color: p.desk,
      child: Column(
        children: [
          header,
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                gap,
                p.compact
                    ? 16
                    : p.modern
                    ? 24
                    : 32,
                gap,
                56,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: p.modern ? 1480 : 1240),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildPageHeader(totals),
                      SizedBox(
                        height: p.compact
                            ? 12
                            : p.modern
                            ? 18
                            : 24,
                      ),
                      switch (_section) {
                        _DesktopSection.overview => DesktopDashboardPanel(
                          key: ValueKey('overview-$_workspaceGeneration'),
                          docs: _docs,
                          onOpenDocumentReview: _openReviewById,
                          api: _api,
                          refreshKey: _docsSignature ?? '',
                          month: _overviewMonth.isEmpty
                              ? dashboardCurrentMonth()
                              : _overviewMonth,
                          onMonthChanged: (month) =>
                              setState(() => _overviewMonth = month),
                          onOpenQueue: (kind) =>
                              _enterInbox(overviewKind: kind),
                          onOpenEntity: _openEntityFromOverview,
                          onOpenSource: _openSourceFromOverview,
                          onOpenInbox: () =>
                              _enterInbox(overviewKind: _queueKind),
                        ),
                        _DesktopSection.inbox => _buildLedgerSection(
                          approvedView: false,
                        ),
                        _DesktopSection.ledger => _buildLedgerSection(
                          approvedView: true,
                        ),
                        _DesktopSection.sources => DesktopSourcesDirectory(
                          isAdmin: user.isAdmin,
                          onOpenAliyun: () =>
                              setState(() => _section = _DesktopSection.aliyun),
                          onOpenMail: () =>
                              setState(() => _section = _DesktopSection.mail),
                          onOpenIntake: () =>
                              setState(() => _section = _DesktopSection.intake),
                          onPickLocalFiles: _pickAndUploadFiles,
                          onOpenPairPhone: _openPairDialog,
                        ),
                        _DesktopSection.aliyun => DesktopAliyunPanel(
                          key: ValueKey('aliyun-$_workspaceGeneration'),
                          api: _api,
                          onBack: () => setState(
                            () => _section = _DesktopSection.sources,
                          ),
                          onOpenInbox: _enterInbox,
                          onDocumentsChanged: _refreshDocs,
                          onOpenDocumentReview: _openReviewById,
                        ),
                        _DesktopSection.mail => DesktopMailPanel(
                          key: ValueKey('mail-$_workspaceGeneration'),
                          api: _api,
                          isAdmin: user.isAdmin,
                          onOpenSettings: () =>
                              _openSettings(SettingsPage.mail),
                          onBack: () => setState(
                            () => _section = _DesktopSection.sources,
                          ),
                          onOpenInbox: _enterInbox,
                          onDocumentsChanged: _refreshDocs,
                        ),
                        _DesktopSection.intake => DesktopIntakePanel(
                          key: ValueKey('intake-$_workspaceGeneration'),
                          api: _api,
                          onBack: () => setState(
                            () => _section = _DesktopSection.sources,
                          ),
                          onOpenInbox: _enterInbox,
                          onDocumentsChanged: _refreshDocs,
                        ),
                        _DesktopSection.clients => DesktopClientsPanel(
                          key: ValueKey('clients-$_workspaceGeneration'),
                          api: _api,
                          isAdmin: user.isAdmin,
                          docs: _docs,
                          onOpenDocumentReview: _openReviewById,
                          onClientsLoaded: _syncUploadClient,
                          onChanged: _refreshDocs,
                        ),
                        _DesktopSection.members => DesktopMembersPanel(
                          key: ValueKey('members-$_workspaceGeneration'),
                          api: _api,
                          currentUser: user,
                        ),
                      },
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavigation(WorkspaceUser user, bool narrow) {
    final p = context.palette;
    final side = p.modern;
    Widget heading(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 18, 0, 8),
      child: Text(
        tr(label),
        style: TextStyle(
          color: p.sideInk.withValues(alpha: 0.78),
          fontWeight: FontWeight.w600,
          fontSize: 12,
        ),
      ),
    );

    final navSection = switch (_section) {
      _DesktopSection.aliyun ||
      _DesktopSection.mail ||
      _DesktopSection.intake => _DesktopSection.sources,
      _ => _section,
    };

    Widget navItem(_DesktopSection target, String label, Key key) {
      final active = navSection == target;
      void open() => target == _DesktopSection.inbox
          ? _enterInbox()
          : setState(() => _section = target);
      if (side) {
        const icons = {
          _DesktopSection.overview: Icons.grid_view_rounded,
          _DesktopSection.inbox: Icons.inbox_outlined,
          _DesktopSection.sources: Icons.layers_outlined,
          _DesktopSection.ledger: Icons.book_outlined,
          _DesktopSection.clients: Icons.apartment_outlined,
          _DesktopSection.members: Icons.group_outlined,
        };
        final item = DeskSidebarItem(
          key: key,
          label: label,
          active: active,
          narrow: narrow,
          icon: icons[target] ?? Icons.extension_outlined,
          onTap: open,
          count: target == _DesktopSection.inbox
              ? _docs.where((d) => !d.isApproved).length
              : 0,
        );
        if (target == _DesktopSection.ledger && !narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [item, heading('Management')],
          );
        }
        return item;
      }
      return InkWell(
        key: key,
        onTap: open,
        child: Container(
          height: 68,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? context.palette.ink : Colors.transparent,
                width: 3,
              ),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              color: active
                  ? context.palette.ink
                  : context.palette.secondaryInk,
              fontWeight: active ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
        ),
      );
    }

    return Container(
      height: side ? null : 69,
      decoration: BoxDecoration(
        color: side ? p.side : p.paper,
        border: side
            ? Border(right: BorderSide(color: p.hairline))
            : Border(bottom: BorderSide(color: p.hairline)),
      ),
      padding: EdgeInsets.symmetric(horizontal: side ? (narrow ? 8 : 12) : 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Flex(
            direction: side ? Axis.vertical : Axis.horizontal,
            crossAxisAlignment: side
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.center,
            children: [
              if (side)
                DeskSidebarBrand(narrow: narrow)
              else ...[
                Image.asset(
                  'assets/brand/ledger-mark.png',
                  width: 28,
                  height: 28,
                ),
                const SizedBox(width: 10),
                Text(
                  tr('Billdesk'),
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                  ),
                ),
                Container(
                  width: 1,
                  height: 18,
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  color: context.palette.hairline,
                ),
                if (MediaQuery.sizeOf(context).width >= 1250)
                  Text(tr('Desktop'), style: context.deskMeta),
                const SizedBox(width: 16),
              ],
              Expanded(
                child: SingleChildScrollView(
                  primary: false,
                  scrollDirection: side ? Axis.vertical : Axis.horizontal,
                  child: Flex(
                    direction: side ? Axis.vertical : Axis.horizontal,
                    children: [
                      if (side && !narrow) heading('Workspace'),
                      navItem(
                        _DesktopSection.overview,
                        tr('Overview'),
                        const Key('nav-overview'),
                      ),
                      const SizedBox(width: 12),
                      navItem(
                        _DesktopSection.inbox,
                        tr('Inbox'),
                        const Key('nav-inbox'),
                      ),
                      const SizedBox(width: 12),
                      navItem(
                        _DesktopSection.sources,
                        tr('Sources'),
                        const Key('nav-sources'),
                      ),
                      const SizedBox(width: 12),
                      navItem(
                        _DesktopSection.ledger,
                        tr('Reviewed ledger'),
                        const Key('nav-ledger'),
                      ),
                      const SizedBox(width: 12),
                      navItem(
                        _DesktopSection.clients,
                        tr('Companies'),
                        const Key('nav-clients'),
                      ),
                      if (user.isAdmin) ...[
                        const SizedBox(width: 12),
                        navItem(
                          _DesktopSection.members,
                          tr('Members'),
                          const Key('nav-members'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (side) ...[
                if (!narrow) DeskSidebarFooter(local: _backend.isLocalTarget),
              ] else ...[
                if (MediaQuery.sizeOf(context).width >= 1200)
                  SizedBox(
                    width: 180,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        user.email,
                        style: context.deskMeta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                IconButton(
                  key: const Key('settings-button'),
                  tooltip: tr('Settings'),
                  onPressed: () => _openSettings(),
                  icon: const Icon(Icons.settings_outlined, size: 21),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const Key('logout-button'),
                  style: OutlinedButton.styleFrom(
                    shape: controlShape,
                    minimumSize: Size(0, 38),
                    side: BorderSide(color: context.palette.hairline),
                    foregroundColor: context.palette.ink,
                  ),
                  onPressed: _logout,
                  child: Text(tr('Sign out')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPageHeader(List<CurrencyTotal> totals) {
    final title = switch (_section) {
      _DesktopSection.overview => tr('Workspace overview'),
      _DesktopSection.inbox => tr('Document inbox'),
      _DesktopSection.ledger => tr('Reviewed ledger'),
      _DesktopSection.clients => tr('Company directory'),
      _DesktopSection.sources => tr('Sources'),
      _DesktopSection.aliyun => tr('Alibaba Cloud'),
      _DesktopSection.mail => tr('Mail intake'),
      _DesktopSection.intake => tr('Intake folder'),
      _DesktopSection.members => tr('Members'),
    };
    final showBalance =
        _section == _DesktopSection.inbox || _section == _DesktopSection.ledger;
    final now = DateTime.now();
    final today = appLocale.value == chinese
        ? tr('{0} year {1} month {2} day', [now.year, now.month, now.day])
        : MaterialLocalizations.of(context).formatMediumDate(now);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.palette.modern && _section == _DesktopSection.overview
                    ? tr('Financial overview')
                    : title,
                style: TextStyle(
                  fontSize: context.palette.modern ? 27 : 40,
                  fontWeight: FontWeight.w900,
                  height: 1.1,
                  color: context.palette.ink,
                ),
              ),
              if (showBalance) ...[
                SizedBox(height: 6),
                Text(today, style: context.deskMeta),
              ],
            ],
          ),
        ),
        if (context.palette.modern && _section == _DesktopSection.overview)
          FilledButton.icon(
            key: const Key('overview-import'),
            onPressed: _importing ? null : _pickAndUploadFiles,
            icon: const Icon(Icons.add, size: 18),
            label: Text(tr('Import invoices')),
          ),
        if (showBalance)
          _GroupedTotals(
            totals: totals.isEmpty ? const [CurrencyTotal('CNY', 0)] : totals,
          ),
      ],
    );
  }

  List<({String id, String name})> _knownClients() {
    final names = <String, String>{};
    for (final doc in _docs) {
      final id = (doc.fields['client_id'] ?? '').trim();
      if (id.isEmpty) continue;
      final name = (doc.fields['client_name'] ?? '').trim();
      names.putIfAbsent(
        id,
        () => name.isEmpty ? tr('Company {0}', [id]) : name,
      );
    }
    if (_uploadClientId != null) {
      final id = '${_uploadClientId!}';
      names.putIfAbsent(
        id,
        () => _uploadClientName.isEmpty
            ? tr('Company {0}', [id])
            : _uploadClientName,
      );
    }
    if (_filterClientId.isNotEmpty &&
        _filterClientId != DocFilter.unassignedClient) {
      names.putIfAbsent(
        _filterClientId,
        () => tr('Company {0}', [_filterClientId]),
      );
    }
    final entries = names.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return [for (final entry in entries) (id: entry.key, name: entry.value)];
  }

  Widget _buildDimensionFilters(DocFilter filter) {
    final clients = _knownClients();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _filterMenu(
            key: const Key('filter-client'),
            value: _filterClientId,
            items: [
              DropdownMenuItem(value: '', child: Text(tr('All companies'))),
              DropdownMenuItem(
                value: DocFilter.unassignedClient,
                child: Text(classificationStatusLabel('unassigned')),
              ),
              for (final client in clients)
                DropdownMenuItem(value: client.id, child: Text(client.name)),
            ],
            onChanged: (value) => setState(() => _filterClientId = value ?? ''),
          ),
          _filterMenu(
            key: const Key('filter-direction'),
            value: _filterDirection,
            items: [
              DropdownMenuItem(value: '', child: Text(tr('All directions'))),
              DropdownMenuItem(value: 'purchase', child: Text(tr('Purchase'))),
              DropdownMenuItem(value: 'sale', child: Text(tr('Sale'))),
            ],
            onChanged: (value) =>
                setState(() => _filterDirection = value ?? ''),
          ),
          _filterMenu(
            key: const Key('filter-category'),
            value:
                categories.contains(_filterCategory) || _filterCategory.isEmpty
                ? _filterCategory
                : '',
            items: [
              DropdownMenuItem(value: '', child: Text(tr('All categories'))),
              for (final category in categories)
                DropdownMenuItem(value: category, child: Text(category)),
            ],
            onChanged: (value) => setState(() => _filterCategory = value ?? ''),
          ),
          SizedBox(
            width: 160,
            height: 40,
            child: TextField(
              key: const Key('filter-invoice-kind'),
              controller: _filterKind,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: tr('Invoice type'),
                isDense: true,
                filled: true,
                fillColor: context.palette.well,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(2)),
                  borderSide: BorderSide(color: context.palette.hairline),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
              ),
            ),
          ),
          SizedBox(
            width: 140,
            height: 40,
            child: TextField(
              key: const Key('filter-tag'),
              controller: _filterTag,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: tr('Tags'),
                isDense: true,
                filled: true,
                fillColor: context.palette.well,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(2)),
                  borderSide: BorderSide(color: context.palette.hairline),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
              ),
            ),
          ),
          if (!filter.isBlank)
            Text(
              tr('Excel and CSV exports use these filters'),
              style: context.deskMeta,
            ),
        ],
      ),
    );
  }

  Widget _filterMenu({
    required Key key,
    required String value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?> onChanged,
  }) {
    return Container(
      key: key,
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: context.palette.paper,
        border: Border.all(color: context.palette.hairline),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          dropdownColor: context.palette.paper,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildLedgerSection({required bool approvedView}) {
    final origins =
        _docs.map((d) => d.origin).where((o) => o.isNotEmpty).toSet().toList()
          ..sort();
    final query = _searchController.text.trim().toLowerCase();
    final filter = _currentFilter();
    var filtered = _docs.where((d) {
      if (d.isApproved != approvedView) return false;
      if (_sourceFilter.isNotEmpty && d.origin != _sourceFilter) return false;
      if (!docFieldsMatchFilter(d.fields, filter)) return false;
      if (query.isEmpty) return true;
      return '${d.name} ${d.fields['supplier'] ?? ''} ${d.fields['number'] ?? ''} ${d.fields['advanced_by'] ?? ''}'
          .toLowerCase()
          .contains(query);
    }).toList();
    final queue = approvedView ? null : _queue;
    final queueItems = queue == null || _queueKind.isEmpty
        ? null
        : queue.itemsOfKind(_queueKind);
    if (queueItems != null) {
      final byId = {for (final d in filtered) d.id: d};
      filtered = [for (final item in queueItems) ?byId[item.id]];
    }
    final queueIssues = {
      for (final item in queueItems ?? const <ReviewQueueItem>[])
        if (item.issues.isNotEmpty) item.id: item.issues.first,
    };
    final approvedCount = _docs.where((d) => d.isApproved).length;
    final exportCount = filter.isBlank
        ? approvedCount
        : _docs
              .where(
                (d) => d.isApproved && docFieldsMatchFilter(d.fields, filter),
              )
              .length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!approvedView) ...[
          _buildIntakeBanner(),
          if (_fileOutcomes.isNotEmpty) _buildFileOutcomes(),
        ],
        Container(
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border.all(color: context.palette.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 14),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          approvedView
                              ? tr('Ledger entries')
                              : tr('Pending documents'),
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        SizedBox(width: 10),
                        Text(
                          tr('{0} documents', [filtered.length]),
                          style: context.deskMeta,
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          height: 40,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: context.palette.paper,
                            border: Border.all(color: context.palette.hairline),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: _sourceFilter,
                              dropdownColor: context.palette.paper,
                              items: [
                                DropdownMenuItem(
                                  value: '',
                                  child: Text(tr('All sources')),
                                ),
                                for (final o in origins)
                                  DropdownMenuItem(
                                    value: o,
                                    child: Text(serviceLabel(o)),
                                  ),
                              ],
                              onChanged: (v) =>
                                  setState(() => _sourceFilter = v ?? ''),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 220,
                          height: 40,
                          child: TextField(
                            controller: _searchController,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              hintText: tr('Supplier, number, file or payer'),
                              prefixIcon: Icon(Icons.search, size: 18),
                              isDense: true,
                              filled: true,
                              fillColor: context.palette.well,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(2),
                                ),
                                borderSide: BorderSide(
                                  color: context.palette.hairline,
                                ),
                              ),
                              contentPadding: EdgeInsets.symmetric(vertical: 8),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: tr('Refresh list'),
                          onPressed: _refreshDocs,
                          icon: const Icon(Icons.refresh, size: 20),
                        ),
                        if (!approvedView &&
                            filtered.any((d) => d.status == 'review'))
                          OutlinedButton.icon(
                            key: const Key('batch-review-button'),
                            onPressed: () => _openBatch(filtered),
                            icon: const Icon(Icons.checklist, size: 18),
                            label: Text(tr('Batch review')),
                          ),
                        if (!approvedView)
                          OutlinedButton(
                            key: const Key('load-samples-button'),
                            style: OutlinedButton.styleFrom(
                              shape: controlShape,
                              minimumSize: Size(0, 40),
                              side: BorderSide(color: context.palette.hairline),
                              foregroundColor: context.palette.ink,
                            ),
                            onPressed: _loadingSamples ? null : _loadSamples,
                            child: Text(
                              _loadingSamples
                                  ? tr('Loading…')
                                  : tr('Load samples'),
                            ),
                          ),
                        if (approvedView) ...[
                          OutlinedButton.icon(
                            key: const Key('export-monthly-button'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: Size(0, 40),
                              shape: controlShape,
                              side: BorderSide(color: context.palette.hairline),
                              foregroundColor: context.palette.ink,
                              textStyle: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: (_exporting || exportCount == 0)
                                ? null
                                : _exportMonthly,
                            icon: const Icon(
                              Icons.calendar_month_outlined,
                              size: 18,
                            ),
                            label: Text(tr('Monthly summary')),
                          ),
                          OutlinedButton.icon(
                            key: const Key('export-csv-button'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: Size(0, 40),
                              shape: controlShape,
                              side: BorderSide(color: context.palette.hairline),
                              foregroundColor: context.palette.ink,
                              textStyle: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: (_exporting || exportCount == 0)
                                ? null
                                : () => _exportLedger(csv: true),
                            icon: const Icon(
                              Icons.file_download_outlined,
                              size: 18,
                            ),
                            label: Text(
                              _exporting ? tr('Exporting…') : tr('Export CSV'),
                            ),
                          ),
                          FilledButton.icon(
                            key: const Key('export-excel-button'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 40),
                              textStyle: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: (_exporting || exportCount == 0)
                                ? null
                                : () => _exportLedger(csv: false),
                            icon: const Icon(
                              Icons.file_download_outlined,
                              size: 18,
                            ),
                            label: Text(
                              _exporting
                                  ? tr('Exporting…')
                                  : tr('Export Excel'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              _buildDimensionFilters(filter),
              if (queue != null) _buildQueueChips(queue),
              if (_importing || _exporting || _docs.any((d) => d.isProcessing))
                const LinearProgressIndicator(minHeight: 2),
              if (_listError.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                  child: Text(
                    _listError,
                    style: TextStyle(color: context.palette.errorInk),
                  ),
                ),
              Divider(height: 1, color: context.palette.hairline),
              if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(36),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        query.isNotEmpty ||
                                _queueKind.isNotEmpty ||
                                _sourceFilter.isNotEmpty ||
                                !filter.isBlank
                            ? tr('No matching documents')
                            : approvedView
                            ? tr('No ledger entries yet')
                            : tr('No documents to review'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        approvedView
                            ? tr(
                                'Approve a document in the inbox to add it here and export it to Excel.',
                              )
                            : tr(
                                'Select files to import PDFs, images, XML or OFD. Open Sources to fetch Alibaba Cloud invoices or load samples to try Billdesk.',
                              ),
                        style: context.deskMeta,
                      ),
                    ],
                  ),
                )
              else
                _buildDocsTable(
                  filtered,
                  approvedView: approvedView,
                  queueIssues: queueIssues,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFileOutcomes() {
    final failed = _fileOutcomes.any((item) => item.file != null);
    return Container(
      key: Key('import-outcomes'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
      decoration: BoxDecoration(
        color: context.palette.paper,
        border: Border.all(color: context.palette.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in _fileOutcomes)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                item.detail.isEmpty
                    ? '${item.name}　${importOutcomeLabel(item.result)}'
                    : '${item.name}　${importOutcomeLabel(item.result)}：${item.detail}',
              ),
            ),
          if (failed)
            OutlinedButton(
              key: const Key('retry-failed-files'),
              style: OutlinedButton.styleFrom(
                shape: controlShape,
                minimumSize: Size(0, 36),
                side: BorderSide(color: context.palette.hairline),
                foregroundColor: context.palette.ink,
              ),
              onPressed: _importing ? null : _retryFailedFiles,
              child: Text(tr('Retry failed files')),
            ),
        ],
      ),
    );
  }

  Widget _buildIntakeBanner() => Container(
    margin: const EdgeInsets.only(bottom: 24),
    padding: const EdgeInsets.fromLTRB(22, 18, 26, 18),
    decoration: BoxDecoration(
      color: context.palette.paper,
      border: Border.all(color: const Color(0xFFA4A59D), width: 1),
    ),
    child: LayoutBuilder(
      builder: (context, box) {
        final intro = Row(
          children: [
            const SizedBox(
              width: 104,
              height: 84,
              child: CustomPaint(painter: ReceiptPlate()),
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr('Import documents'),
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  ),
                  SizedBox(height: 4),
                  Text(
                    tr(
                      'Select PDFs, images, XML or OFD files up to 20 MB each. The workspace processes XML and OFD even when local preview is unavailable.',
                    ),
                    style: context.deskMeta,
                  ),
                ],
              ),
            ),
          ],
        );
        final actions = Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton(
              key: const Key('upload-client-button'),
              style: OutlinedButton.styleFrom(
                shape: controlShape,
                minimumSize: Size(0, 48),
                side: BorderSide(color: context.palette.hairline),
                foregroundColor: context.palette.ink,
              ),
              onPressed: _importing ? null : _pickUploadClient,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 205),
                child: Text(
                  _uploadClientName.isEmpty
                      ? tr('Company: unspecified')
                      : tr('Company: {0}', [_uploadClientName]),
                  key: const Key('upload-client-label'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),

            FilledButton.icon(
              key: const Key('pick-files-button'),
              onPressed: _importing ? null : _pickAndUploadFiles,
              icon: const Icon(Icons.upload_file_outlined, size: 18),
              label: Text(_importing ? tr('Importing…') : tr('Select files')),
            ),

            OutlinedButton(
              style: OutlinedButton.styleFrom(
                shape: controlShape,
                minimumSize: Size(0, 48),
                side: BorderSide(color: context.palette.hairline),
                foregroundColor: context.palette.ink,
              ),
              onPressed: () =>
                  setState(() => _section = _DesktopSection.sources),
              child: Text(tr('More sources')),
            ),
          ],
        );
        if (box.maxWidth < 1050) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [intro, const SizedBox(height: 16), actions],
          );
        }
        return Row(
          children: [
            Expanded(child: intro),
            const SizedBox(width: 20),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .62),
              child: actions,
            ),
          ],
        );
      },
    ),
  );

  Widget _buildQueueChips(ReviewQueueData queue) {
    final kinds = [
      for (final kind in ReviewQueueData.kindOrder)
        if ((queue.counts[kind] ?? 0) > 0) kind,
    ];
    if (kinds.isEmpty) return const SizedBox.shrink();
    Widget chip(String kind, String label) {
      final selected = _queueKind == kind;
      return ChoiceChip(
        key: Key(kind.isEmpty ? 'queue-chip-all' : 'queue-chip-$kind'),
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        shape: controlShape,
        side: BorderSide(
          color: selected ? context.palette.ink : context.palette.hairline,
        ),
        backgroundColor: context.palette.paper,
        selectedColor: context.palette.well,
        labelStyle: TextStyle(
          fontSize: 13,
          color: context.palette.ink,
          fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
        ),
        onSelected: (_) => setState(() => _queueKind = kind),
      );
    }

    return Padding(
      key: const Key('review-queue-chips'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(tr('Review issues'), style: context.deskMeta),
          chip('', tr('All')),
          for (final kind in kinds)
            chip(
              kind,
              '${reviewQueueKindNames[kind] ?? kind} ${queue.counts[kind]}',
            ),
        ],
      ),
    );
  }

  Widget _buildDocsTable(
    List<DesktopDoc> rows, {
    required bool approvedView,
    Map<int, String> queueIssues = const {},
  }) {
    return Column(
      children: [
        // Column headers (Ramp-style crisp ledger table)
        Container(
          color: context.palette.well,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 11),
          child: Row(
            children: [
              Expanded(
                flex: 5,
                child: Text(tr('Document / supplier'), style: context.deskMeta),
              ),
              Expanded(
                flex: 2,
                child: Text(tr('Source'), style: context.deskMeta),
              ),
              Expanded(
                flex: 2,
                child: Text(tr('Date'), style: context.deskMeta),
              ),
              Expanded(
                flex: 2,
                child: Text(tr('Status'), style: context.deskMeta),
              ),
              Expanded(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(tr('Total incl. tax'), style: context.deskMeta),
                ),
              ),
              SizedBox(width: approvedView ? 120 : 92),
            ],
          ),
        ),
        Divider(height: 1, color: context.palette.hairline),
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) Divider(height: 1, color: context.palette.hairline),
          _DesktopDocRow(
            doc: rows[i],
            approvedView: approvedView,
            queueIssue: queueIssues[rows[i].id],
            odoo: approvedView ? _odooByDoc[rows[i].id] : null,
            odooReady: _odooStatusReady,
            odooSending: _odooSending.contains(rows[i].id),
            onSendOdoo: approvedView && rows[i].isApproved
                ? () => _sendDocToOdoo(rows[i].id)
                : null,
            onOpen: rows[i].isProcessing
                ? null
                : () => _openReviewById(rows[i].id),
          ),
        ],
      ],
    );
  }
}

String _fileExtension(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  return name.substring(dot).toLowerCase();
}

class _GroupedTotals extends StatelessWidget {
  final List<CurrencyTotal> totals;
  const _GroupedTotals({required this.totals});

  @override
  Widget build(BuildContext context) {
    final singleCny = totals.length == 1 && totals.first.code == 'CNY';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          singleCny
              ? tr('Approved total incl. tax')
              : tr('Approved total incl. tax by currency'),
          style: context.deskMeta,
        ),
        const SizedBox(height: 2),
        for (var i = 0; i < totals.length; i++)
          Text(
            formatOriginalAmount(totals[i].code, totals[i].amountCents),
            key: i == 0 ? Key('ledger-total-amount') : null,
            style: context.deskFigure.copyWith(fontSize: singleCny ? 44 : 28),
          ),
      ],
    );
  }
}

class _FileOutcome {
  final String name;
  final String result;
  final String detail;
  final XFile? file;

  const _FileOutcome({
    required this.name,
    required this.result,
    this.detail = '',
    this.file,
  });
}

class _ConnectionSettingsDialog extends StatefulWidget {
  final Uri origin;
  final String connectionError;

  const _ConnectionSettingsDialog({
    required this.origin,
    required this.connectionError,
  });

  @override
  State<_ConnectionSettingsDialog> createState() =>
      _ConnectionSettingsDialogState();
}

class _ConnectionSettingsDialogState extends State<_ConnectionSettingsDialog> {
  late String _address = widget.origin.toString();
  String? _error;
  bool _testing = false;
  bool _reachable = false;

  Future<void> _test() async {
    try {
      final origin = parseWorkspaceOrigin(_address);
      setState(() {
        _testing = true;
        _error = null;
        _reachable = false;
      });
      final ok = await DesktopBackendManager.probeBilldesk(origin);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _reachable = ok;
        if (!ok) {
          _error = tr(
            'No response from this workspace. Check the address and network.',
          );
        }
      });
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  void _connect() {
    try {
      final origin = parseWorkspaceOrigin(_address);
      Navigator.pop(context, origin);
    } on FormatException catch (err) {
      setState(() => _error = err.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final local = DesktopBackendManager.loopbackOrigin();
    return AlertDialog(
      backgroundColor: context.palette.paper,
      shape: controlShape,
      scrollable: true,
      title: Text(tr('Connection settings'), style: context.deskSection),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              key: const Key('workspace-address-field'),
              enabled: !_testing,
              initialValue: widget.origin.toString(),
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: tr('Workspace URL'),
                helperText: tr(
                  'To connect to another computer, enter the HTTPS URL provided by your administrator.',
                ),
                errorText: _error,
                errorMaxLines: 3,
                filled: true,
                fillColor: context.palette.well,
              ),
              onChanged: (value) {
                _address = value;
                if (_error != null || _reachable) {
                  setState(() {
                    _error = null;
                    _reachable = false;
                  });
                }
              },
              onFieldSubmitted: (_) => _connect(),
            ),
            if (_reachable) Text(tr('The workspace responded.')),
            if (!_reachable && widget.connectionError.isNotEmpty) ...[
              SizedBox(height: 16),
              SelectableText(widget.connectionError, style: context.deskMeta),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('test-workspace'),
          onPressed: _testing ? null : _test,
          child: Text(tr('Test connection')),
        ),
        if (widget.origin != local)
          TextButton(
            onPressed: () => Navigator.pop(context, local),
            child: Text(tr('Use local ledger')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: _testing ? null : _connect,
          child: Text(tr('Connect')),
        ),
      ],
    );
  }
}

class _DesktopDocRow extends StatelessWidget {
  final DesktopDoc doc;
  final bool approvedView;
  final OdooVendorBillResult? odoo;
  final bool odooReady;
  final bool odooSending;
  final VoidCallback? onSendOdoo;
  final VoidCallback? onOpen;
  final String? queueIssue;

  const _DesktopDocRow({
    required this.doc,
    required this.approvedView,
    this.queueIssue,
    required this.odoo,
    required this.odooReady,
    required this.odooSending,
    required this.onSendOdoo,
    required this.onOpen,
  });

  bool get _canRetryOdoo => odoo == null || odoo!.retry;

  bool get _canSendOdoo =>
      odooReady && !odooSending && _canRetryOdoo && onSendOdoo != null;

  bool get _showOdooAction => odooSending || !odooReady || _canRetryOdoo;

  @override
  Widget build(BuildContext context) {
    final amountCents = doc.totalCents;
    final date = (doc.fields['date'] ?? '').trim();
    final expenseKind = doc.fields['expense_kind'] ?? '';
    final expenseLabel = expenseKindLabels[expenseKind] ?? '';
    final advancedBy = (doc.fields['advanced_by'] ?? '').trim();
    final statusLabel = doc.mismatch
        ? tr('Conflicting originals')
        : desktopStatusNames[doc.status] ?? doc.status;

    return InkWell(
      onTap: onOpen,
      hoverColor: context.palette.well,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 24,
          vertical: context.palette.compact ? 7 : 14,
        ),
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.displayTitle,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: context.palette.ink,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SizedBox(height: 2),
                  Text(
                    doc.displaySubtitle,
                    style: context.deskMeta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (classificationSummary(
                    fields: doc.fields,
                    classification: doc.classification,
                  ).isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      classificationSummary(
                        fields: doc.fields,
                        classification: doc.classification,
                      ),
                      key: Key('doc-classification-${doc.id}'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color:
                            doc.classification?.needsExplicitResolution == true
                            ? context.palette.orange
                            : context.palette.secondaryInk,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (expenseKind.isNotEmpty && expenseLabel.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      expenseRequiresAdvance(expenseKind) &&
                              advancedBy.isNotEmpty
                          ? '$expenseLabel · $advancedBy'
                          : expenseLabel,
                      key: Key('doc-expense-${doc.id}'),
                      style: context.deskMeta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (queueIssue != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      queueIssue!,
                      key: Key('queue-issue-${doc.id}'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: context.palette.secondaryInk,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Text(serviceLabel(doc.origin), style: context.deskMeta),
            ),
            Expanded(
              flex: 2,
              child: Text(date.isEmpty ? '—' : date, style: context.deskMeta),
            ),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: doc.isApproved
                            ? context.palette.approvedSurface
                            : doc.status == 'failed'
                            ? context.palette.errorSurface
                            : context.palette.well,
                        border: Border.all(
                          color: doc.status == 'failed'
                              ? context.palette.errorInk
                              : context.palette.hairline,
                        ),
                      ),
                      child: Text(
                        statusLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: doc.status == 'failed'
                              ? context.palette.errorInk
                              : context.palette.ink,
                        ),
                      ),
                    ),
                  ),
                  if (approvedView && doc.isApproved) ...[
                    const SizedBox(height: 4),
                    Text(
                      odooSending
                          ? tr('Sending to Odoo…')
                          : (odoo?.headline ??
                                (odooReady
                                    ? tr('Not sent to Odoo yet.')
                                    : tr('Checking Odoo status…'))),
                      key: Key('odoo-status-${doc.id}'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: odoo != null && odoo!.needsAttention
                            ? context.palette.errorInk
                            : context.palette.secondaryInk,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  amountCents == null
                      ? '—'
                      : formatOriginalAmount(doc.currencyCode, amountCents),
                  style: context.deskFigure.copyWith(fontSize: 22),
                ),
              ),
            ),
            SizedBox(
              width: approvedView ? 120 : 92,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (approvedView && doc.isApproved && _showOdooAction)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: AbsorbPointer(
                        absorbing: odooSending,
                        child: OutlinedButton(
                          key: Key('odoo-send-${doc.id}'),
                          style: OutlinedButton.styleFrom(
                            shape: controlShape,
                            minimumSize: const Size(108, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            side: BorderSide(color: context.palette.hairline),
                            foregroundColor: context.palette.ink,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          onPressed: _canSendOdoo ? onSendOdoo : null,
                          child: Text(
                            odooSending ? tr('Sending…') : tr('Send to Odoo'),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  OutlinedButton(
                    key: Key('doc-action-${doc.id}'),
                    style: OutlinedButton.styleFrom(
                      shape: controlShape,
                      minimumSize: Size(68, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      side: BorderSide(color: context.palette.hairline),
                      foregroundColor: context.palette.ink,
                    ),
                    onPressed: onOpen,
                    child: Text(approvedView ? tr('View') : tr('Review')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
