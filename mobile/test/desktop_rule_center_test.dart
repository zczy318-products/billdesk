import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_batch.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_rules.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _fields = {'client_id': '4', 'direction': 'purchase', 'tags': 'original'};
const _doc = {'id': 7, 'name': 'sample.xml', 'revision': 2, 'fields': _fields};

class _Api extends DesktopApiClient {
  _Api()
    : super(
        baseUri: Uri.parse('http://127.0.0.1:1'),
        sessionStore: MemoryDesktopSessionStore(),
      );

  bool enabled = true;
  final toggles = <bool>[];
  final trials = <bool>[];
  final submissions = <(bool, List<Map<String, Object>>)>[];

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async => const [
    LedgerClient(id: 4, name: 'North'),
    LedgerClient(id: 5, name: 'South'),
  ];

  @override
  Future<Map<String, dynamic>> batchSuggestions(List<int> ids) async {
    expect(ids, [7]);
    return {
      'items': [
        {
          ..._doc,
          'suggested': {..._fields, 'client_id': '5', 'tags': 'suggested'},
          'reason': 'Matched rule',
          'issues': ['Owner confirmation required'],
        },
      ],
      'skipped': [],
    };
  }

  @override
  Future<Map<String, dynamic>> batchReview(
    List<Map<String, Object>> docs, {
    required bool approve,
  }) async {
    submissions.add((approve, docs));
    return docs.single['confirm_client'] == true
        ? {
            'updated': [7],
            'skipped': [],
          }
        : {
            'updated': [],
            'skipped': [
              {'id': 7, 'reason': 'Owner confirmation required'},
            ],
          };
  }

  @override
  Future<List<Map<String, dynamic>>> listRules() async => [
    {'id': 3, 'client_name': 'North', 'keyword': 'sample', 'enabled': enabled},
  ];

  @override
  Future<void> setRuleEnabled(int id, bool enabled) async {
    expect(id, 3);
    this.enabled = enabled;
    toggles.add(enabled);
  }

  @override
  Future<Map<String, dynamic>> testRule(int id) async {
    expect(id, 3);
    trials.add(enabled);
    return {
      'count': 1,
      'items': [
        {'id': 7, 'name': 'sample.xml', 'status': 'review', 'tags': 'original'},
      ],
    };
  }
}

Future<void> _open(WidgetTester tester, Widget dialog) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showDialog<void>(context: context, builder: (_) => dialog),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, find.text('Open'));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('batch editing sends the revision and explicit confirmation', (
    tester,
  ) async {
    final api = _Api();
    await _open(
      tester,
      DesktopBatchDialog(api: api, docs: [DesktopDoc.fromJson(_doc)]),
    );
    expect(find.textContaining('Matched rule'), findsOneWidget);
    expect(find.textContaining('suggested'), findsOneWidget);
    expect(api.submissions, isEmpty);

    await _tap(tester, find.byType(Checkbox).first);
    final approval = find.widgetWithText(
      FilledButton,
      '\u786e\u8ba4\u590d\u6838',
    );
    final confirm = find.widgetWithText(
      FilledButton,
      '\u786e\u5b9a\u786e\u8ba4\u590d\u6838',
    );
    await _tap(tester, approval);
    await _tap(tester, confirm);
    expect(api.submissions.single.$2.single['confirm_client'], isNull);
    expect(
      find.textContaining('#7 · Owner confirmation required'),
      findsOneWidget,
    );

    await _tap(tester, find.widgetWithText(TextButton, '\u7f16\u8f91'));
    await tester.enterText(find.byType(TextFormField).last, 'edited');
    await _tap(tester, find.widgetWithText(FilledButton, '\u5e94\u7528'));
    await _tap(tester, find.byType(CheckboxListTile));
    await _tap(tester, approval);
    await _tap(tester, confirm);
    final (approve, docs) = api.submissions.last;
    expect(approve, isTrue);
    expect(docs.single, {
      'id': 7,
      'revision': 2,
      'fields': {
        ..._fields,
        'client_id': '5',
        'tags': 'edited',
        'invoice_kind': '',
        'category': '',
      },
      'confirm_client': true,
    });
    expect(find.textContaining('sample.xml'), findsNothing);
  });

  testWidgets('disabled rule can dry-run and then be re-enabled', (
    tester,
  ) async {
    final api = _Api();
    await _open(tester, DesktopRulesDialog(api: api));
    final toggle = find.byType(Switch);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    await _tap(tester, toggle);
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await _tap(tester, find.widgetWithText(TextButton, '\u8bd5\u8dd1'));
    expect(find.textContaining('sample.xml'), findsOneWidget);
    expect(find.textContaining('original'), findsOneWidget);
    await _tap(tester, find.widgetWithText(TextButton, '\u8fd4\u56de'));
    await _tap(tester, toggle);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(api.toggles, [false, true]);
    expect(api.trials, [false]);
  });
}
