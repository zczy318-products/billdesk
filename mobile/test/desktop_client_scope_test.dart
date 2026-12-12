import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/desktop_admin_panels.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _admin = WorkspaceUser(
  id: 1,
  email: 'owner@ledger.example.test',
  role: 'admin',
);

class _ScopeFixture extends DesktopApiClient {
  _ScopeFixture()
    : super(
        baseUri: Uri.parse('http://127.0.0.1:1'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  ClientScope memberScope = const ClientScope(mode: 'limited', clientIds: [1]);
  final saved = <(int, Map<String, Object?>)>[];
  int clientReads = 0;

  @override
  Future<MembersData> listMembers() async => MembersData.fromJson({
    'workspace': {
      'domain': 'ledger.example.test',
      'web_origin': 'http://127.0.0.1:8876',
      'configured_web_origin': false,
    },
    'users': [
      {
        'id': 1,
        'email': 'owner@ledger.example.test',
        'role': 'admin',
        'active': true,
        'client_scope': {
          'mode': 'all',
          'client_ids': [],
          'include_unassigned': false,
        },
      },
      {
        'id': 2,
        'email': 'clerk@ledger.example.test',
        'role': 'member',
        'active': true,
        'client_scope': memberScope.toJson(),
      },
    ],
    'invites': [],
  });

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async {
    clientReads++;
    expect(
      all,
      isTrue,
      reason: 'the scope picker lists deactivated entities too',
    );
    return const [
      LedgerClient(id: 3, name: '丙公司', active: false),
      LedgerClient(id: 1, name: '甲公司'),
      LedgerClient(id: 2, name: '乙公司'),
    ];
  }

  @override
  Future<ClientScope> updateUserScope(int userId, ClientScope scope) async {
    saved.add((userId, scope.toJson()));
    memberScope = scope;
    return scope;
  }
}

Future<void> _pump(WidgetTester tester, _ScopeFixture api) async {
  tester.view.physicalSize = const Size(1600, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: DesktopMembersPanel(api: api, currentUser: _admin),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool _checked(WidgetTester tester, String key) =>
    tester.widget<CheckboxListTile>(find.byKey(Key(key))).value == true;

void main() {
  test('client scope parses, normalizes and summarizes like the web panel', () {
    expect(ClientScope.fromJson(null).summary, '全部主体');
    expect(
      ClientScope.fromJson({
        'mode': 'all',
        'client_ids': [4],
      }).isLimited,
      isFalse,
    );
    final limited = ClientScope.fromJson({
      'mode': 'limited',
      'client_ids': [5, 2, 5, 0, 'x'],
      'include_unassigned': true,
    });
    expect(limited.clientIds, [2, 5]);
    expect(limited.summary, '指定 2 个主体，含未归属');
    expect(const ClientScope(mode: 'limited').summary, '未指定主体');
    expect(limited.toJson(), {
      'mode': 'limited',
      'client_ids': [2, 5],
      'include_unassigned': true,
    });
    expect(ClientScope.all.toJson(), {
      'mode': 'all',
      'client_ids': <int>[],
      'include_unassigned': false,
    });
    final user = WorkspaceUser.fromJson({
      'id': 9,
      'email': 'a@b.c',
      'role': 'member',
    });
    expect(user.clientScope.isLimited, isFalse);
  });

  testWidgets(
    'admin limits a member to chosen entities and unassigned invoices',
    (tester) async {
      final api = _ScopeFixture();
      await _pump(tester, api);
      expect(find.text('可处理主体'), findsOneWidget);
      expect(find.byKey(const Key('member-scope-2')), findsOneWidget);
      expect(find.text('指定 1 个主体'), findsOneWidget);
      expect(find.byKey(const Key('member-scope-edit-1')), findsNothing);

      await tester.tap(find.byKey(const Key('member-scope-edit-2')));
      await tester.pumpAndSettle();
      expect(api.clientReads, 1);
      expect(find.text('丙公司（已停用）'), findsOneWidget);
      expect(_checked(tester, 'scope-client-1'), isTrue);
      expect(_checked(tester, 'scope-client-2'), isFalse);
      expect(_checked(tester, 'scope-unassigned'), isFalse);
      final order = [
        for (final key in [
          'scope-client-1',
          'scope-client-2',
          'scope-client-3',
        ])
          tester.getTopLeft(find.byKey(Key(key))).dy,
      ];
      expect(
        order,
        orderedEquals([...order]..sort()),
        reason: 'deactivated entities are listed last',
      );

      await tester.tap(find.byKey(const Key('scope-client-2')));
      await tester.tap(find.byKey(const Key('scope-client-3')));
      await tester.tap(find.byKey(const Key('scope-unassigned')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('scope-save')));
      await tester.pumpAndSettle();

      expect(api.saved.map((call) => call.$1), [2]);
      expect(api.saved.single.$2, {
        'mode': 'limited',
        'client_ids': [1, 2, 3],
        'include_unassigned': true,
      });
      expect(find.text('指定 3 个主体，含未归属'), findsOneWidget);
      expect(
        find.textContaining('已更新 clerk@ledger.example.test 的可处理主体'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'switching back to all entities hides the list and clears the grant',
    (tester) async {
      final api = _ScopeFixture();
      await _pump(tester, api);
      await tester.tap(find.byKey(const Key('member-scope-edit-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('scope-mode-all')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('scope-client-1')), findsNothing);
      expect(find.byKey(const Key('scope-unassigned')), findsNothing);
      await tester.tap(find.byKey(const Key('scope-save')));
      await tester.pumpAndSettle();
      expect(api.saved.map((call) => call.$1), [2]);
      expect(api.saved.single.$2, {
        'mode': 'all',
        'client_ids': <int>[],
        'include_unassigned': false,
      });
      expect(find.byKey(const Key('member-scope-2')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('member-scope-2'))).data,
        '全部主体',
      );
    },
  );

  testWidgets('cancel keeps the stored scope', (tester) async {
    final api = _ScopeFixture();
    await _pump(tester, api);
    await tester.tap(find.byKey(const Key('member-scope-edit-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scope-client-2')));
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(api.saved, isEmpty);
    expect(find.text('指定 1 个主体'), findsOneWidget);
  });
}
