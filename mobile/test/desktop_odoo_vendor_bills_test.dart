import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2S0AAAAASUVORK5CYII=';

void main() {
  HttpOverrides? savedOverrides;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  testWidgets(
    'approved ledger sends one bill to Odoo and keeps the draft on reload',
    (tester) async {
      final server = _OdooDeskServer(
        docs: [
          _doc(id: 1, supplier: '甲供应商', status: 'approved'),
          _doc(id: 2, supplier: '未复核供应商', status: 'review'),
        ],
      );
      server.script.addAll([
        _result(docId: 1, state: 'failed', retry: true, detail: '连接中断，请稍后重试。'),
        _result(
          docId: 1,
          state: 'created',
          ok: true,
          remoteId: 41,
          retry: false,
          detail: '已创建 Odoo 供应商账单草稿 #41。',
        ),
      ]);
      await tester.runAsync(server.start);
      addTearDown(() => tester.runAsync(server.close));
      await _pumpDesk(tester, server);

      await tester.tap(find.byKey(const Key('nav-inbox')));
      await _pumpUntil(tester, find.text('未复核供应商'));
      expect(find.byKey(const Key('odoo-send-1')), findsNothing);
      expect(find.byKey(const Key('odoo-send-2')), findsNothing);
      expect(find.byKey(const Key('doc-action-2')), findsOneWidget);

      await tester.tap(find.byKey(const Key('nav-ledger')));
      await _pumpUntil(tester, _enabledOdooSend(1));
      expect(find.text('未复核供应商'), findsNothing);

      await tester.tap(find.byKey(const Key('doc-action-1')));
      await _pumpUntil(tester, find.byKey(const Key('odoo-detail-send')));
      expect(find.byKey(const Key('review-approve-button')), findsNothing);
      await tester.tap(find.byKey(const Key('odoo-detail-send')));
      await _pumpUntil(tester, find.textContaining('连接中断，请稍后重试。'));
      expect(find.byKey(const Key('odoo-detail-send')), findsOneWidget);

      await tester.tap(find.byKey(const Key('odoo-detail-send')));
      await _pumpUntil(tester, find.text('草稿 #41'));
      expect(find.byKey(const Key('odoo-detail-send')), findsNothing);
      await tester.tap(find.byTooltip('关闭复核'));
      await _waitUntil(tester, () {
        final dialogGone = find
            .byKey(const Key('odoo-detail-bar'))
            .evaluate()
            .isEmpty;
        final draftShown = find.text('草稿 #41').evaluate().isNotEmpty;
        final sendGone = find
            .byKey(const Key('odoo-send-1'))
            .evaluate()
            .isEmpty;
        return dialogGone && draftShown && sendGone;
      });
      expect(find.text('草稿 #41'), findsOneWidget);
      expect(find.byKey(const Key('odoo-send-1')), findsNothing);
      final getsBeforeRefresh = server.statusQueries.length;
      await tester.tap(find.byTooltip('刷新列表'));
      await _waitUntil(
        tester,
        () => server.statusQueries.length > getsBeforeRefresh,
      );
      expect(server.statusQueries.last, ['1']);
      expect(find.text('草稿 #41'), findsOneWidget);
      expect(find.byKey(const Key('odoo-send-1')), findsNothing);

      expect(server.posts, hasLength(2));
      for (final body in server.posts) {
        expect(body.keys.toList(), ['doc_ids']);
        expect(body['doc_ids'], [1]);
        expect(jsonEncode(body).contains('api_key'), isFalse);
        expect(jsonEncode(body).contains('BILLDESK_ODOO'), isFalse);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
    },
  );

  testWidgets(
    'a second tap does not send another Odoo bill while the first is in flight',
    (tester) async {
      final server = _OdooDeskServer(
        docs: [_doc(id: 7, supplier: '乙供应商', status: 'approved')],
      );
      final release = Completer<void>();
      server.holdPost = release;
      server.script.add(
        _result(
          docId: 7,
          state: 'created',
          ok: true,
          remoteId: 88,
          retry: false,
          detail: '已创建 Odoo 供应商账单草稿 #88。',
        ),
      );
      await tester.runAsync(server.start);
      addTearDown(() => tester.runAsync(server.close));
      await _pumpDesk(tester, server);

      await tester.tap(find.byKey(const Key('nav-ledger')));
      await _pumpUntil(tester, _enabledOdooSend(7));
      await tester.tap(find.byKey(const Key('odoo-send-7')));
      await _pumpUntil(tester, find.text('发送中…'));
      await tester.tap(
        find.byKey(const Key('odoo-send-7')),
        warnIfMissed: false,
      );
      await _settle(tester, rounds: 8);
      expect(server.posts, hasLength(1));

      release.complete();
      await _pumpUntil(tester, find.text('草稿 #88'));
      expect(server.posts, hasLength(1));
      expect(find.byKey(const Key('odoo-send-7')), findsNothing);
      expect(jsonEncode(server.posts.single), '{"doc_ids":[7]}');

      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
    },
  );

  testWidgets('a late Odoo response from the previous workspace is ignored', (
    tester,
  ) async {
    final serverA = _OdooDeskServer(
      docs: [_doc(id: 1, supplier: '甲公司', status: 'approved')],
    );
    final serverB = _OdooDeskServer(
      docs: [_doc(id: 1, supplier: '乙公司', status: 'approved')],
    );
    final release = Completer<void>();
    serverA.holdPost = release;
    serverA.script.add(
      _result(
        docId: 1,
        state: 'created',
        ok: true,
        remoteId: 77,
        retry: false,
        detail: '已创建 Odoo 供应商账单草稿 #77。',
      ),
    );
    await tester.runAsync(serverA.start);
    await tester.runAsync(serverB.start);
    addTearDown(() => tester.runAsync(serverA.close));
    addTearDown(() => tester.runAsync(serverB.close));
    await _pumpDesk(tester, serverA);

    await tester.tap(find.byKey(const Key('nav-ledger')));
    await _pumpUntil(tester, _enabledOdooSend(1));
    await tester.tap(find.byKey(const Key('odoo-send-1')));
    await _pumpUntil(tester, find.text('发送中…'));

    await tester.tap(find.byKey(const Key('logout-button')));
    await _pumpUntil(tester, find.text('连接设置'));
    await tester.tap(find.text('连接设置'));
    await _pumpUntil(tester, find.byKey(const Key('workspace-address-field')));
    await tester.enterText(
      find.byKey(const Key('workspace-address-field')),
      serverB.origin.toString(),
    );
    await tester.tap(find.text('连接'));
    await _pumpUntil(tester, find.byKey(const Key('nav-ledger')));
    await tester.tap(find.byKey(const Key('nav-ledger')));
    await _pumpUntil(tester, find.text('乙公司'));
    await _pumpUntil(tester, _enabledOdooSend(1));
    expect(find.text('甲公司'), findsNothing);
    expect(find.textContaining('草稿 #77'), findsNothing);

    release.complete();
    await _settle(tester, rounds: 12);
    expect(find.text('乙公司'), findsOneWidget);
    expect(find.textContaining('草稿 #77'), findsNothing);
    expect(find.byKey(const Key('odoo-send-1')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  });
}

Future<void> _pumpDesk(WidgetTester tester, _OdooDeskServer server) async {
  tester.view.physicalSize = const Size(1440, 960);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final backend = DesktopBackendManager(initialOrigin: server.origin);
  await tester.pumpWidget(
    DesktopWorkbenchApp(
      backend: backend,
      api: DesktopApiClient(
        baseUri: server.origin,
        sessionStore: MemoryDesktopSessionStore(),
      ),
      updater: const DesktopUpdater(),
    ),
  );
  await _pumpUntil(tester, find.byKey(const Key('nav-ledger')));
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() ready, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (ready()) return;
  }
  final visible = find
      .byType(Text)
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .whereType<String>()
      .toList();
  fail('Timed out waiting for ledger condition. Visible text: $visible');
}

Finder _enabledOdooSend(int id) => find.byWidgetPredicate(
  (widget) =>
      widget is OutlinedButton &&
      widget.key == Key('odoo-send-$id') &&
      widget.onPressed != null,
);

Future<void> _pumpUntil(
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
  final visible = find
      .byType(Text)
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .whereType<String>()
      .toList();
  fail('Timed out waiting for $finder. Visible text: $visible');
}

Future<void> _settle(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
}

Map<String, dynamic> _doc({
  required int id,
  required String supplier,
  required String status,
}) => {
  'id': id,
  'digest': id.toString().padLeft(64, '0'),
  'name': 'invoice-$id.pdf',
  'kind': 'application/pdf',
  'created': '2026-12-01T10:00:00+08:00',
  'status': status,
  'fields': {
    'supplier': supplier,
    'date': '2026-12-01',
    'number': 'NO-$id',
    'item': '服务',
    'category': '技术服务',
    'total': '100.00',
    'tax': '6.00',
  },
  'source': 'PDF 文本',
  'pages': 1,
  'detail': '',
  'revision': 1,
  'approved': status == 'approved' ? '2026-12-02T10:00:00+08:00' : '',
  'approved_by': status == 'approved' ? 'finance@ledger.example.test' : '',
  'origin': '网页导入',
  'raw': '',
  'history': <Object>[],
  'periods': <String, String>{},
};

Map<String, dynamic> _result({
  required int docId,
  required String state,
  required bool retry,
  required String detail,
  bool ok = false,
  int? remoteId,
}) => {
  'doc_id': docId,
  'ok': ok,
  'state': state,
  'remote_id': remoteId,
  'retry': retry,
  'detail': detail,
};

class _OdooDeskServer {
  _OdooDeskServer({required this.docs});

  final List<Map<String, dynamic>> docs;
  final List<Map<String, dynamic>> posts = [];
  final List<List<String>> statusQueries = [];
  final List<Map<String, dynamic>> script = [];
  final Map<int, Map<String, dynamic>> stored = {};
  Completer<void>? holdPost;
  late final HttpServer server;

  Uri get origin => Uri(scheme: 'http', host: '127.0.0.1', port: server.port);

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method;
    if (method == 'GET' && path == '/api/auth/status') {
      await _json(req.response, {
        'initialized': true,
        'authenticated': true,
        'user': {
          'id': 1,
          'email': 'finance@ledger.example.test',
          'role': 'admin',
        },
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
    if (method == 'GET' && path == '/api/docs') {
      await _json(req.response, docs);
      return;
    }
    final detail = RegExp(r'^/api/docs/(\d+)/detail$').firstMatch(path);
    if (method == 'GET' && detail != null) {
      final id = int.parse(detail.group(1)!);
      await _json(req.response, docs.firstWhere((row) => row['id'] == id));
      return;
    }
    if (method == 'GET' &&
        (path.endsWith('/original') || path.contains('/page/'))) {
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType('image', 'png');
      req.response.add(base64Decode(_png1x1));
      await req.response.close();
      return;
    }
    if (method == 'GET' && path == '/api/odoo/vendor-bills') {
      final ids = req.uri.queryParametersAll['doc_id'] ?? const <String>[];
      statusQueries.add(ids);
      await _json(req.response, {
        'results': [
          for (final raw in ids)
            if (int.tryParse(raw) != null) _stored(int.parse(raw)),
        ],
      });
      return;
    }
    if (method == 'POST' && path == '/api/odoo/vendor-bills') {
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Map<String, dynamic>;
      posts.add(body);
      final gate = holdPost;
      holdPost = null;
      if (gate != null) await gate.future;
      final ids = (body['doc_ids'] as List).map(
        (item) => (item as num).toInt(),
      );
      final results = <Map<String, dynamic>>[];
      for (final id in ids) {
        final outcome = script.isEmpty ? _stored(id) : script.removeAt(0);
        stored[id] = outcome;
        results.add(outcome);
      }
      await _json(req.response, {'results': results});
      return;
    }
    await _json(req.response, {'detail': 'not found'}, status: 404);
  }

  Map<String, dynamic> _stored(int id) =>
      stored[id] ??
      _result(docId: id, state: 'none', retry: true, detail: '尚未发送到 Odoo。');

  Future<void> _json(HttpResponse res, Object? body, {int status = 200}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }
}
