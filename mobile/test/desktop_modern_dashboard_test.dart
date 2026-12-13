import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desk_style.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_dashboard.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_monthly_export.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends Fake implements DesktopApiClient {
  final DashboardData data;
  _Api(this.data);
  @override
  Future<DashboardData> dashboard({String month = ''}) async => data;
  @override
  Future<MonthlyExportMonths> exportMonths({
    DocFilter filter = const DocFilter(),
  }) async => const MonthlyExportMonths(invoiceDate: ['2020-01']);
}

const _cny = DashboardTotal(currency: 'CNY', total: 1020, count: 1);
const _usd = DashboardTotal(currency: 'USD', total: -300, count: 1);
const _data = DashboardData(
  month: '2026-03',
  pending: 2,
  processing: 1,
  approvedCount: 2,
  kinds: {'failed': 1, 'missing': 1},
  totals: [_cny, _usd],
  previousTotals: [_cny],
  trend: [
    DashboardTrendMonth(month: '2026-01', totals: [_usd]),
    DashboardTrendMonth(month: '2026-02', totals: [_cny]),
    DashboardTrendMonth(month: '2026-03', totals: [_cny, _usd]),
  ],
  byEntity: [
    DashboardRanked(
      key: '4',
      name: 'North',
      currency: 'CNY',
      total: 1020,
      count: 1,
    ),
  ],
  sources: [DashboardSource(key: 'mail', name: 'Mail')],
);
final _docs = [
  for (final (id, status) in [
    'failed',
    'review',
    'processing',
    'approved',
    'approved',
    'approved',
  ].indexed)
    DesktopDoc.fromJson({
      'id': id + 1,
      'status': status,
      'name': '$id.xml',
      'fields': {
        'supplier': 'Long supplier name ' * 8,
        'total': '12345678.90',
        'currency': 'EUR',
        'date': '2026-03-01',
      },
    }),
];

Future<List<Object>> _show(
  WidgetTester tester, {
  required double width,
  DashboardData data = _data,
  List<DesktopDoc>? docs,
  DeskAppearanceSettings appearance = DeskAppearanceSettings.jade,
  bool dark = false,
}) async {
  final events = <Object>[];
  await tester.binding.setSurfaceSize(Size(width, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: deskTheme(appearance: appearance, dark: dark),
      home: Scaffold(
        body: SingleChildScrollView(
          child: DesktopDashboardPanel(
            api: _Api(data),
            refreshKey: 'test',
            month: '2026-03',
            docs: docs ?? _docs,
            onOpenDocumentReview: (id) async {
              events.add(id);
            },
            onMonthChanged: events.add,
            onOpenQueue: events.add,
            onOpenEntity: events.add,
            onOpenSource: events.add,
            onOpenInbox: () => events.add('inbox'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return events;
}

Finder _key(String name) => find.byKey(Key('dashboard-$name'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadTranslations();
  });
  setUp(() {
    appLocale.value = english;
  });
  tearDown(() {
    appLocale.value = chinese;
  });

  testWidgets('review uses all visible documents and opens only pending rows', (
    tester,
  ) async {
    final events = await _show(tester, width: 1180);
    expect(find.text('50.0%'), findsOneWidget);
    expect(_key('doc-3'), findsNothing);
    expect(_key('doc-4'), findsNothing);
    await tester.tap(_key('tab-check'));
    await tester.pumpAndSettle();
    expect(_key('doc-2'), findsNothing);
    for (final action in [
      'doc-1',
      'kind-failed',
      'open-inbox',
      'entity-0',
      'open-source-mail',
    ]) {
      await tester.tap(_key(action));
      await tester.pumpAndSettle();
    }
    expect(events, [1, 'failed', 'inbox', '4', 'mail']);
  });

  testWidgets('currency selection keeps comparisons and gaps separate', (
    tester,
  ) async {
    final events = await _show(tester, width: 720);
    expect(find.text('¥ 10.20'), findsNWidgets(2));
    await tester.tap(_key('currency'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USD'));
    await tester.pumpAndSettle();
    expect(find.text('USD -3.00'), findsOneWidget);
    expect(find.text('No comparable total last month'), findsOneWidget);
    expect(
      tester.widget<Tooltip>(_key('point-2026-02')).message,
      contains('—'),
    );
    await tester.binding.setSurfaceSize(const Size(960, 1600));
    await tester.pumpAndSettle();
    expect(_key('total-USD'), findsOneWidget);
    await tester.tap(_key('month-picker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2020-01'));
    await tester.pumpAndSettle();
    expect(events, ['2020-01']);
  });

  testWidgets('compact dark mode avoids a ratio without matching documents', (
    tester,
  ) async {
    appLocale.value = chinese;
    await _show(
      tester,
      width: 720,
      docs: [],
      dark: true,
      appearance: DeskAppearanceSettings.jade.copyWith(compact: true),
    );
    expect(_key('completion'), findsNothing);
    expect(
      find.text(tr('Open the inbox to see pending invoices.')),
      findsOneWidget,
    );
  });

  testWidgets('empty overview has no invented money or percentage', (
    tester,
  ) async {
    await _show(
      tester,
      width: 720,
      data: const DashboardData(month: '2026-03'),
      docs: [],
    );
    expect(_key('completion'), findsNothing);
    expect(_key('month-empty'), findsOneWidget);
    expect(find.text('Import invoices to start your review.'), findsOneWidget);
  });

  testWidgets('unknown currency buckets cannot produce a trend or comparison', (
    tester,
  ) async {
    const unknown = DashboardTotal(currency: '', total: 1500, count: 1);
    await _show(
      tester,
      width: 960,
      docs: [],
      data: const DashboardData(
        month: '2026-03',
        approvedCount: 1,
        totals: [unknown],
        previousTotals: [unknown],
        trend: [
          DashboardTrendMonth(month: '2026-03', totals: [unknown]),
        ],
      ),
    );
    expect(find.text('Unknown currency'), findsOneWidget);
    expect(_key('trend'), findsNothing);
    expect(find.text('Unchanged from last month'), findsNothing);
    expect(_key('completion'), findsNothing);
  });

  testWidgets('classic dashboard preserves its existing controls', (
    tester,
  ) async {
    await _show(
      tester,
      width: 1180,
      appearance: const DeskAppearanceSettings(),
    );
    expect(_key('bar-2026-03'), findsOneWidget);
    expect(_key('doc-1'), findsNothing);
    expect(_key('kind-missing'), findsOneWidget);
  });
}
