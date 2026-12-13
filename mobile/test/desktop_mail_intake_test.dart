import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_sources.dart';
import 'package:billdesk_mobile/desk_style.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MailFixture extends DesktopApiClient {
  _MailFixture({this.configured = true})
    : super(
        baseUri: Uri.parse('http://127.0.0.1:1'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  bool configured;
  bool hasPassword = true;
  int settingsReads = 0;
  int syncs = 0;
  final saved = <Map<String, Object?>>[];
  final tested = <Map<String, Object?>>[];
  List<Map<String, dynamic>> log = [
    {
      'id': 1,
      'created': '2026-12-11T09:00:05+08:00',
      'sent': '2026-12-11T08:58:00+08:00',
      'sender': '开票方 <billing@supplier.example>',
      'subject': '12 月电子发票',
      'filename': 'invoice.pdf',
      'result': 'imported',
      'reason': '',
      'doc': 7,
    },
    {
      'id': 2,
      'created': '2026-12-11T09:00:05+08:00',
      'sent': '2026-12-11T08:58:00+08:00',
      'sender': '开票方 <billing@supplier.example>',
      'subject': '12 月电子发票',
      'filename': 'logo.png',
      'result': 'skipped',
      'reason': '图片过小，可能是签名或图标',
    },
  ];

  MailSettings get current => MailSettings(
    host: configured ? 'imap.exmail.qq.com' : '',
    username: configured ? 'fapiao@ledger.example.test' : '',
    enabled: configured,
    hasPassword: hasPassword,
  );

  @override
  Future<MailStatus> mailStatus() async => MailStatus.fromJson({
    'configured': configured,
    'enabled': configured,
    'address': configured ? 'fapiao@ledger.example.test' : '',
    'folder': 'INBOX',
    'interval_minutes': 10,
    'running': false,
    'last_sync': configured ? '2026-12-11T09:00:05+08:00' : '',
    'last_error': '',
    'log': log,
  });

  @override
  Future<MailSettings> mailSettings() async {
    settingsReads++;
    return current;
  }

  @override
  Future<MailSettings> saveMailSettings(Map<String, Object?> body) async {
    saved.add(body);
    configured = true;
    if (body['password'] != null) hasPassword = true;
    return current;
  }

  @override
  Future<({int messages, String folder})> testMail(
    Map<String, Object?> body,
  ) async {
    tested.add(body);
    return (messages: 12, folder: 'INBOX');
  }

  @override
  Future<MailSyncResult> syncMail() async {
    syncs++;
    log = [
      {
        'id': 3,
        'created': '2026-12-11T10:00:00+08:00',
        'sent': '2026-12-11T09:55:00+08:00',
        'sender': '新供应商 <bill@new.example>',
        'subject': '发票通知',
        'filename': 'new.xml',
        'result': 'imported',
        'reason': '',
        'doc': 8,
      },
      ...log,
    ];
    return const MailSyncResult(messages: 1, imported: 1);
  }
}

class _AccountsFixture extends _MailFixture {
  final accounts = <MailSettings>[
    for (final id in [4, 9])
      MailSettings(
        id: id,
        name: 'Team $id',
        username: 'team$id@example.test',
        host: 'imap.example.test',
        enabled: id == 4,
        folder: 'Bills-$id',
        hasPassword: true,
      ),
  ];
  final syncIds = <int>[];
  final testIds = <int>[];
  final savedIds = <int>[];
  final deleted = <int>[];

  @override
  Future<List<MailSettings>> mailAccounts() async {
    settingsReads++;
    return accounts;
  }

  @override
  Future<MailSettings> saveMailAccount(
    int id,
    Map<String, Object?> body,
  ) async {
    savedIds.add(id);
    saved.add(body);
    final updated = MailSettings.fromJson({
      ...body,
      'id': id == 0 ? 12 : id,
      'has_password': true,
    });
    if (id == 0) {
      accounts.add(updated);
    } else {
      accounts[accounts.indexWhere((a) => a.id == id)] = updated;
    }
    return updated;
  }

  @override
  Future<void> deleteMailAccount(int id) async {
    deleted.add(id);
    accounts.removeWhere((a) => a.id == id);
  }

  @override
  Future<({int messages, String folder})> testMailAccount(
    int? id,
    Map<String, Object?> body,
  ) async {
    testIds.add(id!);
    return testMail(body);
  }

  @override
  Future<MailStatus> mailStatus() async => MailStatus.fromJson({
    'configured': accounts.isNotEmpty,
    'accounts': [
      for (final a in accounts)
        {
          ...a.toJson(),
          'id': a.id,
          'address': a.username,
          'configured': true,
          'last_error': a.id == 9 ? 'Invalid code' : '',
          'log': [
            {'filename': 'team-${a.id}.pdf', 'result': 'imported', 'doc': a.id},
          ],
        },
    ],
    'log': [
      if (accounts.length == 1)
        {
          'mailbox': 'removed@example.test',
          'account_id': 9,
          'filename': 'old.pdf',
        },
      for (final a in accounts)
        {
          'mailbox': a.username,
          'account_id': a.id,
          'filename': 'item-${a.id}.pdf',
          'result': 'imported',
          'doc': a.id,
        },
    ],
  });

  @override
  Future<MailSyncResult> syncMailAccount(int id) async {
    syncIds.add(id);
    return const MailSyncResult(messages: 2, imported: 1);
  }

  @override
  Future<MailSyncResult> syncAllMail() async {
    syncs++;
    return MailSyncResult.fromJson({
      'messages': 2,
      'imported': 1,
      'failed_accounts': 1,
      'results': [
        {'id': 4, 'messages': 2, 'imported': 1},
        {'id': 9, 'error': 'Offline'},
      ],
    });
  }
}

void main() {
  multiMailboxTests();
  Future<void> mount(
    WidgetTester tester,
    _MailFixture api, {
    required bool isAdmin,
    Future<void> Function()? onDocumentsChanged,
  }) async {
    tester.view.physicalSize = const Size(1600, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DesktopMailPanel(
              api: api,
              isAdmin: isAdmin,
              onBack: () {},
              onOpenInbox: () {},
              onDocumentsChanged: onDocumentsChanged ?? () async {},
              refreshInterval: const Duration(hours: 1),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('source directory lists the mailbox next to Aliyun', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopSourcesDirectory(
            isAdmin: false,
            onOpenAliyun: () {},
            onOpenMail: () => opened++,
            onOpenIntake: () {},
            onPickLocalFiles: () {},
            onOpenPairPhone: () {},
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('source-aliyun')), findsOneWidget);
    await tester.tap(find.byKey(const Key('source-mail')));
    expect(opened, 1);
  });

  testWidgets('members see status and log but no settings', (tester) async {
    final api = _MailFixture();
    await mount(tester, api, isAdmin: false);
    expect(find.byKey(const Key('mail-settings')), findsNothing);
    expect(api.settingsReads, 0);
    expect(
      find.text(
        '收票邮箱 fapiao@ledger.example.test · 每 10 分钟自动收取 · 上次收取 2026-12-11 09:00',
      ),
      findsOneWidget,
    );
    expect(find.text('2026-12-11 08:58'), findsNWidgets(2));
    expect(find.text('logo.png'), findsOneWidget);
    expect(find.text('已跳过：图片过小，可能是签名或图标'), findsOneWidget);
    final sync = tester.widget<FilledButton>(
      find.byKey(const Key('mail-sync')),
    );
    expect(sync.onPressed, isNotNull);
  });

  testWidgets('members are told to ask an admin when nothing is set up', (
    tester,
  ) async {
    final api = _MailFixture(configured: false)..log = [];
    await mount(tester, api, isAdmin: false);
    expect(find.text('尚未配置收票邮箱。'), findsOneWidget);
    expect(find.text('请联系管理员配置收票邮箱。'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('mail-sync'))).onPressed,
      isNull,
    );
  });

  testWidgets('admin saves settings without resending the stored auth code', (
    tester,
  ) async {
    final api = _MailFixture();
    await mount(tester, api, isAdmin: true);
    expect(find.byKey(const Key('mail-settings')), findsOneWidget);
    expect(find.text('已保存'), findsOneWidget);
    expect(find.text(mailAuthCodeNote), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('mail-password')))
          .controller!
          .text,
      isEmpty,
    );

    await tester.enterText(find.byKey(const Key('mail-interval')), '15');
    await tester.tap(find.byKey(const Key('mail-save')));
    await tester.pumpAndSettle();
    expect(api.saved.single.containsKey('password'), isFalse);
    expect(api.saved.single['interval_minutes'], 15);
    expect(api.saved.single['host'], 'imap.exmail.qq.com');
    expect(find.text('已保存。'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('mail-password')),
      ' new-code ',
    );
    await tester.tap(find.byKey(const Key('mail-test')));
    await tester.pumpAndSettle();
    expect(api.tested.single['password'], 'new-code');
    expect(find.text('连接成功。文件夹「INBOX」中有 12 封邮件。'), findsOneWidget);
  });

  testWidgets('preset fills the host and Outlook cannot be saved', (
    tester,
  ) async {
    final api = _MailFixture(configured: false)..hasPassword = false;
    await mount(tester, api, isAdmin: true);
    expect(find.text('尚未保存授权码'), findsOneWidget);
    await tester.tap(find.byKey(const Key('mail-preset')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网易 163 邮箱').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('mail-host')))
          .controller!
          .text,
      'imap.163.com',
    );
    await tester.tap(find.byKey(const Key('mail-preset')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Microsoft 365 / Outlook（暂不支持）').last);
    await tester.pumpAndSettle();
    expect(find.text(mailOAuthNote), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('mail-save'))).onPressed,
      isNull,
    );
  });

  testWidgets('sync refreshes the inbox and the log', (tester) async {
    final api = _MailFixture();
    var refreshed = 0;
    await mount(
      tester,
      api,
      isAdmin: false,
      onDocumentsChanged: () async => refreshed++,
    );
    expect(find.text('new.xml'), findsNothing);
    await tester.tap(find.byKey(const Key('mail-sync')));
    await tester.pumpAndSettle();
    expect(api.syncs, 1);
    expect(refreshed, 1);
    expect(find.text('已检查 1 封邮件：1 张已进入待复核。'), findsOneWidget);
    expect(find.text('查看收件箱 ↗'), findsOneWidget);
    expect(find.text('new.xml'), findsOneWidget);
  });
}

void multiMailboxTests() {
  Finder byKey(String key) => find.byKey(Key(key));
  Future<void> tap(WidgetTester tester, String key) async {
    final target = byKey(key);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> mount(
    WidgetTester tester,
    _AccountsFixture api, {
    bool admin = false,
    VoidCallback? onInbox,
    Future<void> Function()? onChanged,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: deskTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: DesktopMailPanel(
              api: api,
              isAdmin: admin,
              onBack: () {},
              onOpenInbox: onInbox ?? () {},
              onDocumentsChanged: onChanged ?? () async {},
              refreshInterval: const Duration(hours: 1),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'members can inspect and fetch paused mailboxes and see partial failures',
    (tester) async {
      final api = _AccountsFixture();
      var opened = 0, changed = 0;
      await mount(
        tester,
        api,
        onInbox: () => opened++,
        onChanged: () async => changed++,
      );
      expect(api.settingsReads, 0);
      expect(byKey('mail-settings'), findsNothing);
      expect(find.text('team9@example.test'), findsOneWidget);
      expect(find.textContaining('Invalid code'), findsOneWidget);
      await tap(tester, 'mail-history-4');
      expect(find.text('team-4.pdf'), findsOneWidget);
      expect(find.text('item-9.pdf'), findsNothing);
      await tap(tester, 'mail-sync-9');
      expect(api.syncIds, [9]);
      expect(find.text('team-9.pdf'), findsOneWidget);
      await tap(tester, 'mail-sync');
      expect(api.syncs, 1);
      expect(changed, 2);
      expect(find.text('item-9.pdf'), findsOneWidget);
      expect(find.textContaining('Team 9 · Offline'), findsOneWidget);
      expect(
        find.textContaining(tr('Mailboxes that failed to sync: {0}.', [1])),
        findsOneWidget,
      );
      final inbox = find.text(tr('View inbox ↗'));
      await tester.ensureVisible(inbox);
      await tester.tap(inbox);
      expect(opened, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('trusted link settings are scoped, preserved and clearable', (
    tester,
  ) async {
    final api = _AccountsFixture();
    await mount(tester, api, admin: true);
    String value(String key) =>
        tester.widget<TextField>(byKey(key)).controller!.text;
    expect(value('mail-link-hosts'), isEmpty);
    await tester.enterText(byKey('mail-link-hosts'), ' bills.example.com ');
    await tester.enterText(byKey('mail-link-senders'), 'inbox@example.com');
    await tap(tester, 'mail-test');
    expect(api.tested.single['link_hosts'], 'bills.example.com');
    await tap(tester, 'mail-save');
    expect(api.saved.single['link_senders'], 'inbox@example.com');
    await tap(tester, 'mail-edit-9');
    expect(value('mail-link-hosts'), isEmpty);
    expect(value('mail-link-senders'), isEmpty);
    await tap(tester, 'mail-toggle-4');
    expect(api.saved.last['link_hosts'], 'bills.example.com');
    await tap(tester, 'mail-edit-4');
    expect(value('mail-link-senders'), 'inbox@example.com');
    await tester.enterText(byKey('mail-link-hosts'), '');
    await tester.enterText(byKey('mail-link-senders'), '');
    await tap(tester, 'mail-save');
    expect(api.saved.last['link_hosts'], '');
    expect(api.saved.last['link_senders'], '');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'admin edits, tests, pauses, adds and deletes only the selected account',
    (tester) async {
      final api = _AccountsFixture();
      await mount(tester, api, admin: true);
      await tester.enterText(byKey('mail-password'), 'discard-me');
      await tap(tester, 'mail-edit-9');
      await tap(tester, 'mail-test');
      expect(api.tested.single.containsKey('password'), isFalse);
      await tester.enterText(byKey('mail-name'), 'Sales');
      await tester.enterText(byKey('mail-folder'), 'Receipts');
      await tester.enterText(byKey('mail-interval'), '25');
      await tester.enterText(byKey('mail-lookback'), '7');
      await tap(tester, 'mail-save');
      expect(api.saved.single, {
        'name': 'Sales',
        'host': 'imap.example.test',
        'username': 'team9@example.test',
        'port': 993,
        'enabled': false,
        'interval_minutes': 25,
        'lookback_days': 7,
        'folder': 'Receipts',
      });
      await tap(tester, 'mail-add');
      await tester.enterText(byKey('mail-name'), 'Purchasing');
      await tester.enterText(byKey('mail-user'), 'buyer@example.test');
      await tester.enterText(byKey('mail-password'), 'mock-code');
      await tap(tester, 'mail-toggle-4');
      expect(api.saved.last, {
        ...api.accounts.first.toJson(),
        'enabled': false,
      });
      await tap(tester, 'mail-toggle-4');
      expect(api.saved.last['enabled'], isTrue);
      await tap(tester, 'mail-test');
      expect(api.testIds, [9, 0]);
      expect(api.tested.last['password'], 'mock-code');
      await tap(tester, 'mail-save');
      expect(api.savedIds, [9, 4, 4, 0]);
      expect(api.accounts.last.name, 'Purchasing');
      expect(
        tester.widget<TextField>(byKey('mail-password')).controller!.text,
        isEmpty,
      );
      await tap(tester, 'mail-delete-12');
      expect(
        find.text(
          tr('Delete “{0}”? Previously imported documents will be kept.', [
            'Purchasing · buyer@example.test',
          ]),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(tr('Cancel')));
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      await tap(tester, 'mail-delete-12');
      await tap(tester, 'mail-confirm-delete');
      expect(api.deleted, [12]);
      expect(byKey('mail-edit-12'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'last deletion restores the first mailbox form and disabled sync',
    (tester) async {
      final api = _AccountsFixture()..accounts.removeLast();
      await mount(tester, api, admin: true);
      expect(find.text('removed@example.test'), findsOneWidget);
      await tap(tester, 'mail-sync');
      expect(api.syncIds, [4]);
      expect(api.syncs, 0);
      await tap(tester, 'mail-delete-4');
      await tap(tester, 'mail-confirm-delete');
      expect(tester.widget<FilledButton>(byKey('mail-sync')).onPressed, isNull);
      expect(
        tester.widget<TextField>(byKey('mail-user')).controller!.text,
        isEmpty,
      );
      await tap(tester, 'mail-test');
      expect(api.testIds, [0]);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
