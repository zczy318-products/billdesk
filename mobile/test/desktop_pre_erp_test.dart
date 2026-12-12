import 'dart:convert';
import 'dart:typed_data';

import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_review_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('desktop review displays XML and lists the other originals', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final doc = DesktopDoc.fromJson({
      'id': 9,
      'name': 'invoice.xml',
      'kind': 'application/xml',
      'raw': '<Invoice/>',
      'mismatch': true,
      'attachments': [
        {'id': 12, 'name': 'invoice.pdf'},
      ],
    });
    expect(doc.mismatch, isTrue);
    await tester.pumpWidget(
      MaterialApp(
        home: DesktopReviewDialog(api: _ReviewApi(), initialDoc: doc),
      ),
    );
    await tester.pump();
    expect(find.text('<Invoice/>'), findsOneWidget);
    await tester.tap(find.byTooltip('打开关联原件'));
    await tester.pumpAndSettle();
    expect(find.text('invoice.pdf'), findsOneWidget);
  });

  testWidgets('review shows blockers and category basis without hiding the original', (
    tester,
  ) async {
    final api = _ReviewApi();
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: DesktopReviewDialog(
          api: api,
          initialDoc: DesktopDoc(
            id: 7,
            digest: 'a' * 64,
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
            },
            source: 'PDF 文本',
            pages: 1,
            detail: '',
            revision: 2,
            approved: '',
            origin: '网页导入',
            raw: '商品名称：打印纸',
            categoryBasis: '依据「打印纸」建议为办公采购',
            issues: const ['同一供应商已有此编号的已复核单据'],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('单据原件'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byKey(const Key('review-issues')), findsOneWidget);
    expect(find.text('同一供应商已有此编号的已复核单据'), findsOneWidget);
    expect(find.text('依据「打印纸」建议为办公采购'), findsOneWidget);

    await tester.tap(find.byKey(const Key('review-approve-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(api.reviews, 0);
    expect(find.text('请先处理下列问题后再确认复核。'), findsOneWidget);
  });
}

class _ReviewApi extends DesktopApiClient {
  int reviews = 0;

  _ReviewApi()
    : super(
        baseUri: Uri.parse('http://127.0.0.1:9'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  @override
  Future<Uint8List> docOriginal(int id) async => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2S0AAAAASUVORK5CYII=',
  );

  @override
  Future<List<String>> previewIssues(
    int id,
    Map<String, String> fields, {
    bool confirmClient = false,
  }) async => const ['同一供应商已有此编号的已复核单据'];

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
    reviews++;
  }
}
