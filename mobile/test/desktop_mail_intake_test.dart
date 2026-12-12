import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_sources.dart';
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

void main() {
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
