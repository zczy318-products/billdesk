import 'dart:io';

import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_preferences.dart';
import 'package:billdesk_mobile/desktop/desktop_settings.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final office = Uri.https('office.example.test');

class _Backend extends DesktopBackendManager {
  _Backend() : super(initialOrigin: office);
  @override
  Future<void> ensureRunning({void Function(String)? onProgress}) async {}
}

class _Service extends DesktopApiClient {
  _Service()
    : super(baseUri: office, sessionStore: MemoryDesktopSessionStore());
  @override
  Future<AuthStatus> authStatus() async =>
      const AuthStatus(initialized: true, authenticated: false);
  int requests = 0;
  @override
  Future<DesktopSettingsStatus> settingsStatus() async {
    requests++;
    throw const DesktopApiException(404, 'Not found');
  }
}

void main() {
  tearDown(() {
    desktopThemeMode.value = ThemeMode.system;
    appLocale.value = chinese;
  });

  test('product version and license match the release inputs', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: $desktopAppVersion+'),
    );
    expect(
      File('assets/licenses/Apache-2.0.txt').readAsStringSync(),
      File('../LICENSE').readAsStringSync(),
    );
  });

  test(
    'appearance persists independently, invalid choices follow the system',
    () async {
      final temp = Directory.systemTemp.createTempSync('settings-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final file = File('${temp.path}/mode');
      for (final mode in ThemeMode.values) {
        await selectDesktopTheme(mode, preference: file);
        desktopThemeMode.value = ThemeMode.system;
        await restoreDesktopTheme(preference: file);
        expect(desktopThemeMode.value, mode);
      }
      await file.writeAsString('unknown');
      desktopThemeMode.value = ThemeMode.dark;
      await restoreDesktopTheme(preference: file);
      expect(desktopThemeMode.value, ThemeMode.system);
      await expectLater(
        selectDesktopTheme(ThemeMode.light, preference: File(temp.path)),
        throwsA(isA<FileSystemException>()),
      );
      expect(desktopThemeMode.value, ThemeMode.system);
    },
  );

  testWidgets(
    'shortcut, language, appearance and a login draft survive a round trip',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 640);
      addTearDown(tester.view.reset);
      final temp = Directory.systemTemp.createTempSync('settings-');
      addTearDown(() => temp.deleteSync(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => temp.path,
      );
      final service = _Service();
      await tester.pumpWidget(
        DesktopWorkbenchApp(backend: _Backend(), api: service),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('login-email-field')),
        'member@example.test',
      );
      final modifier = Platform.isMacOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
      final dialog = find.byKey(const Key('desktop-settings'));
      expect(dialog, findsOneWidget);
      expect(find.byKey(const Key('settings-data')), findsNothing);
      await tester.tap(find.byKey(const Key('settings-language')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English').last);
      Future<void> waitFor(bool Function() done) async {
        await tester.pumpAndSettle();
        for (var i = 0; i < 70 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(done(), isTrue);
      }

      await waitFor(() => appLocale.value == english);
      expect(find.text('Appearance'), findsOneWidget);
      for (final mode in ThemeMode.values.reversed) {
        await tester.tap(
          find.text(
            {
              ThemeMode.light: 'Light',
              ThemeMode.dark: 'Dark',
              ThemeMode.system: 'System',
            }[mode]!,
          ),
        );
        await waitFor(() => desktopThemeMode.value == mode);
        expect(
          Theme.of(tester.element(dialog)).brightness,
          mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
        );
      }
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(dialog)).brightness, Brightness.dark);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(find.text('member@example.test'), findsOneWidget);
      expect(service.requests, 0);
      expect(File('${temp.path}/billdesk-theme').readAsStringSync(), 'system');
      expect(File('${temp.path}/billdesk-language').readAsStringSync(), 'en');
    },
  );

  testWidgets('old servers degrade gracefully and only admins query status', (
    tester,
  ) async {
    final service = _Service();
    for (final role in ['member', 'admin']) {
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopSettings(
            key: ValueKey(role),
            user: WorkspaceUser(
              id: 1,
              email: 'member@example.test',
              role: role,
            ),
            api: service,
            backend: _Backend(),
            updater: const DesktopUpdater(),
            initialPage: SettingsPage.integrations,
            onConnect: () {},
            onService: () {},
            onPair: () {},
            onRestored: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(service.requests, role == 'admin' ? 1 : 0);
      expect(
        find.text(tr('Configuration status unavailable'), findRichText: true),
        role == 'admin' ? findsOneWidget : findsNothing,
      );
    }
  });
}
