import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_clients_panel.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_review_dialog.dart';
import 'package:billdesk_mobile/workspace_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

void main() {
  HttpOverrides? savedOverrides;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  test('classification helpers keep hints, tags, and review flags exact', () {
    const conflict = DocClassification(
      status: 'conflict',
      reason: '抬头不同',
      hintId: 2,
      candidates: [
        ClientCandidate(id: 1, name: '甲公司'),
        ClientCandidate(id: 2, name: '乙公司'),
      ],
    );
    expect(
      displayedClientId(
        fields: const {'client_id': '1'},
        classification: conflict,
      ),
      '1',
    );
    expect(
      displayedClientId(
        fields: const {'client_id': ''},
        classification: conflict,
      ),
      '',
    );
    expect(clientHintCaption(conflict), '上传时指定的公司：乙公司');
    expect(
      clientHintCaption(
        const DocClassification(status: 'conflict', reason: '', hintId: 9),
      ),
      '上传时指定的公司编号 9',
    );

    expect(
      clientResolutionBlock(
        approve: false,
        confirmClient: false,
        classificationStatus: 'conflict',
        originalClientId: '1',
        editedClientId: '',
      ),
      isNull,
    );
    expect(
      clientResolutionBlock(
        approve: true,
        confirmClient: false,
        classificationStatus: 'conflict',
        originalClientId: '1',
        editedClientId: '1',
      ),
      '请勾选确认，才会按所选公司入账',
    );
    expect(
      clientResolutionBlock(
        approve: true,
        confirmClient: true,
        classificationStatus: 'ambiguous',
        originalClientId: '',
        editedClientId: '',
      ),
      '请选择公司后再确认',
    );
    expect(
      clientResolutionBlock(
        approve: true,
        confirmClient: true,
        classificationStatus: 'conflict',
        originalClientId: '1',
        editedClientId: '2',
      ),
      isNull,
    );
    expect(
      clientResolutionBlock(
        approve: true,
        confirmClient: false,
        classificationStatus: 'matched',
        originalClientId: '',
        editedClientId: '',
      ),
      isNull,
    );
    expect(
      clientResolutionBlock(
        approve: true,
        confirmClient: false,
        classificationStatus: 'manual',
        originalClientId: '4',
        editedClientId: '5',
      ),
      '请勾选确认，才会按所选公司入账',
    );
    expect(
      clientResolutionBlock(
        approve: true,
        confirmClient: false,
        classificationStatus: null,
        originalClientId: '1',
        editedClientId: '0',
      ),
      '请选择公司后再确认',
    );

    expect(
      reviewRequestExtras(
        confirmClient: false,
        rememberRule: false,
        ruleKeyword: '复印纸',
      ),
      isEmpty,
    );
    expect(
      reviewRequestExtras(
        confirmClient: true,
        rememberRule: true,
        ruleKeyword: ' 复印纸 ',
      ),
      {'confirm_client': true, 'remember_rule': true, 'rule_keyword': '复印纸'},
    );
    expect(
      canRememberClientRule(clientId: '3', supplier: '文具行', keyword: '复印纸'),
      isTrue,
    );
    expect(
      canRememberClientRule(clientId: '', supplier: '文具行', keyword: '复印纸'),
      isFalse,
    );
    expect(
      canRememberClientRule(clientId: '3', supplier: '文具行', keyword: ' '),
      isFalse,
    );

    expect(pathWithDocFilter('/api/docs', const DocFilter()), '/api/docs');
    expect(pathWithDocFilter('/api/export', const DocFilter()), '/api/export');
    expect(
      pathWithDocFilter('/api/export.csv', const DocFilter()),
      '/api/export.csv',
    );
    final filtered = pathWithDocFilter(
      '/api/export.csv',
      const DocFilter(
        clientId: '3',
        invoiceKind: '专票',
        direction: 'purchase',
        category: '办公采购',
        tag: '华东',
      ),
    );
    final parsed = Uri.parse('http://127.0.0.1$filtered');
    expect(parsed.path, '/api/export.csv');
    expect(parsed.queryParameters, {
      'client_id': '3',
      'invoice_kind': '专票',
      'direction': 'purchase',
      'category': '办公采购',
      'tag': '华东',
    });

    expect(normalizeTagList('华东,华东， 华北;华北\n华南'), '华东,华北,华南');
    expect(normalizeTagList('Office, office'), 'Office');
    expect(tagListContainsExact('华东, 华北', '华东'), isTrue);
    expect(tagListContainsExact('华东项目', '华东'), isFalse);
    const fields = {
      'client_id': '3',
      'invoice_kind': '专票',
      'direction': 'purchase',
      'category': '办公采购',
      'tags': '华东,华北',
    };
    expect(
      docFieldsMatchFilter(
        fields,
        const DocFilter(clientId: '3', tag: '华东', direction: 'purchase'),
      ),
      isTrue,
    );
    expect(
      docFieldsMatchFilter(fields, const DocFilter(clientId: '3', tag: '华南')),
      isFalse,
    );
    expect(
      docFieldsMatchFilter(fields, const DocFilter(invoiceKind: '普票')),
      isFalse,
    );
    expect(
      documentShowsClassification(const {'category': '办公采购'}, null),
      isFalse,
    );
    expect(documentShowsClassification(const {'tags': '华东'}, null), isTrue);
    expect(
      documentShowsClassification(
        const {},
        const DocClassification(status: 'unassigned', reason: ''),
      ),
      isTrue,
    );

    final parsedClass = DocClassification.tryParse(
      jsonEncode({
        'status': 'ambiguous',
        'reason': '两个税号',
        'candidates': [
          {'id': 3, 'name': '甲公司'},
          {'id': 0, 'name': '跳过'},
          'bad',
        ],
      }),
    );
    expect(parsedClass!.status, 'ambiguous');
    expect(parsedClass.hintId, isNull);
    expect(parsedClass.candidates.single.id, 3);
    expect(DocClassification.tryParse(''), isNull);
    expect(DocClassification.tryParse('{'), isNull);

    final clients = parseClientList([
      {'id': 0, 'name': '无效'},
      {'id': 4, 'name': '丁公司', 'tax_id': 'T4'},
      'nope',
    ]);
    expect(clients.single.taxId, 'T4');
    expect(
      ClientCatalogSnapshot.presenceFromToken('absent'),
      ClientCatalogPresence.absent,
    );
    expect(
      const ClientCatalogSnapshot(
        presence: ClientCatalogPresence.unknown,
      ).presenceToken,
      '',
    );

    final choices = clientChoices(
      selectedId: '9',
      selectedName: '',
      candidates: const [ClientCandidate(id: 1, name: '旧名')],
      catalog: const [LedgerClient(id: 1, name: '甲公司', taxId: 'T')],
    );
    expect(choices.map((item) => item.name), ['公司 9', '甲公司']);
    expect(clientNameFor('1', choices, '回退'), '甲公司');
    expect(
      classificationSummary(fields: fields, classification: parsedClass),
      '待确认（多家公司） · 采购 · 专票 · 华东,华北 · 两个税号',
    );
    expect(directionLabel('sale'), '销售');
    expect(classificationStatusLabel('manual'), '人工指定');
  });

  test('bill and desktop rows keep new fields optional', () {
    final stored = Bill.fromRow({
      'id': 1,
      'digest': 'a' * 64,
      'name': 'paper.png',
      'path': 'paper.img',
      'state': 'review',
      'raw': '',
      'error': '',
      'approvedAt': '',
      'fields': jsonEncode({
        'supplier': '沪东文具商行',
        'date': '2026-03-18',
        'total': '113.00',
        'client_id': '4',
      }),
      'clientHint': 7,
      'classificationJson': jsonEncode({
        'status': 'conflict',
        'reason': '提示不同',
        'candidates': [
          {'id': 4, 'name': '甲公司'},
        ],
        'hint_id': 8,
      }),
    });
    expect(stored.clientHint, 7);
    expect(stored.classification!.hintId, 8);
    expect(
      displayedClientId(
        fields: stored.fields,
        classification: stored.classification,
      ),
      '4',
    );
    expect(stored.fields['date'], '2026-03-18');
    expect(stored.fields['total'], '113.00');

    final legacy = Bill.fromRow({
      'id': 2,
      'name': 'old.png',
      'path': 'old.img',
      'state': 'review',
      'raw': '',
      'error': '',
      'approvedAt': '',
      'fields': jsonEncode({'supplier': '旧供应商', 'total': '1.00'}),
    });
    expect(legacy.clientHint, isNull);
    expect(legacy.classification, isNull);
    expect(
      Bill.fromRow({
        ...{
          'id': 3,
          'name': 'n.png',
          'path': 'n.img',
          'state': 'review',
          'raw': '',
          'error': '',
          'approvedAt': '',
          'fields': '{}',
        },
        'clientHint': 0,
        'classificationJson': '',
      }).clientHint,
      isNull,
    );

    final doc = DesktopDoc.fromJson({
      'id': 6,
      'name': 'a.png',
      'fields': {'client_id': ' 3 ', 'total': '10.00', 'date': '2026-01-02'},
      'classification': {
        'status': 'matched',
        'reason': '税号一致',
        'candidates': [
          {'id': 3, 'name': '甲公司'},
        ],
        'hint_id': 3,
      },
    });
    expect(doc.fields['client_id'], '3');
    expect(doc.fields['total'], '10.00');
    expect(doc.classification!.status, 'matched');
    expect(doc.classification!.hintId, 3);
    expect(DesktopDoc.fromJson({'id': 7}).classification, isNull);
  });

  test(
    'desktop and phone clients omit unset hints, flags, and filters',
    () async {
      final desktopServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final phoneServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final dir = await Directory.systemTemp.createTemp(
        'billdesk-client-hint-',
      );
      final scan = File('${dir.path}/scan.png');
      await scan.writeAsBytes(const [1, 2, 3]);
      var clientsMissing = false;
      final desktopHits = <_Hit>[];
      final phoneHits = <_Hit>[];
      try {
        desktopServer.listen((req) async {
          final hit = await _Hit.capture(req);
          desktopHits.add(hit);
          if (!_hasSession(req)) {
            await _json(req, {'detail': '请先登录'}, status: 401);
            return;
          }
          await _serve(req, hit, clientsMissing: clientsMissing);
        });
        phoneServer.listen((req) async {
          final hit = await _Hit.capture(req);
          phoneHits.add(hit);
          if (req.headers.value('authorization') != 'Bearer device-token') {
            await _json(req, {'detail': '未配对'}, status: 401);
            return;
          }
          await _serve(req, hit, clientsMissing: clientsMissing);
        });

        final origin = Uri.parse('http://127.0.0.1:${desktopServer.port}');
        final store = MemoryDesktopSessionStore();
        await store.saveSessionCookie(origin, 'desk-session');
        final api = DesktopApiClient(baseUri: origin, sessionStore: store);

        final listed = await api.listClients();
        expect(listed.single.name, '甲公司');
        expect(listed.single.taxId, '91310000');
        final created = await api.createClient(name: '戊公司', taxId: 'T8');
        expect(created.id, 8);
        expect(created.taxId, 'T8');
        final create = desktopHits.lastWhere(
          (hit) => hit.path == '/api/clients' && hit.method == 'POST',
        );
        expect(jsonDecode(create.bodyText), {'name': '戊公司', 'tax_id': 'T8'});

        final docs = await api.listDocs();
        expect(docs.single.classification!.reason, '税号一致');
        expect(
          desktopHits.lastWhere((hit) => hit.path == '/api/docs').query,
          isEmpty,
        );
        await api.listDocs(
          filter: const DocFilter(clientId: '4', category: '办公采购', tag: '华东'),
        );
        expect(desktopHits.last.query, {
          'client_id': '4',
          'category': '办公采购',
          'tag': '华东',
        });

        await api.importFile(
          filename: 'receipt.png',
          bytes: Uint8List.fromList(const [9, 9, 9]),
        );
        expect(desktopHits.last.bodyText.contains('client_hint'), isFalse);
        await api.importFile(
          filename: 'receipt.png',
          bytes: Uint8List.fromList(const [9, 9, 9]),
          clientHint: 4,
        );
        expect(
          desktopHits.last.bodyText.contains('name="client_hint"'),
          isTrue,
        );
        expect(desktopHits.last.bodyText.contains('4'), isTrue);

        await api.reviewDoc(
          id: 4,
          revision: 2,
          fields: const {
            'supplier': '甲',
            'total': '1.00',
            'date': '2026-03-18',
          },
          approve: false,
        );
        var review =
            jsonDecode(desktopHits.last.bodyText) as Map<String, dynamic>;
        expect(review.keys.toSet(), {
          'fields',
          'revision',
          'approve',
          'category_manual',
        });
        expect(review['fields']['total'], '1.00');

        await api.reviewDoc(
          id: 4,
          revision: 2,
          fields: const {
            'supplier': '甲',
            'client_id': '2',
            'direction': 'sale',
            'invoice_kind': '专票',
            'category': '办公采购',
            'tags': '华东',
            'date': '2026-03-18',
            'total': '1.00',
          },
          approve: true,
          confirmClient: true,
          rememberRule: true,
          ruleKeyword: ' 复印纸 ',
        );
        review = jsonDecode(desktopHits.last.bodyText) as Map<String, dynamic>;
        expect(review['confirm_client'], isTrue);
        expect(review['remember_rule'], isTrue);
        expect(review['rule_keyword'], '复印纸');
        expect(review['fields']['client_id'], '2');
        expect(review['fields']['date'], '2026-03-18');

        final excel = await api.exportExcel();
        expect(excel, [1, 2, 3]);
        expect(desktopHits.last.path, '/api/export');
        expect(desktopHits.last.query, isEmpty);
        final csv = await api.exportCsv(
          filter: const DocFilter(direction: 'purchase', invoiceKind: '专票'),
        );
        expect(csv, [4, 5, 6]);
        expect(desktopHits.last.path, '/api/export.csv');
        expect(desktopHits.last.query, {
          'direction': 'purchase',
          'invoice_kind': '专票',
        });

        clientsMissing = true;
        await expectLater(
          api.listClients(),
          throwsA(
            isA<DesktopApiException>().having(
              (err) => err.statusCode,
              'status',
              404,
            ),
          ),
        );

        final phone = DeskClient.forTesting(
          address: Uri.parse('http://127.0.0.1:${phoneServer.port}'),
          fingerprint: 'ab' * 32,
          token: 'device-token',
        );
        clientsMissing = false;
        final phoneClients = await phone.listClients();
        expect(phoneClients!.single.id, 4);
        await phone.list();
        expect(phoneHits.last.path, '/api/docs');
        expect(phoneHits.last.query, isEmpty);
        await phone.list(
          filter: const DocFilter(clientId: '4', tag: '华东'),
        );
        expect(phoneHits.last.query, {'client_id': '4', 'tag': '华东'});

        await phone.submit(scan, 'scan.png', const {'total': '8.00'}, '原文');
        expect(phoneHits.last.bodyText.contains('client_hint'), isFalse);
        expect(phoneHits.last.bodyText.contains('8.00'), isTrue);
        await phone.submit(
          scan,
          'scan.png',
          const {'total': '8.00', 'date': '2026-03-18'},
          '原文',
          clientHint: 4,
        );
        expect(phoneHits.last.bodyText.contains('name="client_hint"'), isTrue);

        await phone.review(9, 1, const {
          'supplier': '甲',
          'total': '8.00',
        }, false);
        var phoneReview =
            jsonDecode(
                  phoneHits
                      .lastWhere((hit) => hit.path == '/api/docs/9/review')
                      .bodyText,
                )
                as Map<String, dynamic>;
        expect(phoneReview.containsKey('confirm_client'), isFalse);
        expect(phoneReview.containsKey('remember_rule'), isFalse);
        expect(phoneReview['fields']['total'], '8.00');

        await phone.review(
          9,
          1,
          const {'supplier': '甲', 'client_id': '4', 'category': '办公采购'},
          true,
          confirmClient: true,
          rememberRule: true,
          ruleKeyword: '复印纸',
        );
        phoneReview =
            jsonDecode(
                  phoneHits
                      .lastWhere((hit) => hit.path == '/api/docs/9/review')
                      .bodyText,
                )
                as Map<String, dynamic>;
        expect(phoneReview['confirm_client'], isTrue);
        expect(phoneReview['remember_rule'], isTrue);
        expect(phoneReview['rule_keyword'], '复印纸');
        expect(phoneReview['approve'], isTrue);

        clientsMissing = true;
        expect(await phone.listClients(), isNull);
      } finally {
        await desktopServer.close(force: true);
        await phoneServer.close(force: true);
        await dir.delete(recursive: true);
      }
    },
  );

  testWidgets('client catalog is readable by members and created by admins', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _CatalogApi(
      clients: const [LedgerClient(id: 4, name: '丁公司', taxId: 'T4')],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DesktopClientsPanel(api: api, isAdmin: false)),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const Key('client-row-4')), findsOneWidget);
    expect(find.text('成员可以查看公司名录。添加公司需要管理员。'), findsOneWidget);
    expect(find.byKey(const Key('client-create-button')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DesktopClientsPanel(api: api, isAdmin: true)),
      ),
    );
    await _settle(tester);
    await tester.enterText(find.byKey(const Key('client-name-field')), '戊公司');
    await tester.enterText(find.byKey(const Key('client-tax-field')), 'T8');
    await tester.tap(find.byKey(const Key('client-create-button')));
    await _settle(tester);
    expect(api.posted, {'name': '戊公司', 'tax_id': 'T8'});
    expect(find.byKey(const Key('client-row-8')), findsOneWidget);
    expect(find.text('税号  T8'), findsOneWidget);
  });

  testWidgets('missing catalog is distinct from an empty catalog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopClientsPanel(
            key: const Key('catalog-absent'),
            api: _CatalogApi(statusCode: 404),
            isAdmin: true,
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const Key('client-catalog-absent')), findsOneWidget);
    expect(find.byKey(const Key('client-create-button')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopClientsPanel(
            key: const Key('catalog-empty'),
            api: _CatalogApi(),
            isAdmin: true,
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const Key('client-catalog-empty')), findsOneWidget);
    expect(find.byKey(const Key('client-create-button')), findsOneWidget);
  });

  testWidgets('client row opens pending and approved invoices in place', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _CatalogApi(
      clients: const [
        LedgerClient(id: 4, name: '丁公司', taxId: 'T4'),
        LedgerClient(id: 7, name: '空公司'),
      ],
    );
    final opened = <int>[];
    var docs = <DesktopDoc>[
      _panelDoc(
        id: 1,
        clientId: '4',
        supplier: '甲店',
        number: 'A-1',
        total: '10.00',
        status: 'review',
      ),
      _panelDoc(
        id: 2,
        clientId: '4',
        supplier: '乙店',
        number: 'A-2',
        total: '20.50',
        status: 'approved',
      ),
      _panelDoc(
        id: 3,
        clientId: '',
        supplier: '无主',
        number: 'Z-1',
        total: '1.00',
        status: 'review',
      ),
      _panelDoc(
        id: 5,
        clientId: '41',
        supplier: '近似',
        number: 'N-1',
        total: '2.00',
        status: 'review',
        clientName: '丁公司',
      ),
      _panelDoc(
        id: 8,
        clientId: '9',
        supplier: '别人',
        number: 'B-1',
        total: '3.00',
        status: 'approved',
        clientName: '丁公司',
      ),
    ];

    Future<void> pumpPanel() {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopClientsPanel(
              api: api,
              isAdmin: false,
              docs: docs,
              onOpenDocumentReview: (id) async => opened.add(id),
            ),
          ),
        ),
      );
    }

    bool rowFocused(Key key) {
      final context = tester.binding.focusManager.primaryFocus?.context;
      if (context == null) return false;
      if (context.widget.key == key) return true;
      var found = false;
      context.visitAncestorElements((element) {
        if (element.widget.key == key) found = true;
        return !found;
      });
      return found;
    }

    await pumpPanel();
    await _settle(tester);
    expect(
      tester.widget<Text>(find.byKey(const Key('client-invoice-count-4'))).data,
      '2 份',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('client-invoice-count-7'))).data,
      '0 份',
    );
    expect(find.byKey(const Key('client-invoice-1')), findsNothing);
    expect(
      tester.getSemantics(find.byKey(const Key('client-row-4'))),
      isSemantics(isButton: true, isFocusable: true, hasTapAction: true),
    );

    for (var i = 0; i < 8 && !rowFocused(const Key('client-row-4')); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(rowFocused(const Key('client-row-4')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(find.text('供应商'), findsOneWidget);
    expect(find.text('发票号码'), findsOneWidget);
    expect(find.text('含税金额'), findsOneWidget);
    expect(
      tester.getTopRight(find.text('含税金额')).dx,
      tester.getTopRight(find.byKey(const Key('client-invoice-amount-1'))).dx,
    );
    expect(find.text('甲店'), findsOneWidget);
    expect(find.text('A-1'), findsOneWidget);
    expect(find.text('¥ 10.00'), findsOneWidget);
    expect(find.text('待复核'), findsOneWidget);
    expect(find.text('乙店'), findsOneWidget);
    expect(find.text('A-2'), findsOneWidget);
    expect(find.text('¥ 20.50'), findsOneWidget);
    expect(find.text('已复核'), findsOneWidget);
    expect(find.text('无主'), findsNothing);
    expect(find.text('近似'), findsNothing);
    expect(find.text('别人'), findsNothing);

    await tester.tap(find.byKey(const Key('client-invoice-1')));
    await tester.pump();
    expect(opened, [1]);
    expect(find.byKey(const Key('client-invoice-2')), findsOneWidget);

    docs = [
      _panelDoc(
        id: 2,
        clientId: '4',
        supplier: '乙店',
        number: 'A-2',
        total: '20.50',
        status: 'approved',
      ),
      _panelDoc(
        id: 6,
        clientId: ' 4 ',
        supplier: '带空格',
        number: 'A-9',
        total: '4.00',
        status: 'review',
      ),
      _panelDoc(
        id: 9,
        clientId: '4',
        supplier: '新店',
        number: 'A-6',
        total: '3.00',
        status: 'review',
      ),
    ];
    await pumpPanel();
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const Key('client-invoice-count-4'))).data,
      '2 份',
    );
    expect(find.text('甲店'), findsNothing);
    expect(find.text('带空格'), findsNothing);
    expect(find.text('新店'), findsOneWidget);
    expect(find.text('A-6'), findsOneWidget);
    expect(find.byKey(const Key('client-invoice-2')), findsOneWidget);

    await tester.tap(find.byKey(const Key('client-row-7')));
    await tester.pump();
    expect(find.byKey(const Key('client-invoices-empty-7')), findsOneWidget);
    expect(find.byKey(const Key('client-invoice-2')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopClientsPanel(
            key: const Key('absent-with-docs'),
            api: _CatalogApi(statusCode: 404),
            isAdmin: false,
            docs: docs,
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const Key('client-catalog-absent')), findsOneWidget);
    expect(find.byKey(const Key('client-invoice-2')), findsNothing);
    expect(find.byKey(const Key('client-invoice-count-4')), findsNothing);
  });

  testWidgets(
    'upload hint is optional and stays unset when the catalog is absent',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ClientHintSelection? picked;
      final present = _CatalogApi(
        clients: const [LedgerClient(id: 4, name: '丁公司', taxId: 'T4')],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  picked = await pickUploadClientHint(
                    context,
                    api: present,
                    selectedId: null,
                  );
                },
                child: const Text('选择公司'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('选择公司'));
      await _settle(tester);
      expect(find.text('只作为识别提示。如果票据上的公司不同，需要人工确认，不会自动改掉。'), findsOneWidget);
      await tester.tap(find.byKey(const Key('upload-client-4')));
      await _settle(tester);
      expect(picked!.id, 4);
      expect(picked!.name, '丁公司');

      final absent = _CatalogApi(statusCode: 404);
      await tester.pumpWidget(
        MaterialApp(
          key: const Key('absent-upload'),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  picked = await pickUploadClientHint(
                    context,
                    api: absent,
                    selectedId: 4,
                  );
                },
                child: const Text('选择公司'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('选择公司'));
      await _settle(tester);
      expect(find.byKey(const Key('upload-catalog-absent')), findsOneWidget);
      Navigator.of(
        tester.element(find.byKey(const Key('upload-catalog-absent'))),
      ).pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('upload-catalog-absent')), findsNothing);
    },
  );

  testWidgets(
    'conflict review keeps the field client until a person confirms',
    (tester) async {
      final api = _ReviewDouble();
      await _openReview(tester, api, _conflictDoc());
      expect(api.catalogLoads, 1);
      final dropdown = tester.widget<DropdownButton<String>>(
        find.byKey(const Key('review-client-field')),
      );
      expect(dropdown.value, '1');
      expect(find.text('上传时指定的公司：乙公司'), findsOneWidget);
      expect(find.textContaining('与所选公司不一致'), findsOneWidget);

      await tester.tap(find.byKey(const Key('review-approve-button')));
      await _settle(tester);
      expect(api.reviews, isEmpty);
      expect(find.text('请勾选确认，才会按所选公司入账'), findsOneWidget);

      await _show(tester, find.byKey(const Key('review-client-field')));
      await tester.tap(find.byKey(const Key('review-client-field')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('乙公司').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byKey(const Key('review-client-field')),
            )
            .value,
        '2',
      );

      await tester.tap(find.byKey(const Key('review-approve-button')));
      await _settle(tester);
      expect(api.reviews, isEmpty);
      expect(find.text('请勾选确认，才会按所选公司入账'), findsOneWidget);

      await _show(tester, find.byKey(const Key('review-confirm-client')));
      await tester.tap(find.byKey(const Key('review-confirm-client')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('review-approve-button')));
      await tester.pumpAndSettle();

      final saved = api.reviews.single;
      expect(saved.approve, isTrue);
      expect(saved.confirmClient, isTrue);
      expect(saved.rememberRule, isFalse);
      expect(saved.fields['client_id'], '2');
      expect(saved.fields['client_name'], '乙公司');
      expect(saved.fields['direction'], 'purchase');
      expect(saved.fields['invoice_kind'], '增值税专用发票');
      expect(saved.fields['tags'], '华东,华北');
      expect(saved.fields['date'], '2026-03-18');
      expect(saved.fields['total'], '113.00');
      expect(saved.fields['category'], '办公采购');
    },
  );

  testWidgets(
    'remember rule is explicit and does not switch the hinted client',
    (tester) async {
      final api = _ReviewDouble();
      await _openReview(tester, api, _conflictDoc());
      await _show(tester, find.byKey(const Key('review-remember-rule')));
      await tester.tap(find.byKey(const Key('review-remember-rule')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('review-approve-button')));
      await _settle(tester);
      expect(api.reviews, isEmpty);
      expect(find.text('记住规则需要已选公司、供应商和商品关键词'), findsOneWidget);

      await _show(tester, find.byKey(const Key('review-rule-keyword')));
      await tester.enterText(
        find.byKey(const Key('review-rule-keyword')),
        '复印纸',
      );
      await _show(tester, find.byKey(const Key('review-confirm-client')));
      await tester.tap(find.byKey(const Key('review-confirm-client')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('review-approve-button')));
      await tester.pumpAndSettle();

      final saved = api.reviews.single;
      expect(saved.fields['client_id'], '1');
      expect(saved.confirmClient, isTrue);
      expect(saved.rememberRule, isTrue);
      expect(saved.ruleKeyword, '复印纸');
      expect(saved.fields['supplier'], '沪东文具商行');
      expect(saved.fields['category'], '办公采购');
    },
  );

  testWidgets('legacy documents skip classification and still approve', (
    tester,
  ) async {
    final api = _ReviewDouble();
    await _openReview(
      tester,
      api,
      DesktopDoc(
        id: 12,
        digest: 'd' * 64,
        name: 'legacy.png',
        kind: 'image/png',
        created: '2026-03-18T10:00:00+08:00',
        status: 'review',
        fields: const {
          'supplier': '沪东文具商行',
          'date': '2026-03-18',
          'number': 'YD-1001',
          'item': '打印纸',
          'category': '办公采购',
          'total': '113.00',
          'tax': '13.00',
          'currency': 'CNY',
        },
        source: '网页导入',
        pages: 1,
        detail: '',
        revision: 1,
        approved: '',
        origin: '网页导入',
        raw: '商品名称：打印纸',
      ),
    );
    expect(find.byKey(const Key('review-classification')), findsNothing);
    expect(api.catalogLoads, 1);
    await tester.tap(find.byKey(const Key('review-approve-button')));
    await tester.pumpAndSettle();
    final saved = api.reviews.single;
    expect(saved.approve, isTrue);
    expect(saved.confirmClient, isFalse);
    expect(saved.rememberRule, isFalse);
    expect(saved.fields.containsKey('client_id'), isFalse);
    expect(saved.fields['date'], '2026-03-18');
    expect(saved.fields['total'], '113.00');
    expect(saved.fields['tax'], '13.00');
  });

  testWidgets('review loads the catalog automatically and supports explicit refresh', (
    tester,
  ) async {
    final api = _ReviewDouble(
      catalog: const [LedgerClient(id: 5, name: '丙公司')],
    );
    await _openReview(
      tester,
      api,
      _conflictDoc(),
      presence: ClientCatalogPresence.unknown,
    );
    expect(api.catalogLoads, 1);
    expect(find.text('公司名录尚未同步。离线时仍可保存草稿。'), findsNothing);
    await _show(tester, find.byKey(const Key('review-refresh-catalog')));
    await tester.tap(find.byKey(const Key('review-refresh-catalog')));
    await _settle(tester);
    expect(api.catalogLoads, 2);
    await tester.tap(find.byKey(const Key('review-client-field')));
    await tester.pumpAndSettle();
    expect(find.text('丙公司'), findsWidgets);

    final missing = _ReviewDouble(statusCode: 404);
    await _openReview(tester, missing, _conflictDoc());
    await _show(tester, find.byKey(const Key('review-refresh-catalog')));
    await tester.tap(find.byKey(const Key('review-refresh-catalog')));
    await _settle(tester);
    expect(find.text('当前工作台没有公司名录。已有单据仍可复核。'), findsOneWidget);
  });

  testWidgets('a conflict draft can be saved without confirming the client', (
    tester,
  ) async {
    final api = _ReviewDouble();
    await _openReview(tester, api, _conflictDoc());
    await tester.tap(find.byKey(const Key('review-save-draft-button')));
    await tester.pumpAndSettle();
    final saved = api.reviews.single;
    expect(saved.approve, isFalse);
    expect(saved.confirmClient, isFalse);
    expect(saved.fields['client_id'], '1');
    expect(saved.fields['date'], '2026-03-18');
    expect(saved.fields['total'], '113.00');
    expect(api.previews, 0);
  });
}

DesktopDoc _panelDoc({
  required int id,
  required String clientId,
  required String supplier,
  required String number,
  required String total,
  required String status,
  String clientName = '',
}) {
  return DesktopDoc(
    id: id,
    digest: 'd' * 64,
    name: 'f$id.png',
    kind: 'image/png',
    created: '2026-03-18T10:00:00+08:00',
    status: status,
    fields: {
      'supplier': supplier,
      'number': number,
      'total': total,
      'currency': 'CNY',
      'client_id': clientId,
      'client_name': clientName,
    },
    source: '网页导入',
    pages: 1,
    detail: '',
    revision: 1,
    approved: status == 'approved' ? '2026-03-19T10:00:00+08:00' : '',
    origin: '网页导入',
  );
}

DesktopDoc _conflictDoc() => DesktopDoc(
  id: 11,
  digest: 'c' * 64,
  name: 'paper.png',
  kind: 'image/png',
  created: '2026-03-18T10:00:00+08:00',
  status: 'review',
  fields: const {
    'supplier': '沪东文具商行',
    'date': '2026-03-18',
    'number': 'YD-1001',
    'item': '打印纸',
    'category': '办公采购',
    'total': '113.00',
    'tax': '13.00',
    'currency': 'CNY',
    'client_id': '1',
    'client_name': '甲公司',
    'direction': 'purchase',
    'invoice_kind': '增值税专用发票',
    'tags': '华东, 华北',
  },
  source: '网页导入',
  pages: 1,
  detail: '',
  revision: 3,
  approved: '',
  origin: '网页导入',
  raw: '商品名称：打印纸',
  classification: const DocClassification(
    status: 'conflict',
    reason: '票据抬头与上传提示不一致',
    hintId: 2,
    candidates: [
      ClientCandidate(id: 1, name: '甲公司'),
      ClientCandidate(id: 2, name: '乙公司'),
    ],
  ),
);

Future<void> _openReview(
  WidgetTester tester,
  _ReviewDouble api,
  DesktopDoc doc, {
  ClientCatalogPresence presence = ClientCatalogPresence.unknown,
}) async {
  tester.view.physicalSize = const Size(1440, 960);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              showDialog<void>(
                context: context,
                builder: (_) => DesktopReviewDialog(
                  api: api,
                  initialDoc: doc,
                  catalogPresence: presence,
                ),
              );
            },
            child: const Text('打开复核'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开复核'));
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    final loading = find
        .byType(CircularProgressIndicator)
        .evaluate()
        .isNotEmpty;
    final ready = find
        .byKey(const Key('review-approve-button'))
        .evaluate()
        .isNotEmpty;
    if (ready && !loading) break;
  }
  expect(find.byType(CircularProgressIndicator), findsNothing);
  expect(find.byKey(const Key('review-approve-button')), findsOneWidget);
  await tester.pumpAndSettle();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 30));
}

Future<void> _show(WidgetTester tester, Finder finder) async {
  final list = find
      .descendant(
        of: find.byKey(const Key('review-field-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(finder, 120, scrollable: list);
  await tester.pump();
}

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2S0AAAAASUVORK5CYII=';

class _ReviewCall {
  final Map<String, String> fields;
  final bool approve;
  final bool confirmClient;
  final bool rememberRule;
  final String ruleKeyword;

  const _ReviewCall({
    required this.fields,
    required this.approve,
    required this.confirmClient,
    required this.rememberRule,
    required this.ruleKeyword,
  });
}

class _ReviewDouble extends DesktopApiClient {
  final List<_ReviewCall> reviews = [];
  int previews = 0;
  int catalogLoads = 0;
  final List<LedgerClient> catalog;
  final int? statusCode;

  _ReviewDouble({this.catalog = const [], this.statusCode})
    : super(
        baseUri: Uri.parse('http://127.0.0.1:9'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  @override
  Future<Uint8List> docOriginal(int id) async => base64Decode(_png);

  @override
  Future<List<String>> previewIssues(
    int id,
    Map<String, String> fields, {
    bool confirmClient = false,
  }) async {
    previews++;
    return const [];
  }

  @override
  Future<void> reviewDoc({
    required int id,
    required int revision,
    required Map<String, String> fields,
    required bool approve,
    bool categoryManual = false,
    bool confirmClient = false,
    bool rememberRule = false,
    String ruleKeyword = '',
  }) async {
    reviews.add(
      _ReviewCall(
        fields: fields,
        approve: approve,
        confirmClient: confirmClient,
        rememberRule: rememberRule,
        ruleKeyword: ruleKeyword,
      ),
    );
  }

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async {
    catalogLoads++;
    if (statusCode == 404) {
      throw const DesktopApiException(404, 'missing');
    }
    return catalog;
  }
}

class _CatalogApi extends DesktopApiClient {
  List<LedgerClient> clients;
  final int? statusCode;
  Map<String, String>? posted;

  _CatalogApi({List<LedgerClient>? clients, this.statusCode})
    : clients = clients ?? const [],
      super(
        baseUri: Uri.parse('http://127.0.0.1:9'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async {
    if (statusCode == 404) {
      throw const DesktopApiException(404, 'missing');
    }
    return clients;
  }

  @override
  Future<LedgerClient> createClient({
    required String name,
    required String taxId,
  }) async {
    posted = {'name': name, 'tax_id': taxId};
    final created = LedgerClient(id: 8, name: name, taxId: taxId);
    clients = [
      created,
      for (final client in clients)
        if (client.id != created.id) client,
    ];
    return created;
  }
}

class _Hit {
  final String method;
  final String path;
  final Map<String, String> query;
  final String bodyText;

  const _Hit({
    required this.method,
    required this.path,
    required this.query,
    required this.bodyText,
  });

  static Future<_Hit> capture(HttpRequest req) async {
    final bytes = await req.fold<List<int>>(
      <int>[],
      (all, chunk) => all..addAll(chunk),
    );
    return _Hit(
      method: req.method,
      path: req.uri.path,
      query: Map<String, String>.from(req.uri.queryParameters),
      bodyText: utf8.decode(bytes, allowMalformed: true),
    );
  }
}

bool _hasSession(HttpRequest req) => (req.headers.value('cookie') ?? '')
    .contains('billdesk_session=desk-session');

Future<void> _json(HttpRequest req, Object? body, {int status = 200}) async {
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

Future<void> _bytes(HttpRequest req, List<int> body) async {
  req.response.statusCode = 200;
  req.response.add(body);
  await req.response.close();
}

Future<void> _serve(
  HttpRequest req,
  _Hit hit, {
  required bool clientsMissing,
}) async {
  final path = req.uri.path;
  final method = req.method;
  if (method == 'GET' && path == '/api/clients') {
    if (clientsMissing) {
      await _json(req, {'detail': 'not found'}, status: 404);
      return;
    }
    await _json(req, {
      'clients': [
        {'id': 4, 'name': '甲公司', 'tax_id': '91310000'},
        {'id': 0, 'name': '跳过'},
      ],
    });
    return;
  }
  if (method == 'POST' && path == '/api/clients') {
    final body = jsonDecode(hit.bodyText) as Map<String, dynamic>;
    await _json(req, {'id': 8, 'name': body['name'], 'tax_id': body['tax_id']});
    return;
  }
  if (method == 'GET' && path == '/api/docs') {
    await _json(req, [
      {
        'id': 6,
        'name': 'a.png',
        'fields': {'total': '10.00', 'date': '2026-01-02'},
        'classification': {
          'status': 'matched',
          'reason': '税号一致',
          'candidates': [
            {'id': 4, 'name': '甲公司'},
          ],
          'hint_id': 4,
        },
      },
    ]);
    return;
  }
  if (method == 'POST' && path == '/api/import') {
    await _json(req, {'id': 1});
    return;
  }
  if (method == 'POST' && path == '/api/mobile/import') {
    await _json(req, {'id': 2, 'digest': 'ab' * 32});
    return;
  }
  if (method == 'POST' && path == '/api/docs/4/review') {
    await _json(req, {'ok': true});
    return;
  }
  if (method == 'POST' && path == '/api/docs/9/review') {
    await _json(req, {'operator_recorded': false});
    return;
  }
  if (method == 'GET' && path == '/api/docs/9/detail') {
    await _json(req, {
      'id': 9,
      'fields': {'total': '8.00'},
      'status': 'review',
    });
    return;
  }
  if (method == 'GET' && path == '/api/export') {
    await _bytes(req, const [1, 2, 3]);
    return;
  }
  if (method == 'GET' && path == '/api/export.csv') {
    await _bytes(req, const [4, 5, 6]);
    return;
  }
  await _json(req, {'detail': 'missing $method $path'}, status: 404);
}
