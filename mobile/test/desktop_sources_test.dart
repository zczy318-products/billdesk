import 'dart:async';

import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _AliyunSourceFixture extends DesktopApiClient {
  _AliyunSourceFixture()
    : super(
        baseUri: Uri.parse('http://127.0.0.1:1'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  int page = 1;
  Map<String, Object?>? submission;
  final imported = <String, int>{'existing': 42};
  Completer<void>? pageGate;
  Completer<void>? queryGate;
  Completer<void>? importGate;

  Map<String, Object?> row(String id, bool pdf) => {
    'id': id,
    'page': page,
    'pdf': pdf,
    'number': id,
    'date': '2026-12-03',
    'amount': '128.00',
    'status': '已开票',
    'imported': imported[id],
  };

  @override
  Future<AliyunPageData> aliyunInvoices({String month = ''}) async =>
      AliyunPageData.fromJson({
        'state': 'records',
        'page': page,
        'next': page == 1,
        'rows': page == 1
            ? [row('first', true), row('existing', true)]
            : [row('second', false), row('skip', true)],
      });

  @override
  Future<void> aliyunSetPage(int number) async {
    if (pageGate != null) await pageGate!.future;
    page = number;
  }

  @override
  Future<String> aliyunQueryMonth(String text) async {
    if (queryGate != null) await queryGate!.future;
    return '2026-12';
  }

  @override
  Future<List<Map<String, dynamic>>> aliyunImport({
    required List<Map<String, Object>> selected,
    required String destination,
  }) async {
    if (importGate != null) await importGate!.future;
    submission = {'destination': destination, 'selected': selected};
    return [
      for (final item in selected)
        {
          'id': item['id'],
          'result': 'imported',
          'attachment': item['record_only'] == true ? 'record' : 'pdf',
        },
    ];
  }
}

void main() {
  Future<void> mountAliyun(
    WidgetTester tester,
    _AliyunSourceFixture api, {
    Future<void> Function()? onDocumentsChanged,
  }) async {
    tester.view.physicalSize = const Size(1600, 1150);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopAliyunPanel(
            api: api,
            onBack: () {},
            onOpenInbox: () {},
            onDocumentsChanged: onDocumentsChanged ?? () async {},
            onOpenDocumentReview: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'selects Aliyun invoices across two pages and imports only chosen items',
    (tester) async {
      final api = _AliyunSourceFixture();
      await mountAliyun(tester, api);
      final boxes = find.byType(Checkbox);
      expect(tester.widget<Checkbox>(boxes.at(2)).onChanged, isNull);
      await tester.tap(boxes.at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      await tester.tap(boxes.at(1));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 张'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, '导出到收票目录'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('aliyun-import-button')));
      await tester.pumpAndSettle();
      expect(api.submission, {
        'destination': 'ledger',
        'selected': [
          {'id': 'first', 'page': 1, 'record_only': false},
          {'id': 'second', 'page': 2, 'record_only': true},
        ],
      });
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'leaving Aliyun while pagination or month search is pending does not throw setState after dispose',
    (tester) async {
      final api = _AliyunSourceFixture();
      await mountAliyun(tester, api);
      api.pageGate = Completer<void>();
      await tester.tap(find.text('下一页'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      api.pageGate!.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);

      final api2 = _AliyunSourceFixture();
      await mountAliyun(tester, api2);
      api2.queryGate = Completer<void>();
      await tester.enterText(find.byType(TextField), '12月');
      await tester.tap(find.text('用本地千问查找'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      api2.queryGate!.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching workspace while Aliyun import is in flight does not trigger onDocumentsChanged on the new workspace',
    (tester) async {
      var changedCalls = 0;
      final api = _AliyunSourceFixture();
      await mountAliyun(
        tester,
        api,
        onDocumentsChanged: () async => changedCalls++,
      );
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pumpAndSettle();
      api.importGate = Completer<void>();
      await tester.tap(find.byKey(const Key('aliyun-import-button')));
      await tester.pump();

      // Workspace switches while the import is still pending.
      await api.setBaseUri(Uri.parse('http://127.0.0.1:2'));
      api.importGate!.complete();
      await tester.pumpAndSettle();

      expect(changedCalls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
