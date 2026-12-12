import 'dart:async';

import 'package:billdesk_mobile/desktop/backend_manager.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_auth.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Backend extends DesktopBackendManager {
  _Backend(this.owned)
    : super(initialOrigin: Uri.parse('http://127.0.0.1:42223'));
  final bool owned;
  final code = Completer<String?>();
  @override
  bool get canAutoReadBootstrapToken => owned;
  @override
  Future<String?> readLocalBootstrapToken() => code.future;
}

void main() {
  final token = find.byKey(const Key('setup-token-field'));
  Future<void> showGate(
    WidgetTester tester,
    _Backend backend, {
    bool initialized = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DesktopAuthGate(
          api: DesktopApiClient(
            baseUri: backend.targetOrigin,
            sessionStore: MemoryDesktopSessionStore(),
          ),
          backend: backend,
          initialized: initialized,
          onAuthenticated: (_) {},
          onConnectionSettings: () {},
        ),
      ),
    );
  }

  for (final owned in [true, false]) {
    testWidgets('setup fills only the managed local code (owned=$owned)', (
      tester,
    ) async {
      final backend = _Backend(owned);
      await showGate(tester, backend);
      backend.code.complete('local-code');
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(token).controller!.text,
        owned ? 'local-code' : '',
      );
    });
  }
  testWidgets('late automatic read keeps manual setup input', (tester) async {
    final backend = _Backend(true);
    await showGate(tester, backend);
    await tester.enterText(token, 'manual-code');
    backend.code.complete('local-code');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(token).controller!.text, 'manual-code');
  });
  testWidgets('an invitation from another workspace stays local', (
    tester,
  ) async {
    await showGate(tester, _Backend(false), initialized: true);
    await tester.tap(find.text(tr('Activate with link')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('invite-token-field')),
      'https://office.example/#invite=test-token',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      find.text(
        tr(
          'This invitation is for another workspace. Switch to its address in Connection settings first.',
        ),
      ),
      findsOneWidget,
    );
  });
}
