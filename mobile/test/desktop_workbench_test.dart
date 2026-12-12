import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_auth.dart';
import 'package:billdesk_mobile/desktop/desktop_platform.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as ed;
import 'package:excel/excel.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Lightweight local HTTP test double implementing Billdesk member auth and ledger APIs.
class _FakeWorkspaceServer {
  late final HttpServer server;
  final String validSession = 'desktop-member-session-token';
  String role = 'admin';
  bool initialized = true;
  final List<Map<String, dynamic>> docs = [];
  int nextId = 1;
  bool aliyunConnected = false;
  final List<Map<String, String>> monthlyQueries = [];

  Uri get origin => Uri(scheme: 'http', host: '127.0.0.1', port: server.port);

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  bool _isAuthed(HttpRequest req) {
    final cookie = req.headers.value('cookie') ?? '';
    return cookie.contains('billdesk_session=$validSession');
  }

  Future<void> _json(HttpResponse res, Object? body, {int status = 200}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method;

    if (method == 'GET' && path == '/api/auth/status') {
      final authed = _isAuthed(req);
      await _json(req.response, {
        'initialized': initialized,
        'authenticated': authed,
        'user': authed
            ? {'id': 1, 'email': 'finance@ledger.example.test', 'role': role}
            : null,
        'workspace': authed
            ? {'domain': 'ledger.example.test', 'web_origin': origin.toString()}
            : null,
      });
      return;
    }

    if (method == 'POST' && path == '/api/auth/login') {
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Map<String, dynamic>;
      if (body['password'] != 'correct-password-123') {
        await _json(req.response, {'detail': '企业邮箱或密码不正确'}, status: 401);
        return;
      }
      req.response.headers.add(
        'set-cookie',
        'billdesk_session=$validSession; HttpOnly; SameSite=Lax; Path=/',
      );
      await _json(req.response, {
        'user': {'id': 1, 'email': body['email'], 'role': role},
        'workspace': {
          'domain': 'ledger.example.test',
          'web_origin': origin.toString(),
        },
      });
      return;
    }

    if (method == 'POST' && path == '/api/auth/logout') {
      req.response.headers.add(
        'set-cookie',
        'billdesk_session=; Max-Age=0; HttpOnly; Path=/',
      );
      await _json(req.response, {'ok': true});
      return;
    }

    if (!_isAuthed(req)) {
      await _json(req.response, {'detail': '请先登录工作区'}, status: 401);
      return;
    }

    if (method == 'GET' && path == '/api/docs') {
      await _json(req.response, docs);
      return;
    }

    if (method == 'POST' && path == '/api/import') {
      // Drain multipart payload and register a parsed reviewable document.
      await req.drain<void>();
      final id = nextId++;
      final isPdf = id == 1;
      docs.insert(0, {
        'id': id,
        'digest': id.toString().padLeft(64, '0'),
        'name': isPdf ? 'office.pdf' : 'freight.png',
        'kind': isPdf ? 'application/pdf' : 'image/png',
        'created': '2026-12-06T12:00:00+08:00',
        'status': 'review',
        'fields': {
          'supplier': isPdf ? '晨光办公用品有限公司' : '顺丰速运',
          'date': '2026-12-01',
          'number': isPdf ? 'INV-2026-001' : 'SF-2026-002',
          'item': isPdf ? '复印纸与办公耗材' : '国内运输服务',
          'category': isPdf ? '办公采购' : '物流运输',
          'total': isPdf ? '1280.00' : '860.50',
          'tax': isPdf ? '147.26' : '71.05',
        },
        'source': isPdf ? 'PDF 文本' : 'PaddleOCR',
        'pages': 1,
        'detail': '',
        'revision': 1,
        'approved': '',
        'origin': '网页导入',
        'raw': '模拟识别原文',
        'history': [
          {'stamp': '2026-12-06T12:00:00+08:00', 'action': '导入单据'},
        ],
        'periods': <String, String>{},
      });
      await _json(req.response, {'id': id, 'name': docs.first['name']});
      return;
    }

    final detailMatch = RegExp(r'^/api/docs/(\d+)/detail$').firstMatch(path);
    if (method == 'GET' && detailMatch != null) {
      final id = int.parse(detailMatch.group(1)!);
      final doc = docs.firstWhere((d) => d['id'] == id);
      await _json(req.response, doc);
      return;
    }

    final pageMatch = RegExp(
      r'^/api/docs/(\d+)/(page/1|original)$',
    ).firstMatch(path);
    if (method == 'GET' && pageMatch != null) {
      // Valid 1x1 transparent PNG
      final png1x1 = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2S0AAAAASUVORK5CYII=',
      );
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType('image', 'png');
      req.response.add(png1x1);
      await req.response.close();
      return;
    }

    final reviewMatch = RegExp(r'^/api/docs/(\d+)/review$').firstMatch(path);
    if (method == 'POST' && reviewMatch != null) {
      final id = int.parse(reviewMatch.group(1)!);
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Map<String, dynamic>;
      final doc = docs.firstWhere((d) => d['id'] == id);
      doc['fields'] = Map<String, String>.from(body['fields'] as Map);
      doc['revision'] = (doc['revision'] as int) + 1;
      if (body['approve'] == true) {
        doc['status'] = 'approved';
        doc['approved'] = '2026-12-06T12:15:00+08:00';
      }
      await _json(req.response, {'ok': true});
      return;
    }

    if (method == 'GET' && path == '/api/export.csv') {
      final approved = docs.where((d) => d['status'] == 'approved').toList();
      if (approved.isEmpty) {
        await _json(req.response, {'detail': '请先复核至少一份单据'}, status: 409);
        return;
      }
      final f = approved.first['fields'] as Map;
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType(
        'text',
        'csv',
        charset: 'utf-8',
      );
      req.response.add(
        utf8.encode(
          '\uFEFF单据编号,日期,供应商\n${f['number']},${f['date']},${f['supplier']}\n',
        ),
      );
      await req.response.close();
      return;
    }

    if (method == 'GET' && path == '/api/export') {
      final approved = docs.where((d) => d['status'] == 'approved').toList();
      if (approved.isEmpty) {
        await _json(req.response, {'detail': '请先复核至少一份单据'}, status: 409);
        return;
      }
      final book = Excel.createExcel();
      book.rename('Sheet1', '已复核账单');
      final sheet = book['已复核账单'];
      sheet.appendRow(
        [
          '单据编号',
          '日期',
          '供应商',
          '商品或服务',
          '费用类别',
          '含税金额（元）',
          '税额（元）',
          '原始文件',
          '复核时间',
        ].map(TextCellValue.new).toList(),
      );
      for (final d in approved) {
        final f = d['fields'] as Map;
        sheet.appendRow([
          TextCellValue(f['number'].toString()),
          TextCellValue(f['date'].toString()),
          TextCellValue(f['supplier'].toString()),
          TextCellValue(f['item'].toString()),
          TextCellValue(f['category'].toString()),
          DoubleCellValue(double.parse(f['total'].toString())),
          DoubleCellValue(double.parse(f['tax'].toString())),
          TextCellValue(d['name'].toString()),
          TextCellValue(d['approved'].toString()),
        ]);
      }
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType(
        'application',
        'vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      req.response.add(book.encode()!);
      await req.response.close();
      return;
    }

    if (method == 'GET' && path == '/api/export/months') {
      final months =
          docs
              .where((d) => d['status'] == 'approved')
              .map(
                (d) => (d['fields'] as Map)['date'].toString().substring(0, 7),
              )
              .toSet()
              .toList()
            ..sort((a, b) => b.compareTo(a));
      await _json(req.response, {
        'invoice_date': months,
        'approved': ['2027-01'],
      });
      return;
    }

    if (method == 'GET' && path == '/api/export/monthly') {
      monthlyQueries.add(Map.of(req.uri.queryParameters));
      final book = Excel.createExcel();
      book.rename('Sheet1', '月度汇总');
      book['月度汇总'].appendRow([
        TextCellValue('月份：${req.uri.queryParameters['month']}'),
      ]);
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType(
        'application',
        'vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      req.response.add(book.encode()!);
      await req.response.close();
      return;
    }

    if (method == 'POST' && path == '/api/aliyun/open') {
      aliyunConnected = true;
      await _json(req.response, {'ok': true, 'state': 'records'});
      return;
    }

    if (method == 'GET' && path == '/api/aliyun/invoices') {
      await _json(
        req.response,
        aliyunConnected
            ? {
                'state': 'records',
                'page': 1,
                'next': false,
                'rows': [
                  {
                    'id': 'a' * 64,
                    'page': 1,
                    'number': '26312000000012345678',
                    'date': '2026-12-02',
                    'buyer': '青账测试科技有限公司',
                    'seller': '阿里云计算有限公司',
                    'amount': '399.00',
                    'status': '已开票',
                    'pdf': true,
                    'imported': null,
                  },
                ],
              }
            : {'state': 'closed', 'page': 1, 'next': false, 'rows': <Object>[]},
      );
      return;
    }

    if (method == 'POST' && path == '/api/aliyun/import') {
      await req.drain<void>();
      final id = nextId++;
      docs.insert(0, {
        'id': id,
        'digest': 'a' * 64,
        'name': '阿里云发票-26312000000012345678.pdf',
        'kind': 'application/pdf',
        'created': '2026-12-06T12:20:00+08:00',
        'status': 'review',
        'fields': {
          'supplier': '阿里云计算有限公司',
          'date': '2026-12-02',
          'number': '26312000000012345678',
          'item': '云服务费',
          'category': '技术服务',
          'total': '399.00',
          'tax': '22.58',
        },
        'source': 'PDF 文本',
        'pages': 1,
        'detail': '',
        'revision': 1,
        'approved': '',
        'origin': '阿里云发票',
        'raw': '阿里云电子发票',
        'history': <Object>[],
        'periods': <String, String>{},
      });
      await _json(req.response, [
        {'id': 'a' * 64, 'doc': id, 'result': 'imported', 'attachment': 'pdf'},
      ]);
      return;
    }

    if (method == 'GET' && path == '/api/odoo/vendor-bills') {
      final ids = req.uri.queryParametersAll['doc_id'] ?? const <String>[];
      await _json(req.response, {
        'results': [
          for (final raw in ids)
            if (int.tryParse(raw) != null)
              {
                'doc_id': int.parse(raw),
                'ok': false,
                'state': 'none',
                'remote_id': null,
                'retry': true,
                'detail': '尚未发送到 Odoo。',
              },
        ],
      });
      return;
    }

    await _json(req.response, {'detail': 'not found'}, status: 404);
  }
}

class _OfflineOfficeBackend extends DesktopBackendManager {
  _OfflineOfficeBackend()
    : super(initialOrigin: Uri.https('office.example.test'));

  @override
  Future<void> ensureRunning({void Function(String)? onProgress}) async {
    if (!isLocalTarget) throw const DesktopApiException(0, '测试工作台未启动');
    return super.ensureRunning(onProgress: onProgress);
  }
}

void main() {
  HttpOverrides? savedOverrides;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  Future<void> pumpUntilFound(
    WidgetTester tester,
    Finder finder, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (finder.evaluate().isNotEmpty) return;
    }
  }

  Future<void> settleAsync(WidgetTester tester, {int rounds = 8}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  test('workspace origin validation enforces HTTPS off loopback', () {
    expect(
      parseWorkspaceOrigin('http://127.0.0.1:8876'),
      Uri.parse('http://127.0.0.1:8876'),
    );
    expect(
      parseWorkspaceOrigin('https://ledger.example.com:8878/'),
      Uri.parse('https://ledger.example.com:8878'),
    );
    expect(
      () => parseWorkspaceOrigin('http://192.168.1.20:8876'),
      throwsFormatException,
    );
    expect(
      () => parseWorkspaceOrigin('ftp://127.0.0.1:8876'),
      throwsFormatException,
    );
  });

  test('backend discovery locates bundled macOS and Windows backend paths', () {
    final macCandidates = BackendDiscovery.bundledBackendCandidates(
      '/Applications/Billdesk.app/Contents/MacOS/Billdesk',
      isMacOS: true,
    );
    expect(
      macCandidates.first,
      '/Applications/Billdesk.app/Contents/Resources/backend',
    );
    final winCandidates = BackendDiscovery.bundledBackendCandidates(
      r'C:\Billdesk\billdesk.exe',
      isMacOS: false,
      isWindows: true,
    );
    expect(winCandidates.first, r'C:\Billdesk\backend');
  });

  test(
    'backend manager reuses already-running service without killing it on shutdown',
    () async {
      final server = _FakeWorkspaceServer();
      await server.start();
      addTearDown(server.close);

      final manager = DesktopBackendManager(initialOrigin: server.origin);
      await manager.ensureRunning();
      expect(manager.ownership, BackendOwnership.externalReused);
      expect(manager.managedPid, isNull);

      await manager.shutdown();
      // External service must still be alive after manager.shutdown().
      expect(await DesktopBackendManager.probeBilldesk(server.origin), isTrue);
    },
  );

  test(
    'updater distinguishes local delivery mode, verifies Ed25519 + bundle identity, and blocks external-service swap',
    () async {
      final localOnly = DesktopUpdater.fromEnvironment(environment: const {});
      expect(localOnly.mode, UpdateChannelMode.localDeliveryOnly);
      expect(localOnly.statusLabel, contains('本地交付'));

      final algorithm = ed.Ed25519();
      final keyPair = await algorithm.newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final payloadBytes = utf8.encode('signed-desktop-bundle-bytes');
      final digestHex = sha256.convert(payloadBytes).toString();
      final signature = await algorithm.sign(
        DesktopUpdater.canonicalPayload(
          bundleId: desktopBundleIdentifier,
          platform: 'macos-arm64',
          version: '0.4.2',
          sha256Hex: digestHex,
        ),
        keyPair: keyPair,
      );

      final ok = await DesktopUpdater.verifyPackageSignature(
        packageBytes: payloadBytes,
        bundleId: desktopBundleIdentifier,
        platform: 'macos-arm64',
        version: '0.4.2',
        expectedSha256Hex: digestHex,
        signatureBase64: base64Encode(signature.bytes),
        publicKeyBase64: base64Encode(pubKey.bytes),
      );
      expect(ok, isTrue);

      // Tampering with bytes OR bundle identity must fail closed.
      final tampered = await DesktopUpdater.verifyPackageSignature(
        packageBytes: [...payloadBytes, 0],
        bundleId: desktopBundleIdentifier,
        platform: 'macos-arm64',
        version: '0.4.2',
        expectedSha256Hex: digestHex,
        signatureBase64: base64Encode(signature.bytes),
        publicKeyBase64: base64Encode(pubKey.bytes),
      );
      expect(tampered, isFalse);

      final wrongIdentity = await DesktopUpdater.verifyPackageSignature(
        packageBytes: payloadBytes,
        bundleId: 'com.untrusted.impostor',
        platform: 'macos-arm64',
        version: '0.4.2',
        expectedSha256Hex: digestHex,
        signatureBase64: base64Encode(signature.bytes),
        publicKeyBase64: base64Encode(pubKey.bytes),
      );
      expect(wrongIdentity, isFalse);

      // Self-update must be blocked when attached to an externally reused backend.
      final server = _FakeWorkspaceServer();
      await server.start();
      addTearDown(server.close);
      final manager = DesktopBackendManager(initialOrigin: server.origin);
      await manager.ensureRunning();
      expect(manager.ownership, BackendOwnership.externalReused);
      final fakeApp = await Directory.systemTemp.createTemp('fake-bundle-');
      addTearDown(() => fakeApp.delete(recursive: true));
      final blocked = localOnly.maintenanceBlockReason(
        manager,
        targetAppBundlePath: fakeApp.path,
      );
      expect(blocked, isNotNull);
      expect(blocked, contains('外部运行'));

      expect(DesktopUpdater.isNewerVersion('0.4.2', '0.4.1'), isTrue);
      expect(DesktopUpdater.isNewerVersion('0.4.1', '0.4.1'), isFalse);
    },
  );

  test(
    'external reused backend disables bootstrap.token auto-read and packaged discovery refuses host PATH fallback',
    () async {
      final server = _FakeWorkspaceServer();
      await server.start();
      addTearDown(server.close);

      final manager = DesktopBackendManager(initialOrigin: server.origin);
      await manager.ensureRunning();
      expect(manager.ownership, BackendOwnership.externalReused);
      expect(manager.canAutoReadBootstrapToken, isFalse);
      expect(await manager.readLocalBootstrapToken(), isNull);

      final emptyBundledDir = await Directory.systemTemp.createTemp(
        'empty-bundled-',
      );
      addTearDown(() => emptyBundledDir.delete(recursive: true));
      expect(
        BackendDiscovery.findPythonExecutable(
          backendDir: emptyBundledDir.path,
          bundled: true,
          environment: {'PATH': '/usr/bin:/bin'},
        ),
        isNull,
      );
    },
  );

  test(
    'switching workspaces probes the new service after a completed startup',
    () async {
      final first = _FakeWorkspaceServer();
      final second = _FakeWorkspaceServer();
      await first.start();
      addTearDown(first.close);
      await second.start();
      addTearDown(second.close);
      final manager = DesktopBackendManager(initialOrigin: first.origin);
      addTearDown(manager.dispose);
      await manager.ensureRunning();
      await manager.switchOrigin(second.origin);
      await manager.ensureRunning();
      expect(manager.targetOrigin, second.origin);
      expect(manager.ownership, BackendOwnership.externalReused);
    },
  );

  test(
    'repeated ensureRunning preserves managedChild ownership and shutdown exits child process',
    () async {
      final tmp = await Directory.systemTemp.createTemp('billdesk-managed-');
      addTearDown(() => tmp.delete(recursive: true));
      final backendDir = Directory(p.join(tmp.path, 'backend'))..createSync();
      // Minimal stub server speaking /api/auth/status to exercise real child ownership.
      File(p.join(backendDir.path, 'app.py')).writeAsStringSync('');
      File(p.join(backendDir.path, 'serve.py')).writeAsStringSync('''
import http.server, json, os, signal, socketserver, sys
port = int(os.environ["BILLDESK_WEB_PORT"])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps({"initialized": False, "authenticated": False}).encode())
    def log_message(self, *a): pass
class S(socketserver.TCPServer):
    allow_reuse_address = True
httpd = S(("127.0.0.1", port), H)
def _stop(*_):
    raise SystemExit(0)
signal.signal(signal.SIGTERM, _stop)
httpd.serve_forever()
''');
      final portSock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final webPort = portSock.port;
      await portSock.close();

      final python =
          BackendDiscovery.findPythonExecutable(
            backendDir: backendDir.path,
            bundled: false,
          ) ??
          'python3';
      // Create a runtime/bin/python3 symlink pointing to host python inside our test fixture.
      final runtimeBin = Directory(p.join(backendDir.path, 'runtime', 'bin'))
        ..createSync(recursive: true);
      Link(p.join(runtimeBin.path, 'python3')).createSync(python);

      final dataDir = Directory(p.join(tmp.path, 'data'))..createSync();
      File(
        p.join(dataDir.path, 'bootstrap.token'),
      ).writeAsStringSync('tok-123');

      final origin = Uri(scheme: 'http', host: '127.0.0.1', port: webPort);
      final manager = DesktopBackendManager(initialOrigin: origin);

      // Run a fresh test subprocess with BILLDESK_BACKEND_DIR & BILLDESK_DATA via helper?
      // Better: directly test managedChild ownership using BackendDiscovery override by running
      // inside a child or verifying via ensureRunning when env already matches? Wait: Platform.environment
      // is immutable in Dart, so test DesktopBackendManager using a real spawned python process
      // only if BILLDESK_BACKEND_DIR is not needed — instead, verify repeated ensureRunning via
      // a live temporary backend in Directory.current? Let's set Directory.current temporarily!
      final savedCwd = Directory.current;
      Directory.current = backendDir;
      try {
        await manager.ensureRunning();
        expect(manager.ownership, BackendOwnership.managedChild);
        final firstPid = manager.managedPid;
        expect(firstPid, isNotNull);
        expect(manager.canAutoReadBootstrapToken, isTrue);

        // Calling ensureRunning a second time MUST keep managedChild ownership and same PID!
        await manager.ensureRunning();
        expect(manager.ownership, BackendOwnership.managedChild);
        expect(manager.managedPid, firstPid);

        await manager.shutdown();
        expect(manager.ownership, BackendOwnership.none);
        expect(manager.managedPid, isNull);
        expect(await DesktopBackendManager.probeBilldesk(origin), isFalse);
      } finally {
        Directory.current = savedCwd;
        await manager.shutdown();
      }
    },
  );

  test(
    'DesktopApiClient binds Set-Cookie and 401 to call-time origin so late responses cannot poison switched workspace',
    () async {
      final bothReceived = Completer<void>();
      var receivedCount = 0;
      final releaseA = Completer<void>();
      final serverA = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => serverA.close(force: true));
      serverA.listen((req) async {
        receivedCount++;
        if (receivedCount == 2 && !bothReceived.isCompleted) {
          bothReceived.complete();
        }
        await releaseA.future;
        if (req.uri.path == '/api/auth/login') {
          req.response.headers.add(
            'set-cookie',
            'billdesk_session=stale-cookie-from-A; HttpOnly; Path=/',
          );
          req.response.statusCode = 200;
          req.response.write(
            jsonEncode({
              'user': {'id': 1, 'email': 'a@example.test', 'role': 'admin'},
              'workspace': {'domain': 'example.test', 'web_origin': ''},
            }),
          );
        } else {
          req.response.statusCode = 401;
          req.response.write(jsonEncode({'detail': 'unauthorized from A'}));
        }
        await req.response.close();
      });

      final serverB = _FakeWorkspaceServer();
      await serverB.start();
      addTearDown(serverB.close);

      var unauthorizedCount = 0;
      final store = MemoryDesktopSessionStore();
      final originA = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: serverA.port,
      );
      final client = DesktopApiClient(
        baseUri: originA,
        sessionStore: store,
        onUnauthorized: (_) => unauthorizedCount++,
      );

      // Start two slow requests against Workspace A (one sets a cookie, one returns 401).
      final slowLoginA = expectLater(
        client.login(email: 'a@example.test', password: 'pw'),
        throwsA(isA<DesktopStaleWorkspaceException>()),
      );
      final slowDocsA = expectLater(
        client.listDocs(),
        throwsA(isA<DesktopStaleWorkspaceException>()),
      );
      await bothReceived.future;

      // Switch to Workspace B BEFORE Workspace A responds, and log in to Workspace B.
      await client.setBaseUri(serverB.origin);
      await client.login(
        email: 'finance@ledger.example.test',
        password: 'correct-password-123',
      );
      expect(client.sessionCookie, serverB.validSession);

      // Now release Workspace A's slow responses so they arrive late against Workspace B.
      releaseA.complete();
      await slowLoginA;
      await slowDocsA;

      // Workspace B's session cookie and auth state must remain completely untouched!
      expect(client.sessionCookie, serverB.validSession);
      expect(
        await store.loadSessionCookie(serverB.origin),
        serverB.validSession,
      );
      expect(await store.loadSessionCookie(originA), isNull);
      expect(unauthorizedCount, 0);
    },
  );

  testWidgets('connection settings can recover from an unreachable workspace', (
    tester,
  ) async {
    final server = _FakeWorkspaceServer();
    await tester.runAsync(server.start);
    addTearDown(() => tester.runAsync(server.close));
    final backend = _OfflineOfficeBackend();
    final api = DesktopApiClient(
      baseUri: backend.targetOrigin,
      sessionStore: MemoryDesktopSessionStore(),
    );
    await tester.pumpWidget(DesktopWorkbenchApp(backend: backend, api: api));
    await pumpUntilFound(tester, find.text('暂时无法打开账本'));
    expect(find.text('测试工作台未启动'), findsNothing);
    await tester.tap(find.text('连接设置'));
    await tester.pumpAndSettle();
    expect(find.text('测试工作台未启动'), findsOneWidget);
    expect(find.text('使用本机账本'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('workspace-address-field')),
      server.origin.toString(),
    );
    await tester.tap(find.text('连接'));
    await pumpUntilFound(tester, find.byKey(const Key('login-email-field')));
    expect(backend.targetOrigin, server.origin);
    expect(find.text('本机账本'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'switching workspaces ignores late /api/docs responses from the previous workspace',
    (tester) async {
      final docsAReceived = Completer<void>();
      final releaseDocsA = Completer<void>();
      final serverA = await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      addTearDown(() => tester.runAsync(() => serverA!.close(force: true)));
      serverA!.listen((req) async {
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path == '/api/auth/status') {
          req.response.write(
            jsonEncode({
              'initialized': true,
              'authenticated': true,
              'user': {'id': 1, 'email': 'a@ws-a.example', 'role': 'admin'},
              'workspace': {'domain': 'ws-a.example', 'web_origin': ''},
            }),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/docs') {
          if (!docsAReceived.isCompleted) docsAReceived.complete();
          await releaseDocsA.future;
          req.response.write(
            jsonEncode([
              {
                'id': 99,
                'digest': '9' * 64,
                'name': 'from-workspace-a.pdf',
                'kind': 'application/pdf',
                'created': '2026-12-06T12:00:00+08:00',
                'status': 'review',
                'fields': {'supplier': '旧工作区A单据'},
                'source': 'PDF 文本',
                'pages': 1,
                'detail': '',
                'revision': 1,
                'approved': '',
                'origin': '网页导入',
              },
            ]),
          );
          await req.response.close();
          return;
        }
        req.response.write(jsonEncode({'ok': true}));
        await req.response.close();
      });

      final serverB = _FakeWorkspaceServer();
      await tester.runAsync(serverB.start);
      addTearDown(() => tester.runAsync(serverB.close));

      final originA = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: serverA.port,
      );
      final backend = DesktopBackendManager(initialOrigin: originA);
      final api = DesktopApiClient(
        baseUri: originA,
        sessionStore: MemoryDesktopSessionStore(),
      );

      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        DesktopWorkbenchApp(
          backend: backend,
          api: api,
          updater: const DesktopUpdater(),
        ),
      );
      await pumpUntilFound(tester, find.byKey(const Key('logout-button')));
      final waitEnd = DateTime.now().add(const Duration(seconds: 5));
      while (!docsAReceived.isCompleted && DateTime.now().isBefore(waitEnd)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(docsAReceived.isCompleted, isTrue);

      // Logout and switch to Workspace B BEFORE Workspace A's /api/docs responds.
      await tester.tap(find.byKey(const Key('logout-button')));
      await pumpUntilFound(tester, find.byKey(const Key('login-email-field')));
      expect(find.text('本机账本'), findsOneWidget);
      expect(find.text(originA.toString()), findsNothing);
      expect(find.text(backend.ownershipDescription), findsNothing);
      final addressField = find.byKey(const Key('workspace-address-field'));
      expect(addressField, findsNothing);
      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'draft@example.test',
      );
      await tester.tap(find.text('连接设置'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextFormField>(addressField).initialValue,
        originA.toString(),
      );
      await tester.enterText(addressField, 'http://office.example.test');
      await tester.tap(find.text('连接'));
      await tester.pump();
      expect(find.text('连接局域网或内网工作台必须使用 HTTPS 地址'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('draft@example.test'), findsOneWidget);
      expect(backend.targetOrigin, originA);
      await tester.tap(find.text('连接设置'));
      await tester.pumpAndSettle();
      await tester.enterText(addressField, serverB.origin.toString());
      await tester.tap(find.text('连接'));
      await settleAsync(tester);

      // Release Workspace A's slow /api/docs response and log in to Workspace B.
      releaseDocsA.complete();
      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'finance@ledger.example.test',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'correct-password-123',
      );
      await tester.tap(find.byKey(const Key('login-submit-button')));
      await pumpUntilFound(tester, find.text('工作台概览'));
      await tester.tap(find.byKey(const Key('nav-inbox')));
      await pumpUntilFound(tester, find.text('单据收件箱'));
      await settleAsync(tester);

      // Workspace A's late document MUST NEVER appear in Workspace B!
      expect(find.text('旧工作区A单据'), findsNothing);
      expect(find.text('暂无待复核单据'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await settleAsync(tester, rounds: 2);
    },
  );

  test('helpers parse ReportLab QR SVG and invite URLs cleanly', () {
    const sampleSvg =
        '<svg viewBox="0 0 222 222"><g transform="scale(1,-1) translate(0,-222)">'
        '<rect x="10" y="20" width="5" height="5" style="fill: rgb(0%,0%,0%);"/>'
        '</g></svg>';
    final dataUri =
        'data:image/svg+xml;base64,${base64Encode(utf8.encode(sampleSvg))}';
    final qr = parseReportLabQrSvg(dataUri);
    expect(qr, isNotNull);
    expect(qr!.modules.length, 1);
    expect(qr.modules.first.top, closeTo(197, 0.01));

    expect(
      extractInviteToken('https://ledger.example.com:8878/#invite=tok_abc123'),
      'tok_abc123',
    );
    final draft = buildInviteEmailDraft(
      email: 'finance@ledger.example.test',
      inviteUrl: 'https://ledger.example.com:8878/#invite=tok_abc123',
      formattedExpiry: '2026-12-09 12:00',
    );
    expect(draft.mailtoUri.scheme, 'mailto');
    expect(draft.body, contains('tok_abc123'));
  });

  testWidgets(
    'desktop accountant can login, batch import, review, approve, export Excel, and view Aliyun invoices',
    (tester) async {
      final server = _FakeWorkspaceServer();
      await tester.runAsync(server.start);
      addTearDown(() => tester.runAsync(server.close));

      final tmpDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('billdesk-ui-test-'),
      );
      addTearDown(() => tester.runAsync(() => tmpDir!.delete(recursive: true)));

      final exportedPath = p.join(tmpDir!.path, 'reviewed-output.xlsx');
      final pdfPath = p.join(tmpDir.path, 'office.pdf');
      final pngPath = p.join(tmpDir.path, 'freight.png');
      await tester.runAsync(() async {
        await File(pdfPath).writeAsBytes(utf8.encode('%PDF-1.4\nfake-pdf'));
        await File(pngPath).writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2S0AAAAASUVORK5CYII=',
          ),
        );
      });
      final samplePdf = XFile(pdfPath);
      final samplePng = XFile(pngPath);

      final backend = DesktopBackendManager(initialOrigin: server.origin);
      final api = DesktopApiClient(
        baseUri: server.origin,
        sessionStore: MemoryDesktopSessionStore(),
      );

      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        DesktopWorkbenchApp(
          backend: backend,
          api: api,
          updater: const DesktopUpdater(),
          filesPicker: () async => [samplePdf, samplePng],
          saveLocationPicker: (name) async =>
              name.startsWith('billdesk-monthly')
              ? p.join(tmpDir.path, name)
              : name.toLowerCase().endsWith('.csv')
              ? p.join(tmpDir.path, 'reviewed.csv')
              : exportedPath,
        ),
      );
      await settleAsync(tester);

      // 1. Login with existing member credentials.
      await pumpUntilFound(tester, find.byKey(const Key('login-email-field')));
      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'finance@ledger.example.test',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'correct-password-123',
      );
      await tester.tap(find.byKey(const Key('login-submit-button')));
      await pumpUntilFound(tester, find.text('工作台概览'));
      await tester.tap(find.byKey(const Key('nav-inbox')));
      await pumpUntilFound(tester, find.text('单据收件箱'));

      expect(find.text('单据收件箱'), findsOneWidget);
      expect(find.byKey(const Key('nav-members')), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-general')), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-devices')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pair-phone-button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-close')));
      await tester.pumpAndSettle();

      // 2. Batch select PDF + image and upload.
      await tester.tap(find.byKey(const Key('pick-files-button')));
      await pumpUntilFound(tester, find.text('晨光办公用品有限公司'));
      expect(find.text('晨光办公用品有限公司'), findsOneWidget);
      expect(find.text('顺丰速运'), findsOneWidget);
      expect(find.textContaining('office.pdf　已导入'), findsOneWidget);
      expect(find.textContaining('freight.png　已导入'), findsOneWidget);

      // 3. Open side-by-side review dialog, edit supplier, and approve.
      await tester.tap(find.byKey(const Key('doc-action-1')));
      await pumpUntilFound(
        tester,
        find.byKey(const Key('review-field-supplier')),
      );
      await tester.enterText(
        find.byKey(const Key('review-field-supplier')),
        '晨光办公用品（已核对）',
      );
      await tester.tap(find.byKey(const Key('review-approve-button')));
      await settleAsync(tester, rounds: 20);
      expect(find.byKey(const Key('review-field-supplier')), findsNothing);

      // 4. Open Reviewed Ledger and export Excel containing the approved record.
      await tester.tap(find.byKey(const Key('nav-ledger')));
      await pumpUntilFound(tester, find.text('晨光办公用品（已核对）'));
      expect(find.text('晨光办公用品（已核对）'), findsOneWidget);
      expect(find.text('¥ 1,280.00'), findsWidgets);

      await tester.tap(find.byKey(const Key('export-excel-button')));
      await settleAsync(tester, rounds: 12);
      expect(File(exportedPath).existsSync(), isTrue);
      final workbook = Excel.decodeBytes(File(exportedPath).readAsBytesSync());
      final sheet = workbook.tables['已复核账单']!;
      expect(sheet.maxRows, 2);
      expect(sheet.rows[1][2]!.value.toString(), '晨光办公用品（已核对）');
      expect(num.parse(sheet.rows[1][5]!.value.toString()), 1280);

      await tester.tap(find.byKey(const Key('export-csv-button')));
      await settleAsync(tester, rounds: 12);
      final csvPath = p.join(tmpDir.path, 'reviewed.csv');
      final csvBytes = File(csvPath).readAsBytesSync();
      expect(csvBytes[0], 0xEF);
      expect(utf8.decode(csvBytes), contains('晨光办公用品（已核对）'));

      await tester.tap(find.byKey(const Key('export-monthly-button')));
      await settleAsync(tester, rounds: 6);
      expect(find.text('导出月度汇总'), findsOneWidget);
      expect(find.text('2026 年 12 月'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-export-confirm')));
      await settleAsync(tester, rounds: 12);
      expect(server.monthlyQueries.single, {
        'month': '2026-12',
        'basis': 'invoice_date',
      });
      final monthlyPath = p.join(tmpDir.path, 'billdesk-monthly-2026-12.xlsx');
      expect(File(monthlyPath).existsSync(), isTrue);
      final monthly = Excel.decodeBytes(File(monthlyPath).readAsBytesSync());
      expect(
        monthly.tables['月度汇总']!.rows[0][0]!.value.toString(),
        '月份：2026-12',
      );

      // 5. Open Invoice Sources -> Aliyun, connect, select issued invoice, and import.
      await tester.tap(find.byKey(const Key('nav-sources')));
      await pumpUntilFound(tester, find.byKey(const Key('source-aliyun')));
      await tester.tap(find.byKey(const Key('source-aliyun')));
      await pumpUntilFound(
        tester,
        find.byKey(const Key('aliyun-connect-button')),
      );
      await tester.tap(find.byKey(const Key('aliyun-connect-button')));
      await pumpUntilFound(tester, find.text('26312000000012345678'));
      expect(find.text('26312000000012345678'), findsOneWidget);

      // Select the Aliyun invoice checkbox (row checkbox is index 1 after select-all).
      await tester.tap(find.byType(Checkbox).at(1));
      await settleAsync(tester, rounds: 2);
      await tester.tap(find.byKey(const Key('aliyun-import-button')));
      await pumpUntilFound(tester, find.textContaining('已导入 1 张 PDF 原件'));
      expect(find.textContaining('已导入 1 张 PDF 原件'), findsOneWidget);

      // 6. Verify non-admin member permissions hide admin-only controls.
      server.role = 'member';
      await tester.tap(find.byKey(const Key('logout-button')));
      await pumpUntilFound(tester, find.byKey(const Key('login-email-field')));
      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'finance@ledger.example.test',
      );
      await tester.enterText(
        find.byKey(const Key('login-password-field')),
        'correct-password-123',
      );
      await tester.tap(find.byKey(const Key('login-submit-button')));
      await pumpUntilFound(tester, find.text('工作台概览'));
      await settleAsync(tester);
      expect(find.byKey(const Key('nav-members')), findsNothing);
      await tester.tap(find.byKey(const Key('settings-button')));
      await tester.pumpAndSettle();
      for (final page in ['devices', 'data', 'ai', 'integrations', 'mail']) {
        expect(find.byKey(Key('settings-$page')), findsNothing);
      }
      expect(find.byKey(const Key('settings-connection')), findsOneWidget);
      expect(find.byKey(const Key('settings-about')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await settleAsync(tester, rounds: 2);
    },
  );
}
