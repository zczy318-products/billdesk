import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as ed;
import 'package:path/path.dart' as p;

import '../l10n.dart';
import 'backend_manager.dart';

/// Current desktop delivery version (kept in sync with `pubspec.yaml`).
const String desktopAppVersion = '0.5.0';

/// Expected application bundle identifier verified against signed manifests and extracted Info.plist.
const String desktopBundleIdentifier = 'com.billdesk.qingzhang';

/// Distinguishes local-only desktop delivery from an explicitly configured update feed.
enum UpdateChannelMode { localDeliveryOnly, configuredFeed }

/// Signed release metadata returned by a local test feed or future HTTPS release feed.
class SignedUpdateRelease {
  final String version;
  final String bundleId;
  final String platform;
  final String downloadUrl;
  final String sha256Hex;
  final String signatureBase64;
  final String notes;

  const SignedUpdateRelease({
    required this.version,
    required this.bundleId,
    required this.platform,
    required this.downloadUrl,
    required this.sha256Hex,
    required this.signatureBase64,
    required this.notes,
  });

  factory SignedUpdateRelease.fromJson(Map<String, dynamic> json) =>
      SignedUpdateRelease(
        version: json['version'] as String? ?? '',
        bundleId: json['bundle_id'] as String? ?? '',
        platform: json['platform'] as String? ?? '',
        downloadUrl: json['download_url'] as String? ?? '',
        sha256Hex: (json['sha256'] as String? ?? '').toLowerCase(),
        signatureBase64: json['signature'] as String? ?? '',
        notes: json['notes'] as String? ?? '',
      );
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Optional desktop updater supporting streaming verification, ledger backup, and auto-rollback.
///
/// Local desktop builds default to [UpdateChannelMode.localDeliveryOnly] with no online feed.
/// Setting `BILLDESK_UPDATE_FEED_URL` and `BILLDESK_UPDATE_PUBLIC_KEY` enables local rehearsal
/// against an isolated test feed and disposable Ed25519 test keypair.
class DesktopUpdater {
  static const int maxArchiveBytes = 2 * 1024 * 1024 * 1024; // 2 GiB cap

  final String currentVersion;
  final String expectedBundleId;
  final String expectedPlatform;
  final Uri? feedUrl;
  final String? publicKeyBase64;

  const DesktopUpdater({
    this.currentVersion = desktopAppVersion,
    this.expectedBundleId = desktopBundleIdentifier,
    this.expectedPlatform = 'macos-arm64',
    this.feedUrl,
    this.publicKeyBase64,
  });

  static String currentPlatformTag() {
    if (Platform.isMacOS) return 'macos-arm64';
    if (Platform.isWindows) return 'windows-x64';
    if (Platform.isLinux) return 'linux-x64';
    return 'unknown';
  }

  /// Reads a string key from a macOS `.app`'s `Contents/Info.plist`.
  static String? readPlistString(String appPath, String key) {
    final plist = File(p.join(appPath, 'Contents', 'Info.plist'));
    if (!plist.existsSync()) return null;
    try {
      final content = plist.readAsStringSync();
      final match = RegExp(
        '<key>${RegExp.escape(key)}</key>\\s*<string>([^<]+)</string>',
      ).firstMatch(content);
      final found = match?.group(1)?.trim() ?? '';
      return found.isEmpty ? null : found;
    } catch (_) {
      return null;
    }
  }

  /// Reads `CFBundleShortVersionString` from an enclosing macOS `.app` bundle if present.
  static String resolveCurrentVersion([String? resolvedExecutable]) {
    final appPath = currentMacOsAppBundlePath(resolvedExecutable);
    if (appPath != null) {
      final found = readPlistString(appPath, 'CFBundleShortVersionString');
      if (found != null) return found;
    }
    return desktopAppVersion;
  }

  factory DesktopUpdater.fromEnvironment({
    Map<String, String>? environment,
    String? currentVersion,
  }) {
    final version = currentVersion ?? resolveCurrentVersion();
    final env = environment ?? Platform.environment;
    final rawUrl = env['BILLDESK_UPDATE_FEED_URL']?.trim() ?? '';
    final rawKey = env['BILLDESK_UPDATE_PUBLIC_KEY']?.trim() ?? '';
    final parsed = rawUrl.isEmpty ? null : Uri.tryParse(rawUrl);
    final validUrl =
        parsed != null &&
        (parsed.scheme == 'https' ||
            (parsed.scheme == 'http' &&
                (parsed.host == '127.0.0.1' || parsed.host == 'localhost')));
    if (!validUrl || rawKey.isEmpty) {
      return DesktopUpdater(
        currentVersion: version,
        expectedPlatform: currentPlatformTag(),
      );
    }
    return DesktopUpdater(
      currentVersion: version,
      expectedPlatform: currentPlatformTag(),
      feedUrl: parsed,
      publicKeyBase64: rawKey,
    );
  }

  UpdateChannelMode get mode => (feedUrl != null && publicKeyBase64 != null)
      ? UpdateChannelMode.configuredFeed
      : UpdateChannelMode.localDeliveryOnly;

  String get statusLabel => mode == UpdateChannelMode.localDeliveryOnly
      ? tr('Local build v{0} (online update feed disabled)', [currentVersion])
      : tr('Connected to test update feed ({0}:{1})', [
          feedUrl!.host,
          feedUrl!.port,
        ]);

  /// Canonical message covered by the Ed25519 release signature, binding identity, platform, version, and hash.
  static List<int> canonicalPayload({
    required String bundleId,
    required String platform,
    required String version,
    required String sha256Hex,
  }) => utf8.encode(
    'billdesk-update-v1\n$bundleId\n$platform\n$version\n${sha256Hex.toLowerCase()}\n',
  );

  /// Verifies an Ed25519 signature over the canonical update metadata and SHA-256 digest.
  static Future<bool> verifyDigestSignature({
    required String actualSha256Hex,
    required String expectedSha256Hex,
    required String bundleId,
    required String platform,
    required String version,
    required String signatureBase64,
    required String publicKeyBase64,
  }) async {
    if (actualSha256Hex.toLowerCase() != expectedSha256Hex.toLowerCase()) {
      return false;
    }
    try {
      final pubBytes = base64Decode(publicKeyBase64.trim());
      final sigBytes = base64Decode(signatureBase64.trim());
      if (pubBytes.length != 32 || sigBytes.length != 64) {
        return false;
      }
      final algorithm = ed.Ed25519();
      final publicKey = ed.SimplePublicKey(
        pubBytes,
        type: ed.KeyPairType.ed25519,
      );
      final signature = ed.Signature(sigBytes, publicKey: publicKey);
      return await algorithm.verify(
        canonicalPayload(
          bundleId: bundleId,
          platform: platform,
          version: version,
          sha256Hex: actualSha256Hex,
        ),
        signature: signature,
      );
    } catch (_) {
      return false;
    }
  }

  /// Convenience helper for verifying in-memory bytes (used in unit tests).
  static Future<bool> verifyPackageSignature({
    required List<int> packageBytes,
    required String bundleId,
    required String platform,
    required String version,
    required String expectedSha256Hex,
    required String signatureBase64,
    required String publicKeyBase64,
  }) => verifyDigestSignature(
    actualSha256Hex: sha256.convert(packageBytes).toString().toLowerCase(),
    expectedSha256Hex: expectedSha256Hex,
    bundleId: bundleId,
    platform: platform,
    version: version,
    signatureBase64: signatureBase64,
    publicKeyBase64: publicKeyBase64,
  );

  static bool isNewerVersion(String candidate, String current) {
    List<int> parse(String v) => v
        .split('+')[0]
        .split('-')
        .first
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
    final a = parse(candidate);
    final b = parse(current);
    final len = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < len; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av != bv) return av > bv;
    }
    return false;
  }

  /// Ensures self-update only runs when this app safely owns and maintains the local workbench.
  String? maintenanceBlockReason(
    DesktopBackendManager backend, {
    String? targetAppBundlePath,
  }) {
    if (!Platform.isMacOS) {
      return tr(
        'Automatic replacement is currently available only for local macOS builds.',
      );
    }
    final appPath = targetAppBundlePath ?? currentMacOsAppBundlePath();
    if (appPath == null || !Directory(appPath).existsSync()) {
      return tr(
        'The app is not running from an .app bundle and cannot be updated in place.',
      );
    }
    if (backend.ownership != BackendOwnership.managedChild ||
        backend.layout == null) {
      return tr(
        'The connected workbench is running externally or remotely. To update the local service safely, stop the external service and reopen the app in standalone mode first.',
      );
    }
    return null;
  }

  /// Fetches the configured feed and returns a release if newer and matching bundle identity.
  Future<SignedUpdateRelease?> checkForUpdate() async {
    if (mode != UpdateChannelMode.configuredFeed) {
      throw FormatException(
        tr('No online release feed is configured for this local build.'),
      );
    }
    final io = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    if (feedUrl!.host == '127.0.0.1' || feedUrl!.host == 'localhost') {
      io.findProxy = (_) => 'DIRECT';
    }
    try {
      final req = await io
          .getUrl(feedUrl!)
          .timeout(const Duration(seconds: 10));
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        throw FormatException(
          tr('Failed to read update feed (HTTP {0})', [res.statusCode]),
        );
      }
      final body = await res.transform(utf8.decoder).join();
      final release = SignedUpdateRelease.fromJson(
        jsonDecode(body) as Map<String, dynamic>,
      );
      if (release.version.isEmpty ||
          release.bundleId.isEmpty ||
          release.platform.isEmpty ||
          release.downloadUrl.isEmpty ||
          release.sha256Hex.isEmpty ||
          release.signatureBase64.isEmpty) {
        throw FormatException(
          tr(
            'The update manifest is missing required version, package identity or signature fields.',
          ),
        );
      }
      if (release.bundleId != expectedBundleId) {
        throw FormatException(
          tr(
            'Update rejected. Package identity mismatch (expected {0}, received {1}).',
            [expectedBundleId, release.bundleId],
          ),
        );
      }
      if (release.platform != expectedPlatform) {
        throw FormatException(
          tr(
            'Update rejected. Platform mismatch (expected {0}, received {1}).',
            [expectedPlatform, release.platform],
          ),
        );
      }
      return isNewerVersion(release.version, currentVersion) ? release : null;
    } finally {
      io.close(force: true);
    }
  }

  /// Streams a release archive directly to disk while hashing, then verifies Ed25519 signature.
  Future<File> downloadAndVerify(
    SignedUpdateRelease release, {
    void Function(String progress)? onProgress,
  }) async {
    if (mode != UpdateChannelMode.configuredFeed) {
      throw FormatException(
        tr('No update public key configured. Cannot verify the package.'),
      );
    }
    if (release.bundleId != expectedBundleId ||
        release.platform != expectedPlatform) {
      throw FormatException(
        tr(
          'Download rejected. The package identity or platform in the update manifest does not match.',
        ),
      );
    }

    final downloadUri = feedUrl!.resolve(release.downloadUrl);
    final stage = await Directory.systemTemp.createTemp('billdesk-update-');
    final archive = File(
      p.join(stage.path, 'update-${release.version}.tar.gz'),
    );

    final io = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    if (downloadUri.host == '127.0.0.1' || downloadUri.host == 'localhost') {
      io.findProxy = (_) => 'DIRECT';
    }
    try {
      onProgress?.call(tr('Downloading the update package…'));
      final req = await io
          .getUrl(downloadUri)
          .timeout(const Duration(seconds: 15));
      final res = await req.close().timeout(const Duration(seconds: 180));
      if (res.statusCode != 200) {
        throw FormatException(
          tr('Failed to download update package (HTTP {0})', [res.statusCode]),
        );
      }

      final digestSink = _DigestSink();
      final hashInput = sha256.startChunkedConversion(digestSink);
      final fileSink = archive.openWrite();
      var totalBytes = 0;
      try {
        await for (final chunk in res) {
          totalBytes += chunk.length;
          if (totalBytes > maxArchiveBytes) {
            throw FormatException(
              tr(
                'Download stopped. The update package exceeds the maximum size.',
              ),
            );
          }
          hashInput.add(chunk);
          fileSink.add(chunk);
        }
        await fileSink.flush();
      } finally {
        await fileSink.close();
        hashInput.close();
      }

      onProgress?.call(tr('Verifying the SHA-256 hash and Ed25519 signature…'));
      final actualHash = digestSink.value?.toString().toLowerCase() ?? '';
      final ok = await verifyDigestSignature(
        actualSha256Hex: actualHash,
        expectedSha256Hex: release.sha256Hex,
        bundleId: release.bundleId,
        platform: release.platform,
        version: release.version,
        signatureBase64: release.signatureBase64,
        publicKeyBase64: publicKeyBase64!,
      );
      if (!ok) {
        await stage.delete(recursive: true);
        throw FormatException(
          tr(
            'Installation rejected. Package hash or Ed25519 signature verification failed.',
          ),
        );
      }
      return archive;
    } catch (_) {
      if (await stage.exists()) {
        await stage.delete(recursive: true);
      }
      rethrow;
    } finally {
      io.close(force: true);
    }
  }

  /// Extracts a verified archive and validates bundle identity, version, executable, and codesign seal.
  Future<Directory> extractAndValidateMacOsBundle({
    required File verifiedArchive,
    required SignedUpdateRelease release,
  }) async {
    final extractDir = await Directory(
      p.join(verifiedArchive.parent.path, 'extracted'),
    ).create(recursive: true);
    final untar = await Process.run('tar', [
      '-xzf',
      verifiedArchive.path,
      '-C',
      extractDir.path,
    ]);
    if (untar.exitCode != 0) {
      throw FormatException(
        tr('Failed to extract update package: {0}', [untar.stderr]),
      );
    }
    final stagedApps = extractDir
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.endsWith('.app'))
        .toList();
    if (stagedApps.length != 1) {
      throw FormatException(
        tr('The update package must contain exactly one .app bundle.'),
      );
    }
    final stagedApp = stagedApps.single;
    final bundleId = readPlistString(stagedApp.path, 'CFBundleIdentifier');
    final bundleVersion = readPlistString(
      stagedApp.path,
      'CFBundleShortVersionString',
    );
    if (bundleId != expectedBundleId) {
      throw FormatException(
        tr(
          'Installation rejected. App identifier mismatch (expected {0}, found {1}).',
          [expectedBundleId, bundleId ?? tr('empty')],
        ),
      );
    }
    if (bundleVersion != release.version) {
      throw FormatException(
        tr(
          'Installation rejected. The version in the signed manifest ({0}) differs from the package version ({1}).',
          [release.version, bundleVersion ?? tr('empty')],
        ),
      );
    }
    final executable = File(
      p.join(stagedApp.path, 'Contents', 'MacOS', 'Billdesk'),
    );
    if (!executable.existsSync()) {
      throw FormatException(
        tr(
          'The update package is missing the executable Contents/MacOS/Billdesk.',
        ),
      );
    }

    final verifySeal = await Process.run('codesign', [
      '--verify',
      '--deep',
      '--strict',
      stagedApp.path,
    ]);
    if (verifySeal.exitCode != 0) {
      throw FormatException(
        tr(
          'Installation rejected. Package signature integrity check failed: {0}',
          [verifySeal.stderr],
        ),
      );
    }
    return stagedApp;
  }

  /// Resolves the enclosing `.app` bundle path when running inside a packaged macOS app.
  static String? currentMacOsAppBundlePath([String? resolvedExecutable]) {
    if (!Platform.isMacOS) return null;
    final exe = p.normalize(resolvedExecutable ?? Platform.resolvedExecutable);
    final marker =
        '.app${p.separator}Contents${p.separator}MacOS${p.separator}';
    final idx = exe.indexOf(marker);
    if (idx <= 0) return null;
    return exe.substring(0, idx + 4);
  }

  /// Executes the full transactional local upgrade:
  /// 1. Check maintenance safety gate (owned local managed backend only)
  /// 2. Stream-download & verify SHA-256 + Ed25519 signature
  /// 3. Extract & verify bundle identity, version, and codesign seal
  /// 4. Quiesce & shut down managed backend (flushing SQLite WAL)
  /// 5. Spawn detached watchdog that snapshots ledger+pairing state, swaps `.app` while
  ///    retaining the old bundle, launches new `.app`, verifies real backend readiness,
  ///    and automatically rolls back BOTH `.app` and data snapshot if startup fails.
  Future<void> performSafeMacOsUpdate({
    required SignedUpdateRelease release,
    required DesktopBackendManager backend,
    required Future<void> Function() beforeExit,
    void Function(String progress)? onProgress,
    String? targetAppBundlePath,
    String? resultFilePath,
    int healthTimeoutSeconds = 30,
  }) async {
    final blocked = maintenanceBlockReason(
      backend,
      targetAppBundlePath: targetAppBundlePath,
    );
    if (blocked != null) {
      throw FormatException(blocked);
    }

    final appPath = targetAppBundlePath ?? currentMacOsAppBundlePath()!;
    final layout = backend.layout!;
    final dataDir = layout.dataDir;
    final webPort = backend.targetOrigin.port;
    final devicePort =
        int.tryParse(
          Platform.environment['BILLDESK_DEVICE_PORT']?.trim() ?? '',
        ) ??
        (webPort == 8876 ? 8877 : webPort + 1);
    final oldBackendPid = backend.managedPid ?? 0;

    final verifiedArchive = await downloadAndVerify(
      release,
      onProgress: onProgress,
    );
    onProgress?.call(tr('Verifying package identity and signature seal…'));
    final stagedApp = await extractAndValidateMacOsBundle(
      verifiedArchive: verifiedArchive,
      release: release,
    );

    final stamp = DateTime.now().millisecondsSinceEpoch;
    final backupDataPath = '$dataDir.pre-update-${release.version}-$stamp';
    final effectiveResultFile =
        resultFilePath ??
        Platform.environment['BILLDESK_UPDATE_RESULT_FILE']?.trim() ??
        p.join(dataDir, '.last-update-result.json');

    final helper = File(
      p.join(verifiedArchive.parent.path, 'transactional_update.sh'),
    );
    await helper.writeAsString(r'''#!/bin/sh
set -eu

OLD_APP_PID="$1"
OLD_BACKEND_PID="$2"
TARGET_APP="$3"
STAGED_APP="$4"
DATA_DIR="$5"
BACKUP_DATA="$6"
WEB_PORT="$7"
DEVICE_PORT="$8"
RESULT_FILE="$9"
HEALTH_TIMEOUT="${10}"
STAGE_ROOT="${11}"

BACKUP_APP="${TARGET_APP}.prev-$$"
FAILED_APP="${TARGET_APP}.failed-$$"
FAILED_DATA="${DATA_DIR}.failed-$$"
RESTORE_DATA="${DATA_DIR}.restore-$$"
READONLY_FLAG="${DATA_DIR}/.maintenance-readonly"

write_result() {
  _status="$1"
  _pid="$2"
  _detail="$3"
  printf '{"status":"%s","pid":%s,"detail":"%s","backup_data":"%s"}\n' \
    "$_status" "$_pid" "$_detail" "$BACKUP_DATA" > "$RESULT_FILE.tmp"
  mv "$RESULT_FILE.tmp" "$RESULT_FILE"
}

wait_pid_exit() {
  _p="$1"
  _limit="$2"
  if [ -z "$_p" ] || [ "$_p" -le 0 ] 2>/dev/null; then
    return 0
  fi
  _i=0
  while kill -0 "$_p" 2>/dev/null; do
    if [ "$_i" -ge "$_limit" ]; then
      kill -9 "$_p" 2>/dev/null || true
      break
    fi
    sleep 0.2
    _i=$((_i + 1))
  done
}

probe_backend() {
  _body=$(curl -fsS --noproxy '*' --max-time 1 "http://127.0.0.1:${WEB_PORT}/api/auth/status" 2>/dev/null || true)
  case "$_body" in
    *'"initialized":'*'"authenticated":'*) return 0 ;;
    *) return 1 ;;
  esac
}

launch_app() {
  BILLDESK_DATA="$DATA_DIR" \
  BILLDESK_WEB_PORT="$WEB_PORT" \
  BILLDESK_DEVICE_PORT="$DEVICE_PORT" \
  BILLDESK_UPDATE_AUTO_APPLY="0" \
  "$TARGET_APP/Contents/MacOS/Billdesk" >/dev/null 2>&1 &
  LAUNCHED_PID=$!
}

# 1. Wait for old app and its managed backend to finish quiescing writes and exit.
wait_pid_exit "$OLD_APP_PID" 50
wait_pid_exit "$OLD_BACKEND_PID" 50

# 2. Snapshot ledger SQLite + pairing cert/key on the same volume before touching the bundle.
rm -rf "$BACKUP_DATA"
cp -a "$DATA_DIR" "$BACKUP_DATA"

# 3. Engage read-only maintenance sentinel on BOTH listeners so no write can be acknowledged
#    and lost during the replacement startup health-probe window.
printf 'updating\n' > "$READONLY_FLAG"

# 4. Swap bundles while keeping the previous .app intact for automatic rollback.
mv "$TARGET_APP" "$BACKUP_APP"
if ! mv "$STAGED_APP" "$TARGET_APP"; then
  mv "$BACKUP_APP" "$TARGET_APP"
  rm -f "$READONLY_FLAG"
  write_result "rolled_back" "0" "swap_failed"
  exit 1
fi

# 5. Launch the new .app and verify BOTH app liveness and real backend readiness.
launch_app
NEW_PID="$LAUNCHED_PID"

READY=0
ELAPSED=0
MAX_STEPS=$((HEALTH_TIMEOUT * 4))
while [ "$ELAPSED" -lt "$MAX_STEPS" ]; do
  if ! kill -0 "$NEW_PID" 2>/dev/null; then
    READY=0
    break
  fi
  if probe_backend; then
    # Confirm stability briefly so immediate post-ready crashes still trigger rollback.
    sleep 1.2
    if kill -0 "$NEW_PID" 2>/dev/null && probe_backend; then
      READY=1
    fi
    break
  fi
  sleep 0.25
  ELAPSED=$((ELAPSED + 1))
done

if [ "$READY" -eq 1 ]; then
  # Reopen writes ONLY after the replacement bundle and backend are confirmed healthy.
  rm -f "$READONLY_FLAG"
  rm -rf "$BACKUP_APP"
  rm -rf "$STAGE_ROOT"
  write_result "committed" "$NEW_PID" "new_version_ready"
  exit 0
fi

# 6. Startup failed: stop replacement app/backend, restore old .app and restore data
#    non-destructively via same-volume staging before reopening writes.
kill -15 "$NEW_PID" 2>/dev/null || true
wait_pid_exit "$NEW_PID" 25

rm -rf "$FAILED_APP"
mv "$TARGET_APP" "$FAILED_APP" 2>/dev/null || true
mv "$BACKUP_APP" "$TARGET_APP"
rm -rf "$FAILED_APP"

rm -rf "$RESTORE_DATA" "$FAILED_DATA"
cp -a "$BACKUP_DATA" "$RESTORE_DATA"
printf 'restoring\n' > "$RESTORE_DATA/.maintenance-readonly"
mv "$DATA_DIR" "$FAILED_DATA"
if ! mv "$RESTORE_DATA" "$DATA_DIR"; then
  mv "$FAILED_DATA" "$DATA_DIR" 2>/dev/null || true
  write_result "rollback_failed" "0" "data_restore_swap_failed"
  exit 1
fi

# 7. Relaunch restored previous .app and confirm its backend is genuinely healthy before
#    reopening writes. Report rollback_failed if recovery does not come up healthy.
launch_app
RESTORED_PID="$LAUNCHED_PID"
RESTORED_READY=0
RESTORE_ELAPSED=0
while [ "$RESTORE_ELAPSED" -lt "$MAX_STEPS" ]; do
  if ! kill -0 "$RESTORED_PID" 2>/dev/null; then
    RESTORED_READY=0
    break
  fi
  if probe_backend; then
    sleep 1.0
    if kill -0 "$RESTORED_PID" 2>/dev/null && probe_backend; then
      RESTORED_READY=1
    fi
    break
  fi
  sleep 0.25
  RESTORE_ELAPSED=$((RESTORE_ELAPSED + 1))
done

rm -rf "$STAGE_ROOT"
if [ "$RESTORED_READY" -eq 1 ]; then
  rm -f "$READONLY_FLAG"
  rm -rf "$FAILED_DATA"
  write_result "rolled_back" "$RESTORED_PID" "new_version_failed_health_check"
  exit 0
fi

write_result "rollback_failed" "$RESTORED_PID" "restored_version_failed_health_check"
exit 1
''');
    await Process.run('chmod', ['700', helper.path]);

    onProgress?.call(
      tr(
        'Waiting for writes to finish and backing up the ledger before restarting to update…',
      ),
    );
    await beforeExit();

    await Process.start('/bin/sh', [
      helper.path,
      '$pid',
      '$oldBackendPid',
      appPath,
      stagedApp.path,
      dataDir,
      backupDataPath,
      '$webPort',
      '$devicePort',
      effectiveResultFile,
      '$healthTimeoutSeconds',
      verifiedArchive.parent.path,
    ], mode: ProcessStartMode.detached);
    exit(0);
  }
}
