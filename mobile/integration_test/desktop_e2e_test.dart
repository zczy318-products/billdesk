import 'dart:convert';
import 'dart:io';

import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_preferences.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

Future<int> _freePort() async {
  final sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = sock.port;
  await sock.close();
  return port;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 45),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 120));
    if (finder.evaluate().isNotEmpty) return;
  }
  final visible = tester
      .widgetList<Text>(find.byType(Text))
      .map((w) => w.data)
      .whereType<String>()
      .take(80);
  throw TestFailure(
    'Timed out waiting for $finder. Screen: ${visible.join(" | ")}',
  );
}

Future<void> _pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 120));
    if (finder.evaluate().isEmpty) return;
  }
  throw TestFailure('Timed out waiting for $finder to disappear');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadTranslations());

  testWidgets(
    'real macOS desktop app runs setup, batch sample import, side-by-side review, approval, and Excel export against isolated backend',
    (tester) async {
      final webPort = await _freePort();
      final devPort = await _freePort();
      final tmpDir = await Directory.systemTemp.createTemp(
        'billdesk-flutter-desktop-it-',
      );
      final dataDir = Directory(p.join(tmpDir.path, 'data'))
        ..createSync(recursive: true);
      final exportPath = p.join(tmpDir.path, 'desktop-reviewed.xlsx');

      final repoRoot = p.normalize(
        Platform.environment['BILLDESK_BACKEND_DIR'] ??
            p.join(Directory.current.path, '..'),
      );
      final pythonBin =
          Platform.environment['BILLDESK_PYTHON'] ??
          p.join(repoRoot, '.venv', 'bin', 'python');
      final modelsDir =
          Platform.environment['BILLDESK_MODELS'] ?? p.join(repoRoot, 'models');

      final serverEnv = Map<String, String>.from(Platform.environment)
        ..['BILLDESK_DATA'] = dataDir.path
        ..['BILLDESK_WEB_PORT'] = '$webPort'
        ..['BILLDESK_DEVICE_PORT'] = '$devPort'
        ..['BILLDESK_MODELS'] = modelsDir
        ..['BILLDESK_LAN_IP'] = '127.0.0.1'
        ..['BILLDESK_LEGACY_WEB'] = '0'
        ..['PYTHONUNBUFFERED'] = '1';

      final proc = await Process.start(
        pythonBin,
        ['serve.py'],
        workingDirectory: repoRoot,
        environment: serverEnv,
      );
      final origin = Uri(scheme: 'http', host: '127.0.0.1', port: webPort);
      try {
        final readyDeadline = DateTime.now().add(const Duration(seconds: 25));
        while (DateTime.now().isBefore(readyDeadline)) {
          if (await DesktopBackendManager.probeBilldesk(origin)) break;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        expect(await DesktopBackendManager.probeBilldesk(origin), isTrue);

        final pdfData = await rootBundle.load('assets/samples/office.pdf');
        final pngData = await rootBundle.load('assets/samples/freight.png');
        final pdfFile = XFile.fromData(
          pdfData.buffer.asUint8List(
            pdfData.offsetInBytes,
            pdfData.lengthInBytes,
          ),
          path: p.join(tmpDir.path, 'office.pdf'),
        );
        final pngFile = XFile.fromData(
          pngData.buffer.asUint8List(
            pngData.offsetInBytes,
            pngData.lengthInBytes,
          ),
          path: p.join(tmpDir.path, 'freight.png'),
        );

        final backend = DesktopBackendManager(initialOrigin: origin);
        final api = DesktopApiClient(
          baseUri: origin,
          sessionStore: MemoryDesktopSessionStore(),
        );

        await tester.pumpWidget(
          DesktopWorkbenchApp(
            backend: backend,
            api: api,
            updater: const DesktopUpdater(),
            filesPicker: () async => [pdfFile, pngFile],
            saveLocationPicker: (_) async => exportPath,
          ),
        );

        // 1. Setup workspace admin using the real bootstrap.token from isolated BILLDESK_DATA.
        await _pumpUntil(tester, find.byKey(const Key('setup-token-field')));
        final bootstrapToken = File(
          p.join(dataDir.path, 'bootstrap.token'),
        ).readAsStringSync().trim();
        await tester.enterText(
          find.byKey(const Key('setup-token-field')),
          bootstrapToken,
        );
        await tester.enterText(
          find.byKey(const Key('setup-email-field')),
          'accountant@macos-e2e.example',
        );
        addTearDown(() => appLocale.value = chinese);
        appLocale.value = english;
        await _pumpUntil(tester, find.text('Create workspace administrator'));
        await tester.pumpAndSettle();
        expect(find.text('accountant@macos-e2e.example'), findsOneWidget);
        const samplePassword = 'macos-desktop-e2e-pass';
        for (final id in ['setup-password-field', 'setup-confirm-field']) {
          final field = find.byKey(Key(id));
          await tester.ensureVisible(field);
          await tester.enterText(field, samplePassword);
          await tester.pumpAndSettle();
          expect(
            tester.widget<TextField>(field).controller!.text,
            samplePassword,
            reason: id,
          );
        }
        await tester.ensureVisible(
          find.byKey(const Key('setup-submit-button')),
        );
        await tester.tap(find.byKey(const Key('setup-submit-button')));

        final inboxNav = find.byKey(const Key('nav-inbox'));
        await _pumpUntil(tester, inboxNav);
        await tester.tap(inboxNav);
        await _pumpUntil(tester, find.text('Document inbox'));
        expect(backend.ownership, BackendOwnership.externalReused);

        Future<void> open(String id) async {
          final button = find.byKey(Key(id));
          await _pumpUntil(tester, button);
          await tester.ensureVisible(button);
          await tester.tap(button);
          await tester.pumpAndSettle();
        }

        addTearDown(() => desktopThemeMode.value = ThemeMode.system);
        desktopThemeMode.value = ThemeMode.dark;
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          Theme.of(
            tester.element(find.byKey(const Key('desktop-settings'))),
          ).brightness,
          Brightness.dark,
        );
        await open('settings-connection');
        await open('settings-connect');
        await open('test-workspace');
        await _pumpUntil(tester, find.text('The workspace responded.'));
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await open('settings-data');
        await _pumpUntil(
          tester,
          find.text(dataDir.resolveSymbolicLinksSync(), findRichText: true),
        );
        await tester.tap(find.text('Back up now'));
        await _pumpUntil(tester, find.text('Backup complete.'));
        await open('settings-ai');
        await _pumpUntil(tester, find.byKey(const Key('ai-model')));
        await open('settings-mail');
        await _pumpUntil(tester, find.byKey(const Key('mail-host')));
        const draftEmail = 'settings-draft@example.test';
        await tester.enterText(find.byKey(const Key('mail-user')), draftEmail);
        await open('settings-general');
        await open('settings-mail');
        expect(find.text(draftEmail), findsOneWidget);
        await open('settings-devices');
        await open('pair-phone-button');
        await _pumpUntil(tester, find.text('Connect phone'));
        Navigator.of(tester.element(find.byType(Dialog).last)).pop();
        await tester.pumpAndSettle();
        await open('settings-integrations');
        expect(find.text('Odoo 18 vendor bills'), findsOneWidget);
        await open('settings-about');
        expect(find.text(companyLegalName, findRichText: true), findsOneWidget);
        await open('service-status-button');
        expect(find.text('Check test update feed'), findsOneWidget);
        Navigator.of(tester.element(find.byType(Dialog).last)).pop();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Apache License 2.0'));
        await tester.tap(find.text('Apache License 2.0'));
        await _pumpUntil(
          tester,
          find.textContaining('TERMS AND CONDITIONS', findRichText: true),
        );
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await open('settings-close');
        expect(find.text('Document inbox'), findsOneWidget);
        await open('settings-button');
        await open('settings-data');
        await _pumpUntil(tester, find.text('Restore'));
        await tester.tap(find.text('Restore').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Ledger backups'), findsOneWidget);
        await tester.tap(find.text('Restore').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm restore'));
        await _pumpUntil(tester, find.text('Workspace overview'));
        await tester.pumpAndSettle();
        await tester.tap(inboxNav);
        await _pumpUntil(tester, find.text('Document inbox'));

        // 2. Batch import PDF + PNG via the desktop UI button.
        await tester.tap(find.byKey(const Key('pick-files-button')));
        await _pumpUntil(
          tester,
          find.byKey(const Key('doc-action-1')),
          timeout: const Duration(seconds: 60),
        );
        // Wait until PDF extraction & PaddleOCR finish and action button is enabled.
        final ocrDeadline = DateTime.now().add(const Duration(seconds: 60));
        while (DateTime.now().isBefore(ocrDeadline)) {
          await tester.pump(const Duration(milliseconds: 300));
          final btn = tester.widget<OutlinedButton>(
            find.byKey(const Key('doc-action-1')),
          );
          if (btn.onPressed != null) break;
        }

        // 3. Open side-by-side review dialog, edit supplier, and approve.
        await tester.tap(find.byKey(const Key('doc-action-1')));
        await _pumpUntil(
          tester,
          find.byKey(const Key('review-field-supplier')),
        );
        await tester.enterText(
          find.byKey(const Key('review-field-supplier')),
          '桌面实测供应商有限公司',
        );
        const corrections = {
          'buyer': 'Office Test Buyer',
          'buyer_tax_id': 'BUYER017',
          'supplier_tax_id': 'SELLER015',
          'paid': '280.00',
          'balance': '1000.00',
        };
        for (final entry in corrections.entries) {
          final field = find.byKey(Key('review-field-${entry.key}'));
          await tester.ensureVisible(field);
          await tester.enterText(field, entry.value);
          await tester.pump();
        }
        final category = find.byKey(const Key('review-field-category'));
        await tester.ensureVisible(category);
        await tester.pumpAndSettle();
        await tester.tap(category);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cloud services').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('review-approve-button')));
        await _pumpUntilGone(
          tester,
          find.byKey(const Key('review-approve-button')),
        );
        await tester.pump(const Duration(milliseconds: 250));

        final saved = (await api.docDetail(1)).fields;
        for (final entry in corrections.entries) {
          expect(saved[entry.key], entry.value);
        }
        expect(categoryLabel(saved['category']!), 'Cloud services');

        // 4. Switch to Reviewed Ledger and export real Excel from FastAPI backend.
        await tester.tap(find.byKey(const Key('nav-ledger')));
        await _pumpUntil(tester, find.byKey(const Key('export-excel-button')));
        await _pumpUntil(tester, find.text('桌面实测供应商有限公司'));
        await tester.tap(find.byKey(const Key('export-excel-button')));
        final fileDeadline = DateTime.now().add(const Duration(seconds: 15));
        while (DateTime.now().isBefore(fileDeadline)) {
          await tester.pump(const Duration(milliseconds: 100));
          if (File(exportPath).existsSync()) break;
        }
        expect(File(exportPath).existsSync(), isTrue);
        // Verify the exported openpyxl workbook using Python's openpyxl directly.
        final inspect = await Process.run(pythonBin, [
          '-c',
          '''
import json, sys
from openpyxl import load_workbook
wb = load_workbook(sys.argv[1])
ws = wb["已复核账单"]
print(json.dumps({
    "rows": ws.max_row,
    "supplier": ws["C2"].value,
    "total": float(ws["F2"].value),
}, ensure_ascii=False))
''',
          exportPath,
        ]);
        expect(inspect.exitCode, 0, reason: inspect.stderr.toString());
        final parsed =
            jsonDecode(inspect.stdout.toString()) as Map<String, dynamic>;
        expect(parsed['rows'], 2);
        expect(parsed['supplier'], '桌面实测供应商有限公司');
        expect(parsed['total'], 1280.0);

        // 5. Verify Invoice Sources -> Aliyun panel renders cleanly.
        await tester.tap(find.byKey(const Key('nav-sources')));
        await _pumpUntil(tester, find.byKey(const Key('source-aliyun')));
        await tester.tap(find.byKey(const Key('source-aliyun')));
        await _pumpUntil(
          tester,
          find.byKey(const Key('aliyun-connect-button')),
        );

        // Activate an invited member without a browser workbench.
        final invite = await api.createInvite('member@macos-e2e.example');
        await tester.tap(find.byKey(const Key('logout-button')));
        await _pumpUntil(tester, find.text('Activate with link'));
        await tester.tap(find.text('Activate with link'));
        final inviteField = find.byKey(const Key('invite-token-field'));
        await _pumpUntil(tester, inviteField);
        await tester.enterText(inviteField, invite.inviteUrl);
        await tester.tap(find.text('Verify invitation'));
        await _pumpUntil(tester, find.text(invite.email));
        for (final field in ['invite-password-field', 'invite-confirm-field']) {
          await tester.enterText(
            find.byKey(Key(field)),
            'sample-member-password',
          );
        }
        final activate = find.byKey(const Key('invite-activate-button'));
        await tester.ensureVisible(activate);
        await tester.tap(activate);
        await _pumpUntil(tester, inboxNav);
        expect((await api.authStatus()).user?.email, invite.email);

        await open('settings-button');
        expect(find.byKey(const Key('settings-data')), findsNothing);
        expect(find.byKey(const Key('settings-ai')), findsNothing);
        await open('settings-close');

        // Verify backend.shutdown() does NOT kill the externally started server.
        await backend.shutdown();
        expect(await DesktopBackendManager.probeBilldesk(origin), isTrue);
      } finally {
        proc.kill(ProcessSignal.sigterm);
        await proc.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            proc.kill(ProcessSignal.sigkill);
            return -9;
          },
        );
        if (tmpDir.existsSync()) {
          await tmpDir.delete(recursive: true);
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
