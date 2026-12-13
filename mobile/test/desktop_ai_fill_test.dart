import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/desktop_admin_panels.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_review_dialog.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _bailianUrl = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
const _label = '阿里云百炼 qwen-plus';

class _AiFixture extends DesktopApiClient {
  _AiFixture()
    : super(
        baseUri: Uri.parse('http://127.0.0.1:9'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  List<LedgerClient> companies = const [];

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async => companies;

  int settingsReads = 0;
  int tests = 0;
  bool hasKey = true;
  final saved = <Map<String, Object?>>[];
  final fillRequests = <List<String>>[];
  Completer<AiFillResult>? pending;
  AiFillResult result = const AiFillResult();

  AiSettings get current => AiSettings(
    provider: 'bailian',
    baseUrl: _bailianUrl,
    model: 'qwen-plus',
    visionModel: 'qwen3-vl-plus',
    enabled: true,
    hasApiKey: hasKey,
    providers: const [
      AiProvider(
        key: 'bailian',
        name: '阿里云百炼',
        baseUrl: _bailianUrl,
        model: 'qwen-plus',
        visionModel: 'qwen3-vl-plus',
      ),
      AiProvider(key: 'custom', name: '其他 OpenAI 兼容服务'),
    ],
  );

  @override
  Future<AiSettings> aiSettings() async {
    settingsReads++;
    return current;
  }

  @override
  Future<AiSettings> saveAiSettings({
    required String provider,
    required String baseUrl,
    required String model,
    String? visionModel,
    String? apiKey,
    required bool enabled,
  }) async {
    saved.add({
      'provider': provider,
      'base_url': baseUrl,
      'model': model,
      'vision_model': visionModel,
      'api_key': apiKey,
      'enabled': enabled,
    });
    if ((apiKey ?? '').trim().isNotEmpty) hasKey = true;
    return current;
  }

  int visionCalls = 0;
  final visionReply = Completer<List<VisionComparison>>();

  @override
  Future<List<VisionComparison>> checkVision(
    DesktopDoc doc,
    VisionTarget vision, {
    required bool confirmImage,
  }) {
    expect(confirmImage, isTrue);
    expect(doc.id, 7);
    expect(vision.target, 'target-id');
    visionCalls++;
    return visionReply.future;
  }

  @override
  Future<String> testAi() async {
    tests++;
    return _label;
  }

  @override
  Future<AiFillResult> aiFill(int id, List<String> blank) {
    fillRequests.add(blank);
    return pending?.future ?? Future.value(result);
  }

  @override
  Future<Uint8List> docOriginal(int id) async => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2S0AAAAASUVORK5CYII=',
  );
}

const _admin = WorkspaceUser(id: 1, email: 'admin@acme.com', role: 'admin');
const _member = WorkspaceUser(id: 2, email: 'clerk@acme.com', role: 'member');

DesktopDoc _doc() => const DesktopDoc(
  id: 7,
  classification: DocClassification(status: 'unassigned', reason: ''),
  digest: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  name: 'paper.png',
  kind: 'image/png',
  created: '2026-03-18T10:00:00+08:00',
  status: 'review',
  fields: {'supplier': '沪东文具商行', 'total': '', 'tax': '', 'date': ''},
  source: 'PDF 文本',
  pages: 1,
  detail: '',
  revision: 2,
  approved: '',
  origin: '网页导入',
  raw: '沪东文具商行\n开票日期：2026年03月18日\n价税合计 ¥113.00',
  categoryBasis: '未找到可用于分类的商品名称',
);

void main() {
  Future<void> mountSettings(
    WidgetTester tester,
    _AiFixture api,
    WorkspaceUser user,
  ) async {
    tester.view.physicalSize = const Size(1440, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DesktopAiSettingsCard(api: api, currentUser: user),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> mountReview(
    WidgetTester tester,
    _AiFixture api, {
    AiStatus status = const AiStatus(enabled: true, label: _label),
  }) async {
    tester.view.physicalSize = const Size(1440, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: DesktopReviewDialog(
          api: api,
          initialDoc: _doc(),
          aiStatus: status,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  String fieldText(WidgetTester tester, String key) => tester
      .widget<TextField>(find.byKey(Key('review-field-$key')))
      .controller!
      .text;

  testWidgets('default company, AI selection and personal advance', (
    tester,
  ) async {
    final api = _AiFixture()
      ..companies = const [
        LedgerClient(id: 1, name: 'First', isDefault: true),
        LedgerClient(id: 2, name: 'Second'),
      ]
      ..result = const AiFillResult(
        companySuggestions: [
          {'client_id': '2', 'name': 'Second', 'evidence': 'Bill to Second'},
        ],
        anomalies: [
          {'message': 'Check balance'},
        ],
      );
    await mountReview(tester, api);
    Finder field(String name) => find.byKey(Key('review-$name'));
    DropdownButton<String> picker(String name) => tester.widget(field(name));
    expect(picker('client-field').value, '1');
    await tester.tap(field('ai-fill'));
    await tester.pumpAndSettle();
    expect(find.text('Check balance'), findsOneWidget);
    await tester.drag(field('field-list'), const Offset(0, -480));
    await tester.pumpAndSettle();
    expect(picker('client-field').value, '1');
    await tester.ensureVisible(field('ai-company-2'));
    await tester.tap(field('ai-company-2'));
    await tester.pumpAndSettle();
    expect(picker('client-field').value, '2');
    await tester.ensureVisible(field('expense-kind'));
    await tester.tap(field('expense-kind'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(expenseKindLabels['advance']!).last);
    await tester.pumpAndSettle();
    await tester.enterText(field('advanced-by'), 'Employee');
    expect(picker('direction').value, 'purchase');
    expect(picker('direction').onChanged, isNull);
  });

  testWidgets('members do not see AI settings', (tester) async {
    final api = _AiFixture();
    await mountSettings(tester, api, _member);
    expect(find.byKey(const Key('ai-settings')), findsNothing);
    expect(api.settingsReads, 0);
  });

  testWidgets('admin saves settings and keeps the key when left blank', (
    tester,
  ) async {
    final api = _AiFixture();
    await mountSettings(tester, api, _admin);
    expect(find.byKey(const Key('ai-settings')), findsOneWidget);
    expect(find.text('已保存，留空则不修改'), findsOneWidget);
    expect(find.text(aiModelHint), findsOneWidget);
    expect(find.text(aiKeyNote), findsOneWidget);
    expect(find.text(aiPrivacyNote), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('ai-base-url')))
          .controller!
          .text,
      _bailianUrl,
    );

    await tester.tap(find.byKey(const Key('ai-provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('其他 OpenAI 兼容服务').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('ai-base-url')))
          .controller!
          .text,
      '',
    );
    await tester.tap(find.byKey(const Key('ai-provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿里云百炼').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('ai-model')))
          .controller!
          .text,
      'qwen-plus',
    );

    await tester.enterText(
      find.byKey(const Key('ai-vision-model')),
      'custom-vision',
    );
    await tester.tap(find.byKey(const Key('ai-save')));
    await tester.pumpAndSettle();
    expect(api.saved.single['api_key'], '');
    expect(api.saved.single['vision_model'], 'custom-vision');
    expect(api.saved.single['base_url'], _bailianUrl);
    expect(api.saved.single['enabled'], isTrue);
    expect(find.text('已保存。'), findsOneWidget);

    await tester.tap(find.byKey(const Key('ai-test')));
    await tester.pumpAndSettle();
    expect(api.tests, 1);
    expect(find.text('连接成功：$_label。'), findsOneWidget);
  });

  final visionStatus = AiStatus.fromJson({
    'enabled': true,
    'vision': {
      'host': 'mock.example.test',
      'model': 'vl-test',
      'target': 'target-id',
    },
  });

  testWidgets(
    'image confirmation is per request and comparison never edits fields',
    (tester) async {
      final api = _AiFixture();
      await mountReview(tester, api, status: visionStatus);
      final check = find.byKey(const Key('review-ai-vision'));
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(find.textContaining('mock.example.test'), findsOneWidget);
      expect(find.textContaining('vl-test'), findsOneWidget);
      await tester.tap(find.byKey(const Key('vision-cancel')));
      await tester.pumpAndSettle();
      expect(api.visionCalls, 0);
      await tester.tap(check);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('vision-confirm')));
      await tester.pumpAndSettle();
      expect(api.visionCalls, 1);
      await tester.enterText(
        find.byKey(const Key('review-field-number')),
        'manual',
      );
      api.visionReply.complete(const [
        VisionComparison('number', 'OCR-1', 'VIS-2', true),
        VisionComparison('total', '', '9', true),
      ]);
      await tester.pumpAndSettle();
      expect(find.textContaining('VIS-2'), findsOneWidget);
      expect(find.textContaining(tr('Not detected')), findsOneWidget);
      expect(fieldText(tester, 'number'), 'manual');
      expect(fieldText(tester, 'total'), isEmpty);
      expect(find.byKey(const Key('review-ai-tag-number')), findsNothing);
    },
  );

  testWidgets(
    'vision reports a localized error and permits another confirmation',
    (tester) async {
      final api = _AiFixture();
      await mountReview(tester, api, status: visionStatus);
      await tester.tap(find.byKey(const Key('review-ai-vision')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('vision-confirm')));
      await tester.pumpAndSettle();
      api.visionReply.completeError(
        const DesktopApiException(409, 'vision_changed'),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          tr(
            'The document or model settings changed. Reopen the review and confirm again.',
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('vision_changed'), findsNothing);
    },
  );

  testWidgets('AI fill is hidden when the service is not enabled', (
    tester,
  ) async {
    final api = _AiFixture();
    await mountReview(tester, api, status: AiStatus.off);
    expect(find.byKey(const Key('review-ai-fill')), findsNothing);
    expect(find.byKey(const Key('review-ai-vision')), findsNothing);
    expect(find.text('类别建议'), findsOneWidget);
  });

  testWidgets('AI fill only fills fields still blank and marks them', (
    tester,
  ) async {
    final api = _AiFixture()..pending = Completer<AiFillResult>();
    await mountReview(tester, api);
    expect(find.text('类别建议'), findsOneWidget);
    expect(find.byKey(const Key('review-category-basis')), findsOneWidget);

    await tester.tap(find.byKey(const Key('review-ai-fill')));
    await tester.pump();
    expect(api.fillRequests.single, [
      'date',
      'number',
      'item',
      'tax',
      'total',
      'category',
    ]);
    expect(find.text('正在补全…'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('review-field-number')), 'N-1');
    api.pending!.complete(
      const AiFillResult(
        fields: {
          'supplier': '别的公司',
          'number': 'YD-1001',
          'date': '2026-03-18',
          'total': '113.00',
          'category': '技术服务',
        },
        evidence: {'total': '价税合计 ¥113.00', 'date': '开票日期：2026年03月18日'},
        label: _label,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(fieldText(tester, 'supplier'), '沪东文具商行');
    expect(fieldText(tester, 'number'), 'N-1');
    expect(fieldText(tester, 'total'), '113.00');
    expect(fieldText(tester, 'date'), '2026-03-18');
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const Key('review-field-category')),
          )
          .value,
      '技术服务',
    );
    for (final key in ['total', 'date', 'category']) {
      expect(
        find.byKey(Key('review-ai-tag-$key')),
        findsOneWidget,
        reason: key,
      );
    }
    for (final key in ['supplier', 'number', 'tax']) {
      expect(find.byKey(Key('review-ai-tag-$key')), findsNothing, reason: key);
    }
    expect(find.text('原文：价税合计 ¥113.00'), findsOneWidget);
    expect(find.byKey(const Key('review-category-basis')), findsNothing);
    expect(find.text('已由 $_label 补全 3 个空白字段，请对照原件确认。'), findsOneWidget);
    expect(find.text('AI 补全'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('review-field-total')),
      '120.00',
    );
    await tester.pump();
    expect(find.byKey(const Key('review-ai-tag-total')), findsNothing);
    expect(find.text('原文：价税合计 ¥113.00'), findsNothing);
    expect(find.byKey(const Key('review-ai-tag-date')), findsOneWidget);
  });

  testWidgets('AI fill reports results that did not match the text', (
    tester,
  ) async {
    final api = _AiFixture()
      ..result = const AiFillResult(rejected: ['total', 'tax'], label: _label);
    await mountReview(tester, api);
    await tester.tap(find.byKey(const Key('review-ai-fill')));
    await tester.pump();
    await tester.pump();
    expect(find.text('没有找到可补全的内容。另有 2 个结果与原文不符，未采用。'), findsOneWidget);
    expect(find.byKey(const Key('review-ai-tag-total')), findsNothing);
  });

  test('fill message and blank keys follow the web helpers', () {
    expect(
      const AiFillResult(label: _label, rejected: ['tax']).message(2),
      '已由 $_label 补全 2 个空白字段，请对照原件确认。另有 1 个结果与原文不符，未采用。',
    );
    expect(aiBlankKeys({'supplier': ' ', 'total': '1.00', 'tags': ''}), [
      'supplier',
    ]);
    expect(
      aiApplicableKeys(
        {'category': '', 'supplier': ''},
        const AiFillResult(fields: {'category': '云服务费', 'supplier': '甲'}),
        const ['其他'],
      ),
      ['supplier'],
    );
  });
}
