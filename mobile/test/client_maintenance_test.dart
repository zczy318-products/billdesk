import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desk_style.dart';
import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_clients_panel.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_review_dialog.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _png =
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

  test('client parsing treats a missing active flag as active', () {
    final clients = parseClientList([
      {'id': 1, 'name': '甲', 'tax_id': 'T1'},
      {'id': 2, 'name': '乙', 'tax_id': '', 'active': false},
    ]);
    expect(clients.first.active, isTrue);
    expect(clients.last.active, isFalse);
  });

  test('discovery docs treat a missing locked flag as unlocked', () {
    final candidates = DiscoveryCandidate.listFromJson({
      'candidates': [
        {
          'key': 'tax:T1',
          'name': '甲公司',
          'docs': [
            {'id': 1, 'revision': 1, 'note': ''},
            {'id': 2, 'revision': 1, 'note': '另一方也是公司「丙公司」，勾选后归入这一方'},
            {'id': 3, 'revision': 1, 'note': '已锁定', 'locked': true},
          ],
        },
      ],
    });
    final docs = candidates.single.docs;
    expect([for (final doc in docs) doc.selectable], [true, true, false]);
    expect([for (final doc in docs) doc.needsConsent], [false, true, false]);
  });

  test('assign sends allow_two_client only when asked', () async {
    final bodies = <Map<String, dynamic>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      bodies.add(
        jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>,
      );
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'client': {'id': 4, 'name': '甲公司', 'tax_id': 'T1'},
          'created': false,
          'assigned': [1],
          'skipped': <Object>[],
        }),
      );
      await req.response.close();
    });
    final api = DesktopApiClient(
      baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: server.port),
      sessionStore: MemoryDesktopSessionStore(),
    );
    const doc = DiscoveryDoc(id: 1, revision: 2);
    await api.assignClients(clientId: 4, docs: const [doc]);
    await api.assignClients(
      name: '乙公司',
      taxId: '',
      docs: const [doc],
      allowTwoClient: true,
    );
    expect(bodies.first, {
      'client_id': 4,
      'docs': [
        {'id': 1, 'revision': 2},
      ],
    });
    expect(bodies.last['allow_two_client'], isTrue);
    expect(bodies.last['name'], '乙公司');
  });

  testWidgets('member discovers parties and files invoices to a client', (
    tester,
  ) async {
    _wide(tester);
    final api = _MaintenanceApi(
      clients: const [LedgerClient(id: 4, name: '甲公司', taxId: 'T1')],
      candidates: [_knownParty(), _newParty()],
    );
    var changed = 0;
    await _pumpPanel(tester, api, isAdmin: false, onChanged: () => changed++);

    await tester.tap(find.byKey(const Key('client-discover-button')));
    await _settle(tester);
    expect(api.discoverCalls, 1);
    expect(find.text('乙公司'), findsOneWidget);
    expect(find.textContaining('作为购买方 2 张 · 作为销售方 0 张'), findsOneWidget);
    expect(find.textContaining('未填税号'), findsWidgets);
    expect(find.text('已是公司'), findsOneWidget);

    await tester.tap(find.byKey(const Key('discover-candidate-tax:T1')));
    await tester.pump();
    expect(find.text('华东文具'), findsOneWidget);
    expect(find.text('购买方'), findsNWidgets(3));
    expect(find.text('待复核'), findsNWidgets(2));
    expect(find.text('已复核'), findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(find.byKey(const Key('discover-doc-check-11')))
          .value,
      isTrue,
    );
    expect(find.byKey(const Key('discover-doc-check-12')), findsNothing);
    expect(find.text('这张发票已锁定，请在复核里处理'), findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(find.byKey(const Key('discover-doc-check-15')))
          .value,
      isFalse,
    );
    expect(find.text('另一方也是公司「丙公司」，勾选后归入这一方'), findsOneWidget);
    expect(_noteColor(tester, 12), orange);
    expect(_noteColor(tester, 15), secondaryInk);
    expect(find.text('归入该公司（1 张）'), findsOneWidget);

    await tester.tap(find.byKey(const Key('discover-assign-tax:T1')));
    await _settle(tester);
    expect(api.assigns.single.clientId, 4);
    expect(api.assigns.single.docIds, [11]);
    expect(api.assigns.single.revisions, [3]);
    expect(api.assigns.single.allowTwoClient, isFalse);
    expect(find.text('已归入 1 张'), findsOneWidget);
    expect(api.discoverCalls, 2);
    expect(api.listAllCalls, 2);
    expect(changed, 1);
    expect(find.byKey(const Key('discover-candidate-tax:T1')), findsNothing);

    await tester.tap(find.byKey(const Key('discover-candidate-name:乙公司')));
    await tester.pump();
    final blocked = tester.widget<FilledButton>(
      find.byKey(const Key('discover-assign-name:乙公司')),
    );
    expect(blocked.onPressed, isNull);
    expect(find.text('添加公司需要管理员'), findsOneWidget);
  });

  testWidgets('ticking a two-client row confirms it in the assign request', (
    tester,
  ) async {
    _wide(tester);
    final api = _MaintenanceApi(
      clients: const [LedgerClient(id: 4, name: '甲公司', taxId: 'T1')],
      candidates: [_knownParty()],
    );
    await _pumpPanel(tester, api, isAdmin: false);
    await tester.tap(find.byKey(const Key('client-discover-button')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('discover-candidate-tax:T1')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('discover-doc-check-15')));
    await tester.pump();
    expect(find.text('归入该公司（2 张）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('discover-assign-tax:T1')));
    await _settle(tester);
    final call = api.assigns.single;
    expect(call.docIds, [11, 15]);
    expect(call.allowTwoClient, isTrue);
  });

  testWidgets('admin adds a discovered party as a client and sees skips', (
    tester,
  ) async {
    _wide(tester);
    final api = _MaintenanceApi(
      clients: const [],
      candidates: [_newParty()],
      skipReason: '发票 #13 已在别处更新，请刷新后重试',
    );
    await _pumpPanel(tester, api, isAdmin: true);
    await tester.tap(find.byKey(const Key('client-discover-button')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('discover-candidate-name:乙公司')));
    await tester.pump();
    expect(find.text('添加为公司并归入（2 张）'), findsOneWidget);

    await tester.tap(find.byKey(const Key('discover-doc-check-14')));
    await tester.pump();
    expect(find.text('添加为公司并归入（1 张）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('discover-assign-name:乙公司')));
    await _settle(tester);
    final call = api.assigns.single;
    expect(call.clientId, isNull);
    expect(call.name, '乙公司');
    expect(call.taxId, '');
    expect(call.docIds, [13]);
    expect(call.allowTwoClient, isFalse);
    expect(find.text('已归入 0 张；发票 #13 已在别处更新，请刷新后重试'), findsOneWidget);

    api.candidates = [];
    await tester.tap(find.byKey(const Key('client-discover-button')));
    await _settle(tester);
    expect(find.text('没有待归属的发票。'), findsOneWidget);
  });

  testWidgets('admin edits, deactivates, merges and deletes clients', (
    tester,
  ) async {
    _wide(tester);
    final api = _MaintenanceApi(
      clients: const [
        LedgerClient(id: 5, name: '乙公司', active: false),
        LedgerClient(id: 4, name: '甲公司', taxId: 'T4'),
        LedgerClient(id: 6, name: '丙公司'),
      ],
    );
    var changed = 0;
    final docs = [_doc(id: 1, clientId: '4')];
    await _pumpPanel(
      tester,
      api,
      isAdmin: true,
      docs: docs,
      onChanged: () => changed++,
    );
    expect(api.listAllCalls, 1);
    expect(find.byKey(const Key('client-inactive-5')), findsOneWidget);
    expect(find.byKey(const Key('client-inactive-4')), findsNothing);
    final y4 = tester.getTopLeft(find.byKey(const Key('client-row-4'))).dy;
    final y6 = tester.getTopLeft(find.byKey(const Key('client-row-6'))).dy;
    final y5 = tester.getTopLeft(find.byKey(const Key('client-row-5'))).dy;
    expect(y4 < y6 && y6 < y5, isTrue);

    await tester.tap(find.byKey(const Key('client-row-4')));
    await tester.pump();
    expect(
      tester
          .widget<OutlinedButton>(find.byKey(const Key('client-delete-4')))
          .onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const Key('client-edit-4')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('client-edit-name-4')),
      '甲公司（华东）',
    );
    await tester.enterText(find.byKey(const Key('client-edit-tax-4')), 'T44');
    await tester.tap(find.byKey(const Key('client-edit-save-4')));
    await _settle(tester);
    expect(api.updates.single, {'id': 4, 'name': '甲公司（华东）', 'tax_id': 'T44'});
    expect(find.text('甲公司（华东）'), findsOneWidget);
    expect(changed, 1);

    await tester.tap(find.byKey(const Key('client-toggle-active-4')));
    await _settle(tester);
    expect(api.updates.last, {'id': 4, 'active': false});
    expect(find.byKey(const Key('client-inactive-4')), findsOneWidget);
    await tester.tap(find.byKey(const Key('client-toggle-active-4')));
    await _settle(tester);
    expect(api.updates.last, {'id': 4, 'active': true});
    expect(changed, 3);

    final merge = tester.widget<DropdownButton<int>>(
      find.byKey(const Key('client-merge-4')),
    );
    expect([for (final item in merge.items!) item.value], [6]);
    await tester.tap(find.byKey(const Key('client-merge-4')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('丙公司').last);
    await tester.pumpAndSettle();
    expect(
      find.text('把「甲公司（华东）」的 1 份单据合并到「丙公司」？合并后「甲公司（华东）」会被删除。'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('client-merge-confirm')));
    await _settle(tester);
    expect(api.merges.single, (4, 6));
    expect(find.byKey(const Key('client-row-4')), findsNothing);
    expect(changed, 4);

    api.deleteConflict = '这家公司还有 2 张发票，请先合并或停用。';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DesktopClientsPanel(
              key: const Key('after-merge'),
              api: api,
              isAdmin: true,
              docs: const [],
              onChanged: () async => changed++,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const Key('client-row-6')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('client-delete-6')));
    await tester.pumpAndSettle();
    expect(find.text('删除公司「丙公司」？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('client-delete-confirm')));
    await _settle(tester);
    expect(api.deletes, [6]);
    expect(find.text('这家公司还有 2 张发票，请先合并或停用。'), findsOneWidget);
    expect(changed, 4);

    api.deleteConflict = null;
    await tester.tap(find.byKey(const Key('client-delete-6')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('client-delete-confirm')));
    await _settle(tester);
    expect(find.byKey(const Key('client-row-6')), findsNothing);
    expect(changed, 5);
  });

  testWidgets('members see deactivated clients but no maintenance actions', (
    tester,
  ) async {
    _wide(tester);
    final api = _MaintenanceApi(
      clients: const [
        LedgerClient(id: 4, name: '甲公司'),
        LedgerClient(id: 5, name: '乙公司', active: false),
      ],
    );
    await _pumpPanel(tester, api, isAdmin: false);
    expect(find.byKey(const Key('client-inactive-5')), findsOneWidget);
    await tester.tap(find.byKey(const Key('client-row-4')));
    await tester.pump();
    expect(find.byKey(const Key('client-invoices-empty-4')), findsOneWidget);
    expect(find.byKey(const Key('client-edit-4')), findsNothing);
    expect(find.byKey(const Key('client-merge-4')), findsNothing);
    expect(find.byKey(const Key('client-delete-4')), findsNothing);
  });

  testWidgets('pickers offer only active clients', (tester) async {
    _wide(tester);
    final api = _MaintenanceApi(
      clients: const [
        LedgerClient(id: 4, name: '甲公司'),
        LedgerClient(id: 5, name: '乙公司', active: false),
        LedgerClient(id: 6, name: '丙公司'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  pickUploadClientHint(context, api: api, selectedId: null),
              child: const Text('选择公司'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('选择公司'));
    await _settle(tester);
    expect(find.byKey(const Key('upload-client-4')), findsOneWidget);
    expect(find.byKey(const Key('upload-client-5')), findsNothing);
    expect(api.listActiveCalls, 1);

    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => DesktopReviewDialog(
                  api: api,
                  initialDoc: _doc(id: 9, clientId: '5', clientName: '乙公司'),
                  catalog: api.clients,
                  catalogPresence: ClientCatalogPresence.present,
                ),
              ),
              child: const Text('打开复核'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开复核'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('review-client-field'));
    await tester.scrollUntilVisible(
      field,
      120,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('review-field-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(tester.widget<DropdownButton<String>>(field).value, '5');
    expect(find.text('乙公司（已停用）'), findsOneWidget);
    final picker = tester.widget<DropdownButton<String>>(field);
    expect({for (final item in picker.items!) item.value}, {'4', '5', '6'});
  });

  testWidgets('inbox queue chips filter rows and advance to the next item', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = _QueueServer();
    await tester.runAsync(server.start);
    addTearDown(() => tester.runAsync(server.close));

    await tester.pumpWidget(
      DesktopWorkbenchApp(
        backend: DesktopBackendManager(initialOrigin: server.origin),
        api: DesktopApiClient(
          baseUri: server.origin,
          sessionStore: MemoryDesktopSessionStore(),
        ),
        updater: const DesktopUpdater(),
      ),
    );
    await _waitFor(tester, () => server.queueCalls == 1);
    await tester.tap(find.byKey(const Key('nav-inbox')));
    await _pumpUntil(tester, find.byKey(const Key('queue-chip-attribution')));
    // Entering the inbox from the overview reloads the queue once.
    await _waitFor(tester, () => server.queueCalls == 2);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('归属冲突 2'), findsOneWidget);
    expect(find.text('金额不一致 1'), findsOneWidget);
    expect(find.byKey(const Key('queue-chip-failed')), findsNothing);
    expect(find.byKey(const Key('doc-action-2')), findsOneWidget);
    expect(find.byKey(const Key('queue-issue-3')), findsNothing);

    await tester.tap(find.byKey(const Key('queue-chip-attribution')));
    await tester.pump();
    expect(find.byKey(const Key('doc-action-3')), findsOneWidget);
    expect(find.byKey(const Key('doc-action-1')), findsOneWidget);
    expect(find.byKey(const Key('doc-action-2')), findsNothing);
    expect(find.text('购买方和销售方都是公司'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('doc-action-3'))).dy <
          tester.getTopLeft(find.byKey(const Key('doc-action-1'))).dy,
      isTrue,
    );

    await tester.tap(find.byKey(const Key('doc-action-3')));
    await _pumpUntil(tester, find.byKey(const Key('review-save-draft-button')));
    await tester.tap(find.byKey(const Key('review-save-draft-button')));
    await _waitFor(tester, () => server.detailCalls.length == 2);
    await _pumpUntil(tester, find.byKey(const Key('review-save-draft-button')));
    expect(server.reviewed, [3]);
    expect(server.detailCalls, [3, 1]);

    await tester.tap(find.byKey(const Key('review-save-draft-button')));
    await _pumpUntil(tester, find.text('这一类异常已处理完'));
    expect(server.reviewed, [3, 1]);
    expect(find.byKey(const Key('review-save-draft-button')), findsNothing);
    expect(find.byKey(const Key('queue-chip-attribution')), findsNothing);
    expect(find.byKey(const Key('doc-action-2')), findsOneWidget);

    final calls = server.queueCalls;
    await tester.tap(find.byKey(const Key('nav-ledger')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('nav-inbox')));
    await _waitFor(tester, () => server.queueCalls == calls + 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  });
}

Color? _noteColor(WidgetTester tester, int id) =>
    tester.widget<Text>(find.byKey(Key('discover-doc-note-$id'))).style?.color;

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1440, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _pumpPanel(
  WidgetTester tester,
  _MaintenanceApi api, {
  required bool isAdmin,
  List<DesktopDoc> docs = const [],
  void Function()? onChanged,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: DesktopClientsPanel(
            api: api,
            isAdmin: isAdmin,
            docs: docs,
            onChanged: () async => onChanged?.call(),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  await _waitFor(tester, () => finder.evaluate().isNotEmpty, timeout: timeout);
}

Future<void> _waitFor(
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
  fail('Timed out. Visible text: $visible');
}

DesktopDoc _doc({
  required int id,
  required String clientId,
  String clientName = '',
}) {
  return DesktopDoc(
    id: id,
    digest: 'd' * 64,
    name: 'f$id.png',
    kind: 'image/png',
    created: '2026-03-18T10:00:00+08:00',
    status: 'review',
    fields: {
      'supplier': '华东文具',
      'date': '2026-03-18',
      'number': 'N-$id',
      'total': '10.00',
      'currency': 'CNY',
      'client_id': clientId,
      'client_name': clientName,
    },
    source: '网页导入',
    pages: 1,
    detail: '',
    revision: 1,
    approved: '',
    origin: '网页导入',
  );
}

DiscoveryCandidate _knownParty() => const DiscoveryCandidate(
  key: 'tax:T1',
  name: '甲公司',
  taxId: 'T1',
  clientId: 4,
  buyerCount: 2,
  docs: [
    DiscoveryDoc(
      id: 11,
      revision: 3,
      status: 'review',
      role: 'buyer',
      number: 'A-11',
      supplier: '华东文具',
      total: '10.00',
      currency: 'CNY',
    ),
    DiscoveryDoc(
      id: 12,
      revision: 1,
      status: 'approved',
      role: 'buyer',
      number: 'A-12',
      supplier: '华北物流',
      total: '20.00',
      note: '这张发票已锁定，请在复核里处理',
      locked: true,
    ),
    DiscoveryDoc(
      id: 15,
      revision: 4,
      status: 'review',
      role: 'buyer',
      number: 'A-15',
      supplier: '华南设备',
      total: '30.00',
      note: '另一方也是公司「丙公司」，勾选后归入这一方',
    ),
  ],
);

DiscoveryCandidate _newParty() => const DiscoveryCandidate(
  key: 'name:乙公司',
  name: '乙公司',
  sellerCount: 2,
  docs: [
    DiscoveryDoc(id: 13, revision: 1, status: 'review', role: 'seller'),
    DiscoveryDoc(id: 14, revision: 2, status: 'review', role: 'seller'),
  ],
);

class _AssignCall {
  final int? clientId;
  final String name;
  final String taxId;
  final List<int> docIds;
  final List<int> revisions;
  final bool allowTwoClient;

  const _AssignCall({
    required this.clientId,
    required this.name,
    required this.taxId,
    required this.docIds,
    required this.revisions,
    required this.allowTwoClient,
  });
}

class _MaintenanceApi extends DesktopApiClient {
  List<LedgerClient> clients;
  List<DiscoveryCandidate> candidates;
  final String skipReason;
  String? deleteConflict;
  int listAllCalls = 0;
  int listActiveCalls = 0;
  int discoverCalls = 0;
  final List<_AssignCall> assigns = [];
  final List<Map<String, Object>> updates = [];
  final List<(int, int)> merges = [];
  final List<int> deletes = [];

  _MaintenanceApi({
    required this.clients,
    this.candidates = const [],
    this.skipReason = '',
  }) : super(
         baseUri: Uri.parse('http://127.0.0.1:9'),
         sessionStore: MemoryDesktopSessionStore(),
       );

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async {
    if (all) {
      listAllCalls++;
      return clients;
    }
    listActiveCalls++;
    return [
      for (final client in clients)
        if (client.active) client,
    ];
  }

  @override
  Future<LedgerClient> updateClient(
    int id, {
    String? name,
    String? taxId,
    bool? active,
  }) async {
    updates.add({'id': id, 'name': ?name, 'tax_id': ?taxId, 'active': ?active});
    late LedgerClient updated;
    clients = [
      for (final client in clients)
        if (client.id == id)
          updated = LedgerClient(
            id: id,
            name: name ?? client.name,
            taxId: taxId ?? client.taxId,
            active: active ?? client.active,
          )
        else
          client,
    ];
    return updated;
  }

  @override
  Future<int> mergeClient(int id, int into) async {
    merges.add((id, into));
    clients = [
      for (final client in clients)
        if (client.id != id) client,
    ];
    return 1;
  }

  @override
  Future<void> deleteClient(int id) async {
    deletes.add(id);
    final conflict = deleteConflict;
    if (conflict != null) throw DesktopApiException(409, conflict);
    clients = [
      for (final client in clients)
        if (client.id != id) client,
    ];
  }

  @override
  Future<List<DiscoveryCandidate>> discoverClients() async {
    discoverCalls++;
    return candidates;
  }

  @override
  Future<AssignResult> assignClients({
    int? clientId,
    String name = '',
    String taxId = '',
    required List<DiscoveryDoc> docs,
    bool allowTwoClient = false,
  }) async {
    assigns.add(
      _AssignCall(
        clientId: clientId,
        name: name,
        taxId: taxId,
        docIds: [for (final doc in docs) doc.id],
        revisions: [for (final doc in docs) doc.revision],
        allowTwoClient: allowTwoClient,
      ),
    );
    final client = clientId == null
        ? LedgerClient(id: 20, name: name, taxId: taxId)
        : clients.firstWhere((c) => c.id == clientId);
    if (clientId == null) clients = [...clients, client];
    if (skipReason.isNotEmpty) {
      return AssignResult(
        client: client,
        created: clientId == null,
        skipped: [AssignSkip(id: docs.first.id, reason: skipReason)],
      );
    }
    candidates = [
      for (final candidate in candidates)
        if (candidate.clientId != clientId || clientId == null) candidate,
    ];
    return AssignResult(
      client: client,
      created: clientId == null,
      assigned: [for (final doc in docs) doc.id],
    );
  }

  @override
  Future<Uint8List> docOriginal(int id) async => base64Decode(_png);
}

/// Minimal workspace serving docs, the review queue and draft saves.
class _QueueServer {
  late final HttpServer server;
  int queueCalls = 0;
  final List<int> detailCalls = [];
  final List<int> reviewed = [];
  final Map<int, Map<String, dynamic>> docs = {
    for (final id in [3, 2, 1]) id: _serverDoc(id),
  };
  final List<Map<String, dynamic>> queue = [
    {
      'id': 3,
      'revision': 1,
      'kinds': ['attribution'],
      'issues': ['购买方和销售方都是公司'],
    },
    {
      'id': 2,
      'revision': 1,
      'kinds': ['amount'],
      'issues': ['税额加金额与合计不一致'],
    },
    {
      'id': 1,
      'revision': 1,
      'kinds': ['attribution'],
      'issues': ['与上传时指定的公司不一致'],
    },
  ];

  Uri get origin => Uri(scheme: 'http', host: '127.0.0.1', port: server.port);

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  static Map<String, dynamic> _serverDoc(int id) => {
    'id': id,
    'digest': id.toString().padLeft(64, '0'),
    'name': 'invoice-$id.png',
    'kind': 'image/png',
    'created': '2026-12-0${id}T10:00:00+08:00',
    'status': 'review',
    'fields': {
      'supplier': '供应商 $id',
      'date': '2026-12-01',
      'number': 'NO-$id',
      'item': '服务',
      'category': '技术服务',
      'total': '100.00',
      'tax': '6.00',
    },
    'source': 'PaddleOCR',
    'pages': 1,
    'detail': '',
    'revision': 1,
    'approved': '',
    'origin': '网页导入',
    'raw': '',
    'history': <Object>[],
    'periods': <String, String>{},
  };

  Map<String, int> _counts() {
    final counts = {for (final kind in ReviewQueueData.kindOrder) kind: 0};
    for (final item in queue) {
      for (final kind in item['kinds'] as List) {
        counts[kind as String] = counts[kind]! + 1;
      }
    }
    return counts;
  }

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
    if (method == 'GET' && path == '/api/docs') {
      await _json(req.response, docs.values.toList());
      return;
    }
    if (method == 'GET' && path == '/api/review-queue') {
      queueCalls++;
      await _json(req.response, {'items': queue, 'counts': _counts()});
      return;
    }
    final detail = RegExp(r'^/api/docs/(\d+)/detail$').firstMatch(path);
    if (method == 'GET' && detail != null) {
      final id = int.parse(detail.group(1)!);
      detailCalls.add(id);
      await _json(req.response, docs[id]);
      return;
    }
    final review = RegExp(r'^/api/docs/(\d+)/review$').firstMatch(path);
    if (method == 'POST' && review != null) {
      final id = int.parse(review.group(1)!);
      await utf8.decoder.bind(req).join();
      reviewed.add(id);
      final doc = docs[id]!;
      doc['revision'] = (doc['revision'] as int) + 1;
      queue.removeWhere((item) => item['id'] == id);
      await _json(req.response, {'ok': true});
      return;
    }
    if (method == 'GET' &&
        (path.endsWith('/original') || path.contains('/page/'))) {
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType('image', 'png');
      req.response.add(base64Decode(_png));
      await req.response.close();
      return;
    }
    await _json(req.response, {'detail': 'not found'}, status: 404);
  }

  Future<void> _json(HttpResponse res, Object? body, {int status = 200}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }
}
