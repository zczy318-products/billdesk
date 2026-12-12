import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_monthly_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _openDialog(
  WidgetTester tester,
  Future<MonthlyExportMonths> Function() load,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showMonthlyExportDialog(context, loadMonths: load),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

void main() {
  test('months parse strictly and sort newest first', () {
    final months = MonthlyExportMonths.fromJson({
      'invoice_date': ['2026-10', '2026-12', '2026-10', '2026-13', 7, null],
      'approved': '2026-11',
    });
    expect(months.invoiceDate, ['2026-12', '2026-10']);
    expect(months.approved, isEmpty);
    expect(months.forBasis('approved'), isEmpty);
    expect(months.forBasis('anything'), ['2026-12', '2026-10']);
    expect(MonthlyExportMonths.fromJson('oops').invoiceDate, isEmpty);
    expect(monthlyMonthLabel('2026-03'), '2026 年 3 月');
  });

  test('monthly path keeps dimension filters and the file name the basis', () {
    final uri = Uri.parse(
      monthlyExportPath(
        const DocFilter(clientId: '4', tag: '项目 A&B'),
        '2026-11',
        'approved',
      ),
    );
    expect(uri.path, '/api/export/monthly');
    expect(uri.queryParameters, {
      'client_id': '4',
      'tag': '项目 A&B',
      'month': '2026-11',
      'basis': 'approved',
    });
    expect(
      Uri.parse(
        monthlyExportPath(const DocFilter(), '2026-11', 'x'),
      ).queryParameters['basis'],
      'invoice_date',
    );
    expect(
      monthlyExportFilename('2026-11', 'invoice_date'),
      'billdesk-monthly-2026-11.xlsx',
    );
    expect(
      monthlyExportFilename('2026-11', 'approved'),
      'billdesk-monthly-2026-11-approved.xlsx',
    );
  });

  testWidgets('dialog defaults to the latest month and follows the basis', (
    tester,
  ) async {
    MonthlyExportChoice? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showMonthlyExportDialog(
                  context,
                  loadMonths: () async => MonthlyExportMonths.fromJson({
                    'invoice_date': ['2026-10', '2026-11'],
                    'approved': ['2027-01'],
                  }),
                  filtered: true,
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('导出月度汇总'), findsOneWidget);
    expect(find.text('2026 年 11 月'), findsOneWidget);
    expect(find.textContaining('符合当前筛选条件'), findsOneWidget);

    await tester.tap(find.byKey(const Key('monthly-export-month')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026 年 10 月').last);
    await tester.pumpAndSettle();
    expect(find.text('2026 年 10 月'), findsOneWidget);

    await tester.tap(find.byKey(const Key('basis-approved')));
    await tester.pumpAndSettle();
    expect(find.text('2027 年 1 月'), findsOneWidget);
    expect(find.text('2026 年 10 月'), findsNothing);

    await tester.tap(find.byKey(const Key('basis-invoice_date')));
    await tester.pumpAndSettle();
    expect(find.text('2026 年 11 月'), findsOneWidget);

    await tester.tap(find.byKey(const Key('basis-approved')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('monthly-export-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('导出月度汇总'), findsNothing);
    expect(picked?.month, '2027-01');
    expect(picked?.basis, 'approved');
  });

  testWidgets('empty basis and load errors keep export disabled', (
    tester,
  ) async {
    await _openDialog(
      tester,
      () async => MonthlyExportMonths.fromJson({
        'invoice_date': ['2026-11'],
        'approved': <String>[],
      }),
    );
    final confirm = find.byKey(const Key('monthly-export-confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('basis-approved')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('monthly-export-empty')), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await _openDialog(
      tester,
      () async => throw const DesktopApiException(500, '读取失败'),
    );
    expect(find.byKey(const Key('monthly-export-error')), findsOneWidget);
    expect(find.text('读取失败'), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
  });
}
