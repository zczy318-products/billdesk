import 'dart:typed_data';

import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_batch.dart';
import 'package:billdesk_mobile/desktop/desktop_clients_panel.dart';
import 'package:billdesk_mobile/desktop/desktop_dashboard.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_monthly_export.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _origin = Uri.parse('https://workspace.invalid');
const _special = '\u4e13\u7528\u53d1\u7968';
const _rows = [
  {
    'id': 7,
    'name': 'first.xml',
    'revision': 2,
    'fields': {'client_id': '4', 'invoice_kind': 'Custom'},
  },
  {
    'id': 8,
    'name': 'second.xml',
    'revision': 3,
    'fields': {'client_id': '5', 'invoice_kind': _special},
  },
];

class _Backend extends DesktopBackendManager {
  _Backend() : super(initialOrigin: _origin);

  @override
  Future<void> ensureRunning({
    void Function(String status)? onProgress,
  }) async {}
}

class _Api extends DesktopApiClient {
  _Api() : super(baseUri: _origin, sessionStore: MemoryDesktopSessionStore());

  final clients = [
    const LedgerClient(id: 4, name: 'North'),
    const LedgerClient(id: 5, name: 'South'),
  ];
  bool catalogUnavailable = false;
  final hints = <int?>[];
  final submitted = <Map<String, Object>>[];

  @override
  Future<AuthStatus> authStatus() async => const AuthStatus(
    initialized: true,
    authenticated: true,
    user: WorkspaceUser(id: 1, email: 'test@example.invalid', role: 'admin'),
  );

  @override
  Future<List<DesktopDoc>> listDocs({
    DocFilter filter = const DocFilter(),
  }) async => [];

  @override
  Future<ReviewQueueData> reviewQueue() async => const ReviewQueueData();

  @override
  Future<DashboardData> dashboard({String month = ''}) async =>
      const DashboardData();

  @override
  Future<MonthlyExportMonths> exportMonths({
    DocFilter filter = const DocFilter(),
  }) async => const MonthlyExportMonths();

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async {
    if (catalogUnavailable) {
      throw const DesktopApiException(503, 'Directory unavailable');
    }
    return clients.where((client) => all || client.active).toList();
  }

  @override
  Future<LedgerClient> updateClient(
    int id, {
    String? name,
    String? taxId,
    bool? active,
  }) async {
    final index = clients.indexWhere((c) => c.id == id);
    final old = clients[index];
    return clients[index] = LedgerClient(
      id: id,
      name: name ?? old.name,
      active: active ?? old.active,
    );
  }

  @override
  Future<void> deleteClient(int id) async =>
      clients.removeWhere((c) => c.id == id);

  @override
  Future<int> mergeClient(int id, int into) async {
    await deleteClient(id);
    return 0;
  }

  @override
  Future<Map<String, dynamic>> importFile({
    required String filename,
    required Uint8List bytes,
    int? clientHint,
  }) async {
    hints.add(clientHint);
    return {'result': 'imported'};
  }

  @override
  Future<List<DiscoveryCandidate>> discoverClients() async => const [
    DiscoveryCandidate(
      key: 'north',
      name: 'North',
      docs: [
        DiscoveryDoc(
          id: 1,
          revision: 1,
          role: 'seller',
          supplier: 'North',
          buyer: 'Buyer Co',
          total: '42.50',
        ),
        DiscoveryDoc(
          id: 2,
          revision: 1,
          role: 'buyer',
          supplier: 'Supplier Co',
          buyer: 'North',
          total: '20.00',
          currency: 'usd',
        ),
      ],
    ),
  ];

  @override
  Future<Map<String, dynamic>> batchSuggestions(List<int> ids) async => {
    'items': _rows,
  };

  @override
  Future<Map<String, dynamic>> batchReview(
    List<Map<String, Object>> docs, {
    required bool approve,
  }) async {
    submitted.addAll(docs);
    return {
      'updated': [7, 8],
    };
  }
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1600, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _openBatch(WidgetTester tester, _Api api) async {
  _wide(tester);
  appLocale.value = english;
  addTearDown(() => appLocale.value = chinese);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DesktopBatchDialog(
          api: api,
          docs: _rows.map(DesktopDoc.fromJson).toList(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.byType(Checkbox).first);
}

Future<void> _submit(WidgetTester tester) async {
  await _tap(tester, find.text('Confirm review'));
  await _tap(tester, find.text('Confirm approval'));
}

void main() {
  for (final change in [
    'disable',
    'delete',
    'merge',
    'external removal',
    'directory error and retry',
    'unrelated',
  ]) {
    testWidgets('upload hint follows company $change', (tester) async {
      _wide(tester);
      final api = _Api();
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopWorkbenchHome(
            backend: _Backend(),
            api: api,
            updater: const DesktopUpdater(),
            filesPicker: () async => [
              XFile.fromData(Uint8List(1), path: 'sample.pdf'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tapKey(String key) => _tap(tester, find.byKey(Key(key)));
      await tapKey('nav-inbox');
      await tapKey('upload-client-button');
      await tapKey('upload-client-4');
      if (change == 'directory error and retry') {
        api.catalogUnavailable = true;
        await tapKey('pick-files-button');
        expect(api.hints, isEmpty);
        expect(find.text('Directory unavailable'), findsOneWidget);
        api.catalogUnavailable = false;
      } else if (change == 'external removal') {
        await api.deleteClient(4);
      } else {
        await tapKey('nav-clients');
        final id = change == 'unrelated' ? 5 : 4;
        await tapKey('client-row-$id');
        if (change == 'merge') {
          await tapKey('client-merge-4');
          await _tap(tester, find.text('South').last);
          await tapKey('client-merge-confirm');
        } else if (change == 'delete') {
          await tapKey('client-delete-4');
          await tapKey('client-delete-confirm');
        } else {
          await tapKey('client-toggle-active-$id');
        }
        await tapKey('nav-inbox');
      }
      final label = find.byKey(const Key('upload-client-label'));
      final before = tester.widget<Text>(label).data;
      await tapKey('pick-files-button');
      final after = tester.widget<Text>(label).data;
      await tester.pumpWidget(const SizedBox.shrink());
      final keep =
          change == 'unrelated' || change == 'directory error and retry';
      expect(api.hints, [keep ? 4 : null]);
      expect(
        after,
        keep ? tr('Company: {0}', ['North']) : tr('Company: unspecified'),
      );
      if (change != 'external removal') expect(before, after);
    });
  }

  testWidgets(
    'discovery shows the opposite party and keeps unknown currency unspecified',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DesktopClientsPanel(api: _Api(), isAdmin: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const Key('client-discover-button')));
      await _tap(tester, find.byKey(const Key('discover-candidate-north')));
      expect(find.text('Buyer Co'), findsOneWidget);
      expect(find.text('Supplier Co'), findsOneWidget);
      expect(find.text("${tr('Unspecified')} 42.50"), findsOneWidget);
      expect(find.textContaining('¥'), findsNothing);
      expect(find.text('USD 20.00'), findsOneWidget);
    },
  );

  testWidgets('company confirmation only applies to the checked document', (
    tester,
  ) async {
    final api = _Api();
    await _openBatch(tester, api);
    await _tap(tester, find.byKey(const Key('batch-confirm-client-7')));
    await _submit(tester);
    expect(api.submitted.map((doc) => doc['confirm_client'] == true), [
      true,
      false,
    ]);
  });

  testWidgets('batch company edits reset only changed confirmations', (
    tester,
  ) async {
    final api = _Api();
    await _openBatch(tester, api);
    for (final id in [7, 8]) {
      await _tap(tester, find.byKey(Key('batch-confirm-client-$id')));
    }
    await _tap(tester, find.text('Bulk edit'));
    await _tap(tester, find.byKey(const Key('batch-client_id')));
    await _tap(tester, find.text('South').last);
    await _tap(tester, find.text('Apply'));
    await _submit(tester);
    expect(api.submitted.map((doc) => doc['confirm_client'] == true), [
      false,
      true,
    ]);
    expect((api.submitted.first['fields'] as Map)['invoice_kind'], 'Custom');
  });

  testWidgets(
    'bulk type change keeps confirmations until an individual owner changes',
    (tester) async {
      final api = _Api();
      await _openBatch(tester, api);
      for (final id in [7, 8]) {
        await _tap(tester, find.byKey(Key('batch-confirm-client-$id')));
      }
      await _tap(tester, find.text('Bulk edit'));
      await _tap(tester, find.byKey(const Key('batch-invoice_kind')));
      await _tap(tester, find.text('Peppol credit note').last);
      await _tap(tester, find.text('Apply'));
      await _tap(tester, find.text('Edit').last);
      await _tap(tester, find.byKey(const Key('batch-client_id')));
      await _tap(tester, find.text('North').last);
      await _tap(tester, find.text('Apply'));
      await _submit(tester);
      expect(api.submitted.map((doc) => doc['confirm_client'] == true), [
        true,
        false,
      ]);
      for (final doc in api.submitted) {
        final fields = doc['fields'] as Map;
        expect(fields['client_id'], '4');
        expect(fields['invoice_kind'], 'Peppol \u8d37\u9879\u901a\u77e5\u5355');
      }
    },
  );

  testWidgets(
    'invoice type dropdown localizes labels but submits service values',
    (tester) async {
      final api = _Api();
      await _openBatch(tester, api);
      expect(find.textContaining('Special VAT invoice'), findsWidgets);
      await _tap(tester, find.text('Edit').first);
      final kind = find.byKey(const Key('batch-invoice_kind'));
      await _tap(tester, kind);
      expect(find.text('Custom'), findsWidgets);
      await _tap(tester, find.text('Special VAT invoice').last);
      await _tap(tester, find.text('Apply'));
      await _submit(tester);
      expect((api.submitted.first['fields'] as Map)['invoice_kind'], _special);
    },
  );
}
