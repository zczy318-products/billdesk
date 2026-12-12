import 'dart:convert';
import 'dart:io';

import 'package:billdesk_mobile/l10n.dart';
import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/incoming_intake.dart';
import 'package:billdesk_mobile/ledger.dart';
import 'package:billdesk_mobile/main.dart';
import 'package:billdesk_mobile/workspace_client.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadTranslations());

  testWidgets(
    'v2-to-v3 SQLite migration, durable offline/restart sync, OCR vs sync separation, and operator attribution',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('billdesk-sim-flow3-');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var serverReachable = false;
      var failImportOnce = false;
      var legacyUnbound = false;
      var olderServer = false;
      final uploadedDocs = <int, Map<String, dynamic>>{};
      var nextId = 100;

      final samplePng = (await rootBundle.load('assets/samples/freight.png')).buffer.asUint8List();
      final blurryBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);
      final blurryDigest = sha256.convert(blurryBytes).toString();

      server.listen((req) async {
        if (!serverReachable) {
          req.response.statusCode = 503;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'detail': '工作台暂时离线'}));
          await req.response.close();
          return;
        }
        final path = req.uri.path;
        if (path == '/api/device/me') {
          if (olderServer) {
            req.response.statusCode = 404;
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'device_id': 1,
              'device_name': '青账 · iPhone',
              'operator_email': legacyUnbound ? '' : 'member@acme.com',
              'operator_verified': !legacyUnbound,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/docs' && req.method == 'GET') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(uploadedDocs.values.toList()));
          await req.response.close();
          return;
        }
        if (path == '/api/mobile/import' && req.method == 'POST') {
          final bodyBytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
          if (failImportOnce) {
            failImportOnce = false;
            req.response
              ..statusCode = 503
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': '临时网络中断'}));
            await req.response.close();
            return;
          }
          final bodyText = latin1.decode(bodyBytes);
          final isFailed = bodyText.contains('name="ocr_status"\r\n\r\nfailed');
          final isBlurry = bodyText.contains('filename="blurry.png"');
          final id = nextId++;
          final digest = isBlurry ? blurryDigest : '1' * 64;
          final doc = <String, dynamic>{
            'id': id,
            'digest': digest,
            'name': isBlurry ? 'blurry.png' : 'legacy-unsent.png',
            'kind': 'image/png',
            'created': '2026-12-06T12:00:00+08:00',
            'status': isFailed ? 'failed' : 'review',
            'detail': isFailed ? '识别失败，请手动核对' : '',
            'fields': {
              'supplier': isFailed ? '' : '顺达物流有限公司',
              'date': '2026-12-01',
              'number': 'SIM-$id',
              'item': '物流运输',
              'category': '物流运输',
              'total': '860.50',
              'tax': '51.63',
            },
            'raw': isFailed ? '' : '供应商：顺达物流有限公司',
            'revision': 0,
            'approved': '',
            'approved_by': '',
            'history': [
              {
                'stamp': '2026-12-06T12:00:00+08:00',
                'action': isFailed ? '手机提交（识别待补录）' : '手机提交',
                'actor_email': legacyUnbound ? '' : 'member@acme.com',
                'actor_device': '青账 · iPhone',
              },
            ],
          };
          uploadedDocs[id] = doc;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(doc));
          await req.response.close();
          return;
        }
        final detailMatch = RegExp(r'^/api/docs/(\d+)/detail$').firstMatch(path);
        if (detailMatch != null && req.method == 'GET') {
          final id = int.parse(detailMatch[1]!);
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(uploadedDocs[id]));
          await req.response.close();
          return;
        }
        final reviewMatch = RegExp(r'^/api/docs/(\d+)/review$').firstMatch(path);
        if (reviewMatch != null && req.method == 'POST') {
          final id = int.parse(reviewMatch[1]!);
          final payload = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          final approve = payload['approve'] == true;
          if (approve && legacyUnbound && !olderServer) {
            req.response
              ..statusCode = 403
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': '此设备尚未绑定工作区成员，暂不可正式确认复核'}));
            await req.response.close();
            return;
          }
          final doc = uploadedDocs[id]!;
          doc['fields'] = Map<String, String>.from(payload['fields'] as Map);
          doc['revision'] = (doc['revision'] as int) + 1;
          doc['status'] = approve ? 'approved' : 'review';
          doc['approved'] = approve ? '2026-12-06T12:10:00+08:00' : '';
          doc['approved_by'] = (approve && !olderServer) ? 'member@acme.com' : '';
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(
              olderServer
                  ? {'ok': true}
                  : {
                      'ok': true,
                      'approved_by': approve ? 'member@acme.com' : '',
                      'operator_recorded': approve,
                      'operator_device': '青账 · iPhone',
                    },
            ));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final fingerprint = 'f' * 64;
      final client = DeskClient.forTesting(
        address: Uri.parse('http://127.0.0.1:${server.port}'),
        fingerprint: fingerprint,
        token: 'sim-token',
      );
      try {
        // 1. Seed a genuine v2 shared database to test v2 -> v3 upgrade and crash recovery.
        final sharedDir = await Directory(p.join(root.path, 'ws', 'shared', fingerprint)).create(recursive: true);
        final v2Db = await openDatabase(
          p.join(sharedDir.path, 'ledger.sqlite'),
          version: 2,
          onCreate: (db, _) async {
            await db.execute(
              """CREATE TABLE bills(id INTEGER PRIMARY KEY, digest TEXT UNIQUE NOT NULL,
              name TEXT NOT NULL, path TEXT NOT NULL, fields TEXT NOT NULL DEFAULT '{}',
              raw TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'pending',
              error TEXT NOT NULL DEFAULT '', approvedAt TEXT NOT NULL DEFAULT '',
              remoteId INTEGER, remoteRevision INTEGER NOT NULL DEFAULT -1)""",
            );
            await db.execute('CREATE UNIQUE INDEX bills_remote ON bills(remoteId)');
            await db.execute('CREATE TABLE preferences(key TEXT PRIMARY KEY, value TEXT NOT NULL)');
            await db.insert('bills', {
              'digest': '1' * 64,
              'name': 'legacy-unsent.png',
              'path': '${'1' * 64}.img',
              'fields': jsonEncode({for (final k in labels.keys) k: ''}),
              'raw': 'old raw',
              'state': 'review',
              'error': '',
              'approvedAt': '',
              'remoteId': null,
              'remoteRevision': -1,
            });
          },
        );
        await v2Db.close();
        await File(p.join(sharedDir.path, '${'1' * 64}.img')).writeAsBytes(samplePng);

        // Open as v3 Ledger -> existing unsent v2 row must migrate to syncState='pending'.
        var shared = await Ledger.open(
          workspace: 'ws',
          remote: client,
          baseDirectory: root,
          ocrOverride: (bill, _, _) async {
            if (bill.name.contains('blurry')) {
              throw const FormatException('照片模糊无法识别');
            }
            return '供应商：顺达物流有限公司\n单据编号：SIM-OCR-1\n开票日期：2026-12-01\n价税合计：860.50\n商品名称：物流运输';
          },
        );
        final migrated = (await shared.all()).single;
        expect(migrated.syncState, 'pending');

        // Add a blurry receipt whose OCR fails while offline -> OCR failure and sync failure stay separate!
        final blurryAdded = await shared.add(blurryBytes, 'blurry.png', pdf: false, sourceKind: 'camera');
        await shared.recognize(await shared.byId(blurryAdded.id), (_) {});
        var blurry = await shared.byId(blurryAdded.id);
        expect(blurry.state, 'failed');
        expect(blurry.error, '照片模糊无法识别');
        expect(blurry.syncState, 'pending');

        // Simulate app kill mid-send (`syncState='sending'`) and restart -> recovers to 'pending'.
        await shared.db.update('bills', {'syncState': 'sending'}, where: 'id=?', whereArgs: [blurryAdded.id]);
        await shared.db.close();

        shared = await Ledger.open(workspace: 'ws', remote: client, baseDirectory: root);
        blurry = await shared.byId(blurryAdded.id);
        expect(blurry.syncState, 'pending');
        expect(blurry.state, 'failed');

        // Bring server online but fail the first upload -> per-receipt syncState='failed' while OCR state stays intact!
        serverReachable = true;
        failImportOnce = true;
        await expectLater(shared.retrySync(blurryAdded.id), throwsFormatException);
        blurry = await shared.byId(blurryAdded.id);
        expect(blurry.syncState, 'failed');
        expect(blurry.syncError, contains('临时网络中断'));
        expect(blurry.state, 'failed');
        expect(blurry.error, '照片模糊无法识别');

        // Full sync retries failed & pending receipts -> both become syncState='sent' and OCR failure is preserved on server!
        await shared.sync();
        final allAfterSync = await shared.all();
        expect(allAfterSync.length, 2);
        expect(allAfterSync.every((b) => b.syncSent), isTrue);
        expect(uploadedDocs.values.any((d) => d['status'] == 'failed'), isTrue);

        // Verify legacy unbound device rejection vs bound member approval vs older pre-0.4.2 server!
        final target = allAfterSync.firstWhere((b) => b.remoteId != null && !b.approved);
        final validFields = {
          'supplier': '顺达物流有限公司',
          'date': '2026-12-01',
          'number': 'SIM-OK-1',
          'item': '物流运输',
          'category': '物流运输',
          'total': '860.50',
          'tax': '51.63',
        };
        legacyUnbound = true;
        await expectLater(
          shared.save(target.id, validFields, approve: true, expectedRevision: target.remoteRevision),
          throwsFormatException,
        );

        legacyUnbound = false;
        final verifiedOutcome = await shared.save(
          target.id,
          validFields,
          approve: true,
          expectedRevision: target.remoteRevision,
        );
        expect(verifiedOutcome.approved, isTrue);
        expect(verifiedOutcome.operatorRecorded, isTrue);
        expect(verifiedOutcome.approvedBy, 'member@acme.com');

        // Older pre-0.4.2 server approval must NOT claim verified operator identity!
        final secondTarget = allAfterSync.firstWhere((b) => b.id != target.id && b.remoteId != null);
        olderServer = true;
        final olderOutcome = await shared.save(
          secondTarget.id,
          {...validFields, 'number': 'SIM-OLD-2'},
          approve: true,
          expectedRevision: secondTarget.remoteRevision,
        );
        expect(olderOutcome.approved, isTrue);
        expect(olderOutcome.operatorRecorded, isFalse);
        expect(olderOutcome.approvedBy, '');

        await shared.db.close();
      } finally {
        await server.close(force: true);
        await root.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'Inbox widget end-to-end: fast camera burst + cancel, native share cold/warm intake, search, and standalone attribution',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('billdesk-sim-ui-');
      final sharedInbox = await Directory(p.join(root.path, 'SharedInbox')).create();
      final intake = DirectoryIncomingIntake([sharedInbox]);

      // Stage cold-launch PDF from Share Extension before Inbox mounts.
      final samplePdf = (await rootBundle.load('assets/samples/office.pdf')).buffer.asUint8List();
      final samplePng = (await rootBundle.load('assets/samples/freight.png')).buffer.asUint8List();
      final coldDir = await Directory(p.join(sharedInbox.path, 'cold-pdf-1')).create();
      await File(p.join(coldDir.path, 'payload.pdf')).writeAsBytes(samplePdf);
      await File(p.join(coldDir.path, 'meta.json')).writeAsString(jsonEncode({
        'id': 'cold-pdf-1',
        'name': '办公采购发票.pdf',
        'kind': 'application/pdf',
        'source': 'share_extension',
        'createdAt': '2026-12-06T09:00:00Z',
        'size': samplePdf.length,
        'file': 'payload.pdf',
      }));

      final cameraPhoto = File(p.join(root.path, 'camera-1.png'))..writeAsBytesSync(samplePng);
      var cameraCalls = 0;

      final home = await Ledger.open(
        workspace: 'ui-home',
        baseDirectory: root,
        ocrOverride: (bill, _, _) async {
          if (bill.isPdf) {
            return '供应商：星光办公有限公司\n单据编号：PDF-2026-88\n开票日期：2026-12-01\n价税合计：1280.00\n商品名称：办公采购打印纸';
          }
          return '供应商：顺达物流有限公司\n单据编号：CAM-2026-01\n开票日期：2026-12-01\n价税合计：860.50\n商品名称：物流运费';
        },
      );

      try {
        await tester.pumpWidget(
          BilldeskApp(
            home: Inbox(
              initialHome: home,
              initialBook: home,
              intakeBridge: intake,
              enableAppLinks: false,
              enablePeriodicSync: false,
              cameraPicker: () async {
                cameraCalls++;
                // First shot returns a photo; second shot simulates user pressing Cancel!
                return cameraCalls == 1 ? XFile(cameraPhoto.path, name: 'camera-1.png') : null;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Cold-launch shared PDF must already be ingested and acknowledged!
        expect(find.text('星光办公有限公司'), findsOneWidget);
        expect(await intake.drain(), isEmpty);

        // Flow 1: Tap 拍照收票 -> captures photo #1 -> burst bar appears -> tap 继续拍下一张 -> user cancels -> photo #1 preserved!
        await tester.tap(find.text('拍照收票'));
        await tester.pumpAndSettle();
        expect(find.text('顺达物流有限公司'), findsOneWidget);
        expect(find.text('本轮已拍 1 张'), findsOneWidget);

        await tester.tap(find.text('继续拍下一张'));
        await tester.pumpAndSettle();
        expect(cameraCalls, 2);
        // Cancellation preserves both previous receipts.
        expect(find.text('顺达物流有限公司'), findsOneWidget);
        expect(find.text('星光办公有限公司'), findsOneWidget);

        // Flow 2 warm arrival: duplicate PDF + malformed item arrive while app is running.
        final dupDir = await Directory(p.join(sharedInbox.path, 'warm-dup-2')).create();
        await File(p.join(dupDir.path, 'payload.pdf')).writeAsBytes(samplePdf);
        await File(p.join(dupDir.path, 'meta.json')).writeAsString(jsonEncode({
          'id': 'warm-dup-2',
          'name': '重复发票.pdf',
          'kind': 'application/pdf',
          'source': 'open_in',
          'createdAt': '2026-12-06T09:05:00Z',
          'size': samplePdf.length,
          'file': 'payload.pdf',
        }));
        final badDir = await Directory(p.join(sharedInbox.path, 'warm-bad-3')).create();
        await File(p.join(badDir.path, 'meta.json')).writeAsString(jsonEncode({
          'id': 'warm-bad-3',
          'name': 'corrupt.bin',
          'kind': '',
          'source': 'open_in',
          'createdAt': '2026-12-06T09:06:00Z',
          'size': 0,
          'file': '',
          'error': 'corrupt.bin 不是支持的 PDF 或图片格式',
        }));
        intake.notifyArrival();
        await tester.pumpAndSettle();
        expect(await intake.drain(), isEmpty);
        expect((await home.all()).length, 2);

        Future<void> reveal(Finder finder) async {
          await tester.scrollUntilVisible(
            finder, 100, scrollable: find.byType(Scrollable).first, maxScrolls: 10,
          );
          await tester.pumpAndSettle();
        }

        final originalSupplier = (await home.all()).singleWhere(
          (bill) => bill.fields['number'] == 'PDF-2026-88',
        ).fields['supplier']!;
        // Flow 4: Instant search by invoice number filters to matching record only.
        await tester.enterText(find.byType(TextField), 'PDF-2026-88');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        await reveal(find.text(originalSupplier));
        expect(find.text('星光办公有限公司'), findsOneWidget);
        expect(find.text('顺达物流有限公司'), findsNothing);

        addTearDown(() => appLocale.value = chinese);
        appLocale.value = english;
        await tester.pumpAndSettle();
        expect(find.text('PDF-2026-88'), findsOneWidget);
        expect(find.text('Matched 1 of 2'), findsOneWidget);
        await reveal(find.text(originalSupplier));
        expect(find.text(originalSupplier), findsOneWidget);
        expect(find.byTooltip('Clear search'), findsOneWidget);
        appLocale.value = chinese;
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byType(TextField));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('清除搜索'));
        await tester.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView), const Offset(0, -250));
        await tester.pumpAndSettle();
        await tester.tap(find.text('顺达物流有限公司'));
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView), const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(find.textContaining('本机离线模式'), findsOneWidget);
        await tester.tap(find.text('确认复核'));
        await tester.pumpAndSettle();

        // Switch to 台账 tab and verify approved record appears.
        await tester.tap(find.text('台账'));
        await tester.pumpAndSettle();
        expect(find.text('顺达物流有限公司'), findsOneWidget);

        await home.db.close();
      } finally {
        intake.dispose();
        await root.delete(recursive: true);
      }
    },
  );
}
