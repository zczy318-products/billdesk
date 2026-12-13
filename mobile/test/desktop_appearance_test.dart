import 'dart:io';

import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desk_style.dart';
import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_app.dart';
import 'package:billdesk_mobile/desktop/desktop_dashboard.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_monthly_export.dart';
import 'package:billdesk_mobile/desktop/desktop_updater.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/services.dart';
import 'package:billdesk_mobile/desktop/desktop_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _office = Uri.https('workspace.example.test');

class _Office extends DesktopBackendManager {
  _Office() : super(initialOrigin: _office);
  @override
  Future<void> ensureRunning({void Function(String)? onProgress}) async {}
}

class _Member extends DesktopApiClient {
  _Member()
    : super(baseUri: _office, sessionStore: MemoryDesktopSessionStore());
  @override
  Future<AuthStatus> authStatus() async => const AuthStatus(
    initialized: true,
    authenticated: true,
    user: WorkspaceUser(
      id: 2,
      role: 'member',
      email: 'member@example.test',
      appearanceId: 'profile',
      modernDefault: true,
    ),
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
}

void main() {
  testWidgets(
    'a member can change appearance without losing the active filter',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 920);
      appLocale.value = english;
      final dir = Directory.systemTemp.createTempSync('appearance-ui-');
      addTearDown(() {
        tester.view.reset();
        leaveAccountAppearance();
        appLocale.value = chinese;
        dir.deleteSync(recursive: true);
      });
      await tester.runAsync(
        () =>
            restoreDesktopTheme(preference: File('${dir.path}/billdesk-theme')),
      );
      Finder byId(String id) => find.byKey(Key(id));
      Future<void> waitFor(bool Function() ready) async {
        for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(ready(), isTrue);
        await tester.pumpAndSettle();
      }

      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> launch() async {
        await tester.pumpWidget(
          DesktopWorkbenchApp(
            backend: _Office(),
            api: _Member(),
            updater: const DesktopUpdater(),
          ),
        );
        await waitFor(() => byId('nav-inbox').evaluate().isNotEmpty);
      }

      await launch();
      expect(byId('overview-import'), findsOneWidget);
      expect(byId('nav-members'), findsNothing);
      expect(desktopAppearance.value.tone, DeskTone.jade);
      await tap(find.text('Find invoices'));
      await tester.enterText(find.byType(TextField), 'absent');
      await tester.pumpAndSettle();
      expect(find.text('No matching invoices'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tap(byId('nav-inbox'));
      await tester.enterText(byId('filter-tag'), 'travel');
      await tester.pumpAndSettle();
      await tap(byId('appearance-button'));
      expect(byId('settings-data'), findsNothing);
      await tap(byId('appearance-midnight'));
      await waitFor(() => desktopThemeMode.value == ThemeMode.dark);
      await tap(find.text('Compact'));
      await waitFor(() => desktopAppearance.value.compact);
      await tap(find.text('Top navigation'));
      await waitFor(() => !desktopAppearance.value.modern);
      await tap(byId('settings-close'));
      expect(byId('appearance-button'), findsNothing);
      expect(find.text('travel'), findsOneWidget);
      expect(byId('nav-members'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      leaveAccountAppearance();
      tester.view.physicalSize = const Size(960, 640);
      await launch();
      expect(desktopAppearance.value.tone, DeskTone.midnight);
      expect(desktopAppearance.value.compact, isTrue);
      expect(desktopAppearance.value.modern, isFalse);
      await tap(byId('settings-button'));
      await tap(byId('settings-appearance'));
      await tap(byId('appearance-reset'));
      await waitFor(() => desktopAppearance.value.modern);
      await tap(byId('settings-close'));
      expect(desktopAppearance.value.tone, DeskTone.jade);
      expect(byId('overview-import'), findsOneWidget);
      await tap(byId('nav-inbox'));
      expect(byId('filter-tag'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'new and upgraded profiles stay independent and preserve legacy mode',
    () async {
      final dir = Directory.systemTemp.createTempSync('appearance-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final legacy = File('${dir.path}/billdesk-theme');
      await restoreDesktopTheme(preference: legacy);
      await selectDesktopTheme(ThemeMode.dark, preference: legacy);
      Future<void> load(String id, bool modern) =>
          restoreAccountAppearance(id, modernDefault: modern, directory: dir);
      await load('first', false);
      expect(desktopAppearance.value.modern, isFalse);
      expect(desktopThemeMode.value, ThemeMode.dark);
      await selectAppearance(
        const DeskAppearanceSettings(
          modern: true,
          tone: DeskTone.indigo,
          compact: true,
        ),
        mode: ThemeMode.light,
      );
      await load('second', true);
      expect(desktopAppearance.value.tone, DeskTone.jade);
      expect(desktopAppearance.value.modern, isTrue);
      expect(desktopAppearance.value.compact, isFalse);
      expect(desktopThemeMode.value, ThemeMode.system);
      await selectDesktopTheme(ThemeMode.dark);
      await load('first', false);
      expect(desktopAppearance.value.tone, DeskTone.indigo);
      expect(desktopAppearance.value.compact, isTrue);
      expect(desktopThemeMode.value, ThemeMode.light);
      await resetAccountAppearance();
      await load('first', false);
      expect(desktopAppearance.value.tone, DeskTone.classic);
      expect(desktopThemeMode.value, ThemeMode.dark);
      await load('second', true);
      expect(desktopThemeMode.value, ThemeMode.dark);
      leaveAccountAppearance();
      expect(desktopAppearance.value.modern, isFalse);
      expect(legacy.readAsStringSync(), 'dark');
    },
  );

  test('tokens keep legible foregrounds across every backdrop', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance() + 0.05;
      final y = b.computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    for (final tone in DeskTone.values) {
      for (final dark in [false, true]) {
        final p = DeskPalette(
          dark,
          DeskAppearanceSettings(tone: tone, modern: true),
        );
        expect(contrast(p.ink, p.paper), greaterThan(7));
        expect(contrast(p.secondaryInk, p.paper), greaterThan(4.5));
        expect(contrast(p.actionInk, p.onActionInk), greaterThan(4.5));
        expect(contrast(p.sideInk, p.side), greaterThan(4.5));
      }
    }
  });
}
