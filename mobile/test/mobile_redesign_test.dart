import 'dart:convert';
import 'dart:io';

import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/desk_style.dart';
import 'package:billdesk_mobile/desktop/desktop_admin_panels.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_review_dialog.dart';
import 'package:billdesk_mobile/incoming_intake.dart';
import 'package:billdesk_mobile/workspace_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  HttpOverrides? savedOverrides;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  test('matchesBillSearch searches supplier, invoice number, item, and filename fallback', () {
    final bill = Bill.fromRow({
      'id': 1,
      'digest': 'a' * 64,
      'name': '2026-云服务账单.pdf',
      'path': '${'a' * 64}.pdf',
      'state': 'review',
      'raw': '',
      'error': '',
      'approvedAt': '',
      'fields': jsonEncode({
        'supplier': '阿里云计算有限公司',
        'date': '2026-12-01',
        'number': '26312000000123456789',
        'item': '云服务器 ECS',
        'category': '技术服务',
        'total': '320.00',
        'tax': '18.11',
      }),
    });

    expect(matchesBillSearch(bill, ''), isTrue);
    expect(matchesBillSearch(bill, '阿里云'), isTrue);
    expect(matchesBillSearch(bill, '123456789'), isTrue);
    expect(matchesBillSearch(bill, 'ecs'), isTrue);
    expect(matchesBillSearch(bill, '云服务账单.pdf'), isTrue);
    expect(matchesBillSearch(bill, '顺丰速运'), isFalse);

    final filenameOnly = Bill.fromRow({
      'id': 2,
      'digest': 'b' * 64,
      'name': 'IMG_RECEIPT_8899.jpg',
      'path': '${'b' * 64}.img',
      'state': 'failed',
      'raw': '',
      'error': 'OCR 失败',
      'approvedAt': '',
      'fields': jsonEncode({for (final k in labels.keys) k: ''}),
    });
    expect(matchesBillSearch(filenameOnly, 'receipt_8899'), isTrue);
    expect(filenameOnly.ocrFailed, isTrue);
    expect(filenameOnly.syncState, 'local');
  });

  test('DirectoryIncomingIntake stages multiple files, preserves unacknowledged items, reports errors, and blocks traversal', () async {
    final root = await Directory.systemTemp.createTemp('billdesk-intake-test-');
    try {
      final sharedInbox = await Directory(p.join(root.path, 'SharedInbox')).create();
      final localInbox = await Directory(p.join(root.path, 'IncomingInbox')).create();
      final intake = DirectoryIncomingIntake([sharedInbox, localInbox]);

      // Stage a valid PDF in SharedInbox and an error entry in IncomingInbox.
      final item1Dir = await Directory(p.join(sharedInbox.path, 'item-pdf-1')).create();
      await File(p.join(item1Dir.path, 'payload.pdf')).writeAsBytes(utf8.encode('%PDF-1.4\n'));
      await File(p.join(item1Dir.path, 'meta.json')).writeAsString(jsonEncode({
        'id': 'item-pdf-1',
        'name': 'invoice-1.pdf',
        'kind': 'application/pdf',
        'source': 'share_extension',
        'createdAt': '2026-12-06T01:00:00Z',
        'size': 9,
        'file': 'payload.pdf',
      }));

      final item2Dir = await Directory(p.join(localInbox.path, 'item-err-2')).create();
      await File(p.join(item2Dir.path, 'meta.json')).writeAsString(jsonEncode({
        'id': 'item-err-2',
        'name': 'huge.pdf',
        'kind': '',
        'source': 'open_in',
        'createdAt': '2026-12-06T01:01:00Z',
        'size': 0,
        'file': '',
        'error': 'huge.pdf 超过 20 MB 限制',
      }));

      // Incomplete folder without meta.json must be ignored (atomic write guard).
      final incompleteDir = await Directory(p.join(sharedInbox.path, 'incomplete-3')).create();
      await File(p.join(incompleteDir.path, 'payload.pdf')).writeAsBytes([1, 2, 3]);

      final drained = await intake.drain();
      expect(drained.length, 2);
      expect(drained[0].id, 'item-pdf-1');
      expect(drained[0].hasError, isFalse);
      expect(drained[0].source, 'share_extension');
      expect(drained[1].id, 'item-err-2');
      expect(drained[1].hasError, isTrue);
      expect(drained[1].error, contains('20 MB'));

      // Without acknowledge, items remain available after simulated crash/restart.
      final redrained = await intake.drain();
      expect(redrained.length, 2);

      // Path traversal must be rejected.
      expect(await intake.acknowledge('../SharedInbox'), isFalse);

      // Acknowledge removes only the acknowledged item.
      expect(await intake.acknowledge('item-pdf-1'), isTrue);
      final remaining = await intake.drain();
      expect(remaining.map((e) => e.id).toList(), ['item-err-2']);

      intake.dispose();
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('DeskClient handles 0.4.2 operator attribution, OCR failure upload, and legacy pre-0.4.2 backends honestly', () async {
    // Legacy restore without operator fields must succeed safely.
    final restored = DeskClient.restore(jsonEncode({
      'address': 'https://192.168.1.5:8877',
      'workspace': 'a' * 64,
      'token': 'legacy-tok',
    }));
    expect(restored.operatorEmail, '');
    expect(restored.operatorVerified, isFalse);

    var legacyMode = false;
    String? receivedOcrStatus;
    String? receivedOcrDetail;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/api/device/me') {
        if (legacyMode) {
          req.response
            ..statusCode = 404
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'detail': '未找到接口'}));
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'device_id': 7,
            'device_name': '青账 · iPhone',
            'operator_email': 'alice@acme.com',
            'operator_verified': true,
          }));
        await req.response.close();
        return;
      }
      if (path == '/api/mobile/import') {
        final rawBytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
        final body = utf8.decode(rawBytes, allowMalformed: true);
        receivedOcrStatus = body.contains('name="ocr_status"\r\n\r\nfailed') ? 'failed' : 'review';
        receivedOcrDetail = body.contains('未识别到文字') ? '未识别到文字' : '';
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'id': 11,
            'digest': 'd' * 64,
            'name': 'blurry.png',
            'kind': 'image/png',
            'created': '2026-12-06T10:00:00+08:00',
            'status': receivedOcrStatus,
            'detail': receivedOcrDetail,
            'fields': {for (final k in labels.keys) k: ''},
            'raw': '',
            'revision': 0,
            'approved': '',
            'approved_by': '',
            'history': [],
          }));
        await req.response.close();
        return;
      }
      if (path == '/api/docs/11/review') {
        await req.drain<void>();
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(
            legacyMode
                ? {'ok': true}
                : {
                    'ok': true,
                    'approved_by': 'alice@acme.com',
                    'operator_recorded': true,
                    'operator_device': '青账 · iPhone',
                  },
          ));
        await req.response.close();
        return;
      }
      if (path == '/api/docs/11/detail') {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'id': 11,
            'digest': 'd' * 64,
            'name': 'blurry.png',
            'kind': 'image/png',
            'created': '2026-12-06T10:00:00+08:00',
            'status': 'approved',
            'detail': '',
            'fields': {
              'supplier': '测试供应商',
              'date': '2026-12-06',
              'number': 'NO-11',
              'item': '办公采购',
              'category': '办公采购',
              'total': '50.00',
              'tax': '',
            },
            'raw': '',
            'revision': 1,
            'approved': '2026-12-06T10:05:00+08:00',
            if (!legacyMode) 'approved_by': 'alice@acme.com',
            'history': [],
          }));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });

    final tmp = await Directory.systemTemp.createTemp('billdesk-client-test-');
    try {
      final pngFile = File(p.join(tmp.path, 'blurry.png'))
        ..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0]);
      final client = DeskClient.forTesting(
        address: Uri.parse('http://127.0.0.1:${server.port}'),
        fingerprint: 'a' * 64,
        token: 'tok-123',
      );

      final identity = await client.fetchDeviceIdentity();
      expect(identity, isNotNull);
      expect(identity!.operatorEmail, 'alice@acme.com');
      expect(identity.operatorVerified, isTrue);

      final uploaded = await client.submit(
        pngFile,
        'blurry.png',
        {for (final k in labels.keys) k: ''},
        '',
        ocrStatus: 'failed',
        ocrDetail: '未识别到文字',
      );
      expect(receivedOcrStatus, 'failed');
      expect(receivedOcrDetail, '未识别到文字');
      expect(uploaded['status'], 'failed');

      final review042 = await client.review(11, 0, {'supplier': '测试供应商'}, true);
      expect(review042.operatorRecorded, isTrue);
      expect(review042.approvedBy, 'alice@acme.com');

      // Now simulate a pre-0.4.2 legacy backend: client MUST NOT claim verified operator.
      legacyMode = true;
      expect(await client.fetchDeviceIdentity(), isNull);
      final reviewLegacy = await client.review(11, 0, {'supplier': '测试供应商'}, true);
      expect(reviewLegacy.operatorRecorded, isFalse);
      expect(reviewLegacy.approvedBy, '');
    } finally {
      await server.close(force: true);
      await tmp.delete(recursive: true);
    }
  });

  testWidgets('DesktopPairPhoneDialog shows member binding selector and binds legacy unbound phone', (tester) async {
    int? lastInviteOwnerId;
    int? boundDeviceId;
    int? boundOwnerId;
    String deviceOwnerEmail = '';
    int? deviceOwnerUserId;

    final server = (await tester.runAsync(
      () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    ))!;
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/api/admin/members') {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'workspace': {'domain': 'acme.com', 'web_origin': 'http://127.0.0.1', 'configured_web_origin': false},
            'users': [
              {'id': 1, 'email': 'admin@acme.com', 'role': 'admin', 'active': true, 'created_at': '2026-12-01T00:00:00Z'},
              {'id': 2, 'email': 'finance@acme.com', 'role': 'member', 'active': true, 'created_at': '2026-12-02T00:00:00Z'},
            ],
            'invites': [],
          }));
        await req.response.close();
        return;
      }
      if (path == '/api/devices' && req.method == 'GET') {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'address': 'https://192.168.1.9:8877',
            'invitation': {'id': 'inv1', 'status': 'active'},
            'devices': [
              {
                'id': 42,
                'name': '旧版 iPhone',
                'created': '2026-11-10T08:00:00+08:00',
                'owner_user_id': deviceOwnerUserId,
                'owner_email': deviceOwnerEmail,
              },
            ],
          }));
        await req.response.close();
        return;
      }
      if (path == '/api/devices/invite' && req.method == 'POST') {
        lastInviteOwnerId = int.tryParse(req.uri.queryParameters['owner_user_id'] ?? '');
        final email = lastInviteOwnerId == 2 ? 'finance@acme.com' : 'admin@acme.com';
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'id': 'inv1',
            'address': 'https://192.168.1.9:8877',
            'pin': 'AABBCCDDEEFF',
            'code': '12345678',
            'expires_in': 300,
            'link': 'https://192.168.1.9:8877#AABBCCDDEEFF12345678',
            'qr_image': '',
            'owner_user_id': lastInviteOwnerId ?? 1,
            'owner_email': email,
          }));
        await req.response.close();
        return;
      }
      if (path == '/api/devices/42' && req.method == 'PATCH') {
        final payload = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        boundDeviceId = 42;
        boundOwnerId = (payload['owner_user_id'] as num).toInt();
        deviceOwnerUserId = boundOwnerId;
        deviceOwnerEmail = boundOwnerId == 2 ? 'finance@acme.com' : 'admin@acme.com';
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'id': 42,
            'name': '旧版 iPhone',
            'created': '2026-11-10T08:00:00+08:00',
            'owner_user_id': deviceOwnerUserId,
            'owner_email': deviceOwnerEmail,
          }));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });

    try {
      final api = DesktopApiClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        sessionStore: MemoryDesktopSessionStore(),
      );
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: deskTheme(),
          home: Scaffold(body: DesktopPairPhoneDialog(api: api)),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        if (find.textContaining('绑定成员：admin@acme.com').evaluate().isNotEmpty) {
          break;
        }
      }

      // Verify initial invite bound to admin and legacy device shows unbound warning.
      expect(find.textContaining('绑定成员：admin@acme.com'), findsOneWidget);
      expect(find.textContaining('未绑定成员'), findsOneWidget);
      expect(find.text('绑定成员'), findsOneWidget);

      // Bind existing legacy device via dialog button.
      await tester.ensureVisible(find.text('绑定成员'));
      await tester.tap(find.text('绑定成员'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('绑定设备归属成员'), findsOneWidget);

      // Pick finance@acme.com in the binding dialog.
      await tester.tap(find.byType(DropdownButtonFormField<int>).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('finance@acme.com').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.text('确认绑定'));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        if (find.textContaining('已绑定成员：finance@acme.com').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(boundDeviceId, 42);
      expect(boundOwnerId, 2);
      expect(find.textContaining('已绑定成员：finance@acme.com'), findsOneWidget);

      // Dispose dialog cleanly to stop periodic timers before test exits.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    } finally {
      await tester.runAsync(() => server.close(force: true));
    }
  });

  testWidgets('DesktopReviewDialog renders verified approvedBy and history actor metadata', (tester) async {
    final server = (await tester.runAsync(
      () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    ))!;
    server.listen((req) async {
      if (req.uri.path == '/api/clients') {
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"clients":[]}');
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType('image', 'png')
        ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      await req.response.close();
    });
    try {
      final api = DesktopApiClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        sessionStore: MemoryDesktopSessionStore(),
      );
      final doc = DesktopDoc(
        id: 5,
        digest: 'e' * 64,
        name: 'receipt.png',
        kind: 'image/png',
        created: '2026-12-06T09:00:00+08:00',
        status: 'approved',
        fields: {
          'supplier': '星光办公有限公司',
          'date': '2026-12-06',
          'number': 'XG-2026-9',
          'item': '打印纸',
          'category': '办公采购',
          'total': '188.00',
          'tax': '10.64',
        },
        source: '手机端 OCR',
        pages: 1,
        detail: '',
        revision: 2,
        approved: '2026-12-06T09:15:00+08:00',
        approvedBy: 'finance@acme.com',
        origin: '手机采集',
        raw: '供应商：星光办公有限公司',
        history: const [
          DocHistoryEntry(
            stamp: '2026-12-06T09:15:00+08:00',
            action: '确认复核',
            actorEmail: 'finance@acme.com',
            actorDevice: '青账 · iPhone',
          ),
        ],
      );

      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: deskTheme(),
          home: Scaffold(body: DesktopReviewDialog(api: api, initialDoc: doc)),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump();
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }

      await tester.ensureVisible(find.textContaining(doc.approvedBy));
      await tester.pump();
      expect(find.textContaining('复核人：finance@acme.com'), findsOneWidget);
      await tester.tap(find.text('操作记录（1）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('finance@acme.com · 青账 · iPhone'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    } finally {
      await tester.runAsync(() => server.close(force: true));
    }
  });
}
