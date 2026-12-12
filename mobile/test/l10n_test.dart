import 'dart:convert';
import 'dart:io';

import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/incoming_intake.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:billdesk_mobile/ledger.dart';
import 'package:billdesk_mobile/main.dart';
import 'package:billdesk_mobile/workspace_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _EmptyLedger extends Fake implements Ledger {
  @override
  DeskClient? get remote => null;
  @override
  Future<List<Bill>> all() async => [];
  @override
  Future<int?> scanClientHint() async => null;
  @override
  Future<ClientCatalogSnapshot> readClientCatalog() async =>
      const ClientCatalogSnapshot(presence: ClientCatalogPresence.unknown);
}

void main() {
  tearDown(() => appLocale.value = chinese);

  test('catalogs agree on shared strings and placeholders', () async {
    final seen = <String, String>{};
    List<String> args(String value) =>
        RegExp(r'\{\d+\}').allMatches(value).map((m) => m[0]!).toList()..sort();
    await loadTranslations(
      read: (path) async {
        final content = await File(path).readAsString();
        final entries = (jsonDecode(content) as Map).cast<String, String>();
        for (final entry in entries.entries) {
          expect(entry.value, isNotEmpty, reason: entry.key);
          expect(args(entry.key), args(entry.value), reason: entry.key);
          expect(
            seen.putIfAbsent(entry.key, () => entry.value),
            entry.value,
            reason: entry.key,
          );
        }
        return content;
      },
    );
    expect(tr('Language'), isNot('Language'));
    const name = r'Company {1} $&';
    expect(tr('Exported {0} to {1}', [name, 'file']), contains(name));
    appLocale.value = english;
    expect(tr('Exported {0} to {1}', [name, 'file']), 'Exported $name to file');
    expect(categoryLabel(categories.first), 'Office supplies');
    expect(categoryLabel(name), name);
  });

  test('assignment explanations preserve quoted names and OCR evidence', () {
    final name = '${tr('Save')} {1}';
    final keyword = '${tr('Inbox')} {0}';
    final reason = [
      tr('Buyer tax ID matches “{0}”. This is a purchase.', [name]),
      tr('Classified as {1} based on “{0}”.', [keyword, categories.first]),
    ].join(tr('; '));
    expect(classificationReasonLabel(reason), reason);
    appLocale.value = english;
    expect(
      classificationReasonLabel(reason),
      'Buyer tax ID matches “$name”. This is a purchase. Classified as Office supplies based on “$keyword”.',
    );
  });

  test(
    'language survives restart and falls back for invalid preferences',
    () async {
      final dir = await Directory.systemTemp.createTemp('billdesk-language-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/prefs/locale');
      await restoreLanguage(preference: file);
      expect(appLocale.value, chinese);
      await selectLanguage(english, preference: file);
      appLocale.value = chinese;
      await restoreLanguage(preference: file);
      expect(appLocale.value, english);
      await file.writeAsBytes([0xff]);
      await restoreLanguage(preference: file);
      expect(appLocale.value, chinese);
    },
  );

  testWidgets(
    'phone language menu preserves search and the active ledger tab',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('billdesk-picker-');
      addTearDown(() => dir.deleteSync(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => dir.path,
      );
      final intake = DirectoryIncomingIntake([]);
      addTearDown(intake.dispose);
      final ledger = _EmptyLedger();
      await tester.pumpWidget(
        BilldeskApp(
          home: Inbox(
            initialBook: ledger,
            initialHome: ledger,
            intakeBridge: intake,
            enableAppLinks: false,
            enablePeriodicSync: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final original = tr('My ledger');
      await tester.enterText(find.byType(TextField), 'Invoice {1}');
      await tester.tap(find.byKey(const Key('language-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 50 && appLocale.value != english; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(appLocale.value, english, reason: dir.listSync().toString());
      expect(find.text('Invoice {1}'), findsOneWidget);
      expect(find.text('My ledger'), findsOneWidget);
      await tester.tap(find.text('My ledger'));
      await tester.pumpAndSettle();
      expect(find.text('Reviewed ledger'), findsOneWidget);
      appLocale.value = chinese;
      await tester.pumpAndSettle();
      expect(find.text(original), findsOneWidget);
      expect(find.text(tr('Reviewed ledger')), findsOneWidget);
    },
  );
}
