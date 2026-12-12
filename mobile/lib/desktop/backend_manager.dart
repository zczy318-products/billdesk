import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'desktop_api.dart';
import '../l10n.dart';

/// Describes how the desktop workbench is connected to its FastAPI backend.
enum BackendOwnership { none, externalReused, managedChild, remoteOffice }

/// Resolved filesystem paths needed to start the local Python workbench service.
class LocalBackendLayout {
  final String backendDir;
  final String pythonExecutable;
  final String dataDir;
  final String? modelsDir;
  final bool isBundled;

  const LocalBackendLayout({
    required this.backendDir,
    required this.pythonExecutable,
    required this.dataDir,
    required this.modelsDir,
    required this.isBundled,
  });
}

/// Validates a user-entered desktop workspace URL.
///
/// Loopback addresses allow HTTP or HTTPS. Non-loopback office addresses must use HTTPS,
/// matching the server's `BILLDESK_WEB_ORIGIN` policy.
Uri parseWorkspaceOrigin(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw FormatException(
      tr(
        'Enter a workspace URL such as http://127.0.0.1:8876 or https://ledger.example.com:8878',
      ),
    );
  }
  final loopback = DesktopApiClient.isLoopbackHost(uri.host);
  if (!loopback && uri.scheme != 'https') {
    throw FormatException(tr('Use HTTPS to connect over an office network'));
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
  );
}

/// Pure discovery helpers kept separate from process execution for deterministic unit tests.
class BackendDiscovery {
  static bool isBackendDir(String path) =>
      File(p.join(path, 'serve.py')).existsSync() &&
      File(p.join(path, 'app.py')).existsSync();

  static bool isModelsDir(String path) =>
      Directory(p.join(path, 'PP-OCRv5_mobile_det')).existsSync() &&
      Directory(p.join(path, 'PP-OCRv5_mobile_rec')).existsSync();

  /// Candidate bundled backend paths relative to the running desktop executable.
  static List<String> bundledBackendCandidates(
    String executablePath, {
    required bool isMacOS,
    bool isWindows = false,
  }) {
    final ctx = isWindows
        ? p.Context(style: p.Style.windows)
        : p.Context(style: p.Style.posix);
    final exeDir = ctx.dirname(executablePath);
    if (isMacOS) {
      // `<App>.app/Contents/MacOS/Billdesk` -> `<App>.app/Contents/Resources/backend`
      final resources = ctx.normalize(
        ctx.join(exeDir, '..', 'Resources', 'backend'),
      );
      return [resources, ctx.join(exeDir, 'backend')];
    }
    return [ctx.join(exeDir, 'backend'), ctx.join(exeDir, 'data', 'backend')];
  }

  /// Finds the backend directory containing `serve.py` and `app.py`.
  ///
  /// Packaged delivery bundles always prefer their bundled `backend/` directory over
  /// repository ancestors unless `BILLDESK_BACKEND_DIR` is explicitly set for development.
  static ({String path, bool bundled})? findBackendDir({
    Map<String, String>? environment,
    String? executablePath,
    String? currentDir,
    bool? isMacOS,
    bool? isWindows,
  }) {
    final env = environment ?? Platform.environment;
    final explicit = env['BILLDESK_BACKEND_DIR']?.trim();
    if (explicit != null && explicit.isNotEmpty && isBackendDir(explicit)) {
      return (path: p.normalize(explicit), bundled: false);
    }

    final exe = executablePath ?? Platform.resolvedExecutable;
    final mac = isMacOS ?? Platform.isMacOS;
    final win = isWindows ?? Platform.isWindows;
    for (final candidate in bundledBackendCandidates(
      exe,
      isMacOS: mac,
      isWindows: win,
    )) {
      if (isBackendDir(candidate)) {
        return (path: p.normalize(candidate), bundled: true);
      }
    }

    // Development-only fallback: walk up from current working directory and executable directory.
    final roots = <String>[
      currentDir ?? Directory.current.path,
      p.dirname(exe),
    ];
    for (final start in roots) {
      var dir = p.normalize(start);
      for (var depth = 0; depth < 8; depth++) {
        if (isBackendDir(dir)) {
          return (path: dir, bundled: false);
        }
        final parent = p.dirname(dir);
        if (parent == dir) break;
        dir = parent;
      }
    }
    return null;
  }

  /// Finds a Python interpreter for launching `serve.py`.
  ///
  /// When [bundled] is true, packaged apps require the bundled interpreter inside
  /// [backendDir] (preferring the relocatable standalone `runtime/`) and do not
  /// silently fall back to arbitrary host interpreters on `PATH`.
  static String? findPythonExecutable({
    required String backendDir,
    bool bundled = false,
    Map<String, String>? environment,
    bool? isWindows,
  }) {
    final env = environment ?? Platform.environment;
    final win = isWindows ?? Platform.isWindows;
    final explicit = env['BILLDESK_PYTHON']?.trim();
    if (explicit != null &&
        explicit.isNotEmpty &&
        File(explicit).existsSync()) {
      return explicit;
    }

    final bundledCandidates = win
        ? [
            p.join('runtime', 'python.exe'),
            p.join('.venv', 'Scripts', 'python.exe'),
            p.join('venv', 'Scripts', 'python.exe'),
          ]
        : [
            p.join('runtime', 'bin', 'python3.11'),
            p.join('runtime', 'bin', 'python3'),
            p.join('runtime', 'bin', 'python'),
            p.join('.venv', 'bin', 'python'),
            p.join('.venv', 'bin', 'python3'),
            p.join('venv', 'bin', 'python'),
          ];

    for (final rel in bundledCandidates) {
      final candidate = p.join(backendDir, rel);
      if (File(candidate).existsSync()) return candidate;
    }

    // Packaged deliveries must not silently escape to a random host Python on PATH.
    if (bundled) {
      return null;
    }

    // Development-only PATH lookup.
    final pathEnv = env['PATH'] ?? '';
    final sep = win ? ';' : ':';
    final names = win
        ? const ['python.exe', 'python3.11.exe', 'python3.exe']
        : const ['python3.11', 'python3', 'python'];
    for (final folder in pathEnv.split(sep)) {
      if (folder.isEmpty) continue;
      for (final name in names) {
        final candidate = p.join(folder, name);
        if (File(candidate).existsSync()) return candidate;
      }
    }
    return null;
  }

  /// Finds PaddleOCR weight directory (`PP-OCRv5_mobile_det` + `rec`) if present.
  static String? findModelsDir({
    required String backendDir,
    required String dataDir,
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    final explicit = env['BILLDESK_MODELS']?.trim();
    if (explicit != null && explicit.isNotEmpty && isModelsDir(explicit)) {
      return p.normalize(explicit);
    }
    for (final candidate in [
      p.join(backendDir, 'models'),
      p.join(dataDir, 'models'),
    ]) {
      if (isModelsDir(candidate)) return p.normalize(candidate);
    }
    return null;
  }
}

/// Coordinates probing an existing Billdesk backend or launching a managed local child process.
///
/// Reused external services are never terminated when the desktop app closes.
class DesktopBackendManager {
  Uri _targetOrigin;
  BackendOwnership _ownership = BackendOwnership.none;
  Process? _child;
  LocalBackendLayout? _layout;
  Future<void>? _inFlightEnsure;
  final List<String> _recentLogs = [];
  bool _disposed = false;

  DesktopBackendManager({Uri? initialOrigin})
    : _targetOrigin = initialOrigin ?? defaultLocalOrigin();

  Uri get targetOrigin => _targetOrigin;
  BackendOwnership get ownership => _ownership;
  LocalBackendLayout? get layout => _layout;
  List<String> get recentLogs => List.unmodifiable(_recentLogs);
  int? get managedPid => _child?.pid;

  bool get isLocalTarget => DesktopApiClient.isLoopbackHost(_targetOrigin.host);

  /// Only a backend launched and owned by this desktop app may auto-read its own `bootstrap.token`.
  bool get canAutoReadBootstrapToken =>
      _ownership == BackendOwnership.managedChild &&
      _child != null &&
      _layout != null;

  static Uri defaultLocalOrigin({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final explicitUrl = env['BILLDESK_DESKTOP_URL']?.trim();
    if (explicitUrl != null && explicitUrl.isNotEmpty) {
      return parseWorkspaceOrigin(explicitUrl);
    }
    return loopbackOrigin(environment: env);
  }

  static Uri loopbackOrigin({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final port = int.tryParse(env['BILLDESK_WEB_PORT']?.trim() ?? '') ?? 8876;
    return Uri(scheme: 'http', host: '127.0.0.1', port: port);
  }

  String get ownershipDescription => switch (_ownership) {
    BackendOwnership.externalReused => tr(
      'Connected to an existing local Billdesk service. It will keep running when you quit.',
    ),
    BackendOwnership.managedChild => tr(
      'Desktop started the local service (PID {0}). It will stop when the window closes.',
      [_child?.pid ?? '-'],
    ),
    BackendOwnership.remoteOffice => tr(
      'Connected to the office workspace over HTTPS',
    ),
    BackendOwnership.none => tr('Not connected to a workspace'),
  };

  /// Probes whether a genuine Billdesk server is reachable at [origin].
  static Future<bool> probeBilldesk(
    Uri origin, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final io = HttpClient()..connectionTimeout = timeout;
    if (DesktopApiClient.isLoopbackHost(origin.host)) {
      io.findProxy = (_) => 'DIRECT';
    }
    try {
      final req = await io
          .getUrl(origin.resolve('/api/auth/status'))
          .timeout(timeout);
      req.followRedirects = false;
      final res = await req.close().timeout(timeout);
      if (res.statusCode != 200) return false;
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      final data = jsonDecode(body);
      return data is Map &&
          data['initialized'] is bool &&
          data['authenticated'] is bool;
    } catch (_) {
      return false;
    } finally {
      io.close(force: true);
    }
  }

  /// Resolves the writable `BILLDESK_DATA` path for local startup.
  Future<String> resolveDataDir({
    required String backendDir,
    required bool bundled,
  }) async {
    final explicit = Platform.environment['BILLDESK_DATA']?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return p.normalize(explicit);
    }
    if (bundled) {
      final support = await getApplicationSupportDirectory();
      return p.join(support.path, 'billdesk-workspace');
    }
    return p.join(backendDir, 'data');
  }

  /// Reads `bootstrap.token` ONLY from the exact data directory owned by this app's managed child.
  ///
  /// External reused services and remote workspaces must follow standard manual setup.
  Future<String?> readLocalBootstrapToken() async {
    if (!canAutoReadBootstrapToken) return null;
    final file = File(p.join(_layout!.dataDir, 'bootstrap.token'));
    if (!await file.exists()) return null;
    try {
      final value = (await file.readAsString()).trim();
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  /// Switches to another workspace origin, shutting down a managed child only if owned by us.
  Future<void> switchOrigin(Uri nextOrigin) async {
    final normalized = parseWorkspaceOrigin(nextOrigin.toString());
    if (_inFlightEnsure != null) {
      try {
        await _inFlightEnsure;
      } catch (_) {}
    }
    if (normalized == _targetOrigin &&
        _ownership == BackendOwnership.managedChild &&
        _child != null) {
      return;
    }
    await shutdown();
    _targetOrigin = normalized;
    _ownership = BackendOwnership.none;
    _layout = null;
  }

  /// Connects to an existing workspace or launches the bundled/local Python backend.
  ///
  /// Repeated calls while a managed child is already running preserve `managedChild` ownership
  /// instead of downgrading it to `externalReused`.
  Future<void> ensureRunning({void Function(String status)? onProgress}) {
    if (_inFlightEnsure != null) {
      return _inFlightEnsure!;
    }
    return _inFlightEnsure = _ensureRunningInternal(
      onProgress: onProgress,
    ).whenComplete(() => _inFlightEnsure = null);
  }

  Future<void> _ensureRunningInternal({
    void Function(String status)? onProgress,
  }) async {
    if (_disposed) return;
    onProgress?.call(tr('Connecting to ledger…'));

    // Preserve managed ownership on repeated ensureRunning calls.
    if (_ownership == BackendOwnership.managedChild && _child != null) {
      if (await probeBilldesk(_targetOrigin)) {
        return;
      }
      await shutdown();
    }

    if (await probeBilldesk(_targetOrigin)) {
      _ownership = isLocalTarget
          ? BackendOwnership.externalReused
          : BackendOwnership.remoteOffice;
      _layout = null;
      return;
    }

    if (!isLocalTarget) {
      throw DesktopApiException(
        0,
        tr('Cannot connect to {0}. Check the service, URL and certificate.', [
          _targetOrigin.toString(),
        ]),
      );
    }

    if (Platform.environment['BILLDESK_AUTOSTART']?.trim() == '0') {
      throw DesktopApiException(
        0,
        tr('No Billdesk service at {0}. Automatic startup is disabled.', [
          _targetOrigin.toString(),
        ]),
      );
    }

    final discovered = BackendDiscovery.findBackendDir();
    if (discovered == null) {
      throw DesktopApiException(
        0,
        tr(
          'Local backend missing (serve.py). Reinstall Billdesk or set BILLDESK_BACKEND_DIR.',
        ),
      );
    }

    final python = BackendDiscovery.findPythonExecutable(
      backendDir: discovered.path,
      bundled: discovered.bundled,
    );
    if (python == null) {
      throw DesktopApiException(
        0,
        discovered.bundled
            ? tr(
                'The Python runtime (runtime/bin/python3) is missing. Reinstall Billdesk.',
              )
            : tr(
                'Python 3.11 and dependencies are required. Install them in {0} or set BILLDESK_PYTHON.',
                [discovered.path],
              ),
      );
    }

    final dataDir = await resolveDataDir(
      backendDir: discovered.path,
      bundled: discovered.bundled,
    );
    await Directory(dataDir).create(recursive: true);

    final cacheDir = p.join(dataDir, '.cache');
    await Directory(cacheDir).create(recursive: true);

    final modelsDir = BackendDiscovery.findModelsDir(
      backendDir: discovered.path,
      dataDir: dataDir,
    );

    _layout = LocalBackendLayout(
      backendDir: discovered.path,
      pythonExecutable: python,
      dataDir: dataDir,
      modelsDir: modelsDir,
      isBundled: discovered.bundled,
    );

    onProgress?.call(tr('Opening local ledger…'));
    _recentLogs.clear();

    final webPort = _targetOrigin.port;
    final defaultDevicePort = webPort == 8876 ? 8877 : webPort + 1;
    final devicePort =
        int.tryParse(
          Platform.environment['BILLDESK_DEVICE_PORT']?.trim() ?? '',
        ) ??
        defaultDevicePort;

    final env = Map<String, String>.from(Platform.environment);
    env['BILLDESK_DATA'] = dataDir;
    env['BILLDESK_WEB_PORT'] = '$webPort';
    env['BILLDESK_DEVICE_PORT'] = '$devicePort';
    env['PYTHONUNBUFFERED'] = '1';
    // Prevent Python or OCR libraries from writing `.pyc` or cache files into the sealed `.app` bundle.
    env['PYTHONDONTWRITEBYTECODE'] = '1';
    env['PYTHONNOUSERSITE'] = '1';
    env['XDG_CACHE_HOME'] = cacheDir;
    env['PADDLE_PDX_CACHE_HOME'] = p.join(cacheDir, 'paddlex');
    env['MPLCONFIGDIR'] = p.join(cacheDir, 'matplotlib');
    if (modelsDir != null) {
      env['BILLDESK_MODELS'] = modelsDir;
    }

    late final Process proc;
    try {
      proc = await Process.start(
        python,
        ['-B', 'serve.py'],
        workingDirectory: discovered.path,
        environment: env,
      );
    } on ProcessException catch (err) {
      throw DesktopApiException(
        0,
        tr('Local service failed to start: {0}', [err.message]),
      );
    }

    _child = proc;
    _ownership = BackendOwnership.managedChild;

    void recordLine(String line) {
      final cleaned = line.trimRight();
      if (cleaned.isEmpty) return;
      _recentLogs.add(cleaned);
      if (_recentLogs.length > 40) {
        _recentLogs.removeAt(0);
      }
    }

    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(recordLine, onError: (_) {});
    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(recordLine, onError: (_) {});

    int? earlyExitCode;
    unawaited(
      proc.exitCode.then((code) {
        earlyExitCode = code;
        if (_child == proc) {
          _child = null;
          if (_ownership == BackendOwnership.managedChild) {
            _ownership = BackendOwnership.none;
          }
        }
      }),
    );

    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (DateTime.now().isBefore(deadline)) {
      if (earlyExitCode != null) {
        final tail = _recentLogs.isEmpty
            ? tr('Exit code {0}', [earlyExitCode])
            : _recentLogs.reversed.take(4).toList().reversed.join('\n');
        throw DesktopApiException(
          0,
          tr('Local service exited immediately:\n{0}', [tail]),
        );
      }
      if (await probeBilldesk(
        _targetOrigin,
        timeout: const Duration(seconds: 1),
      )) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 220));
    }

    await shutdown();
    final tail = _recentLogs.isEmpty
        ? tr('Check ports {0} / {1} and the Python dependencies.', [
            webPort,
            devicePort,
          ])
        : _recentLogs.reversed.take(4).toList().reversed.join('\n');
    throw DesktopApiException(
      0,
      tr('Local service was not ready within 25 seconds:\n{0}', [tail]),
    );
  }

  /// Stops ONLY a child backend spawned by this app instance.
  ///
  /// Never kills an externally started service (`externalReused`) or remote server.
  Future<void> shutdown() async {
    final proc = _child;
    final owned = _ownership == BackendOwnership.managedChild;
    _child = null;
    if (!owned || proc == null) {
      if (!owned) {
        _ownership = BackendOwnership.none;
      }
      return;
    }
    _ownership = BackendOwnership.none;
    try {
      proc.kill(ProcessSignal.sigterm);
      await proc.exitCode.timeout(const Duration(seconds: 6));
    } catch (_) {
      try {
        proc.kill(ProcessSignal.sigkill);
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        // Process already exited.
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await shutdown();
  }
}
