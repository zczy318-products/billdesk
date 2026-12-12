import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/client_ledger.dart';
import 'package:billdesk_mobile/desktop/desktop_api.dart';
import 'package:billdesk_mobile/desktop/desktop_models.dart';
import 'package:billdesk_mobile/desktop/desktop_review_dialog.dart';
import 'package:billdesk_mobile/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _cloud = '\u4e91\u670d\u52a1\u8d39';
const _extra = {
  'supplier_tax_id': 'S001',
  'buyer': 'Acme',
  'buyer_tax_id': 'B002',
  'subtotal': '100.00',
  'paid': '20.00',
  'balance': '93.00',
};

class _Api extends Fake implements DesktopApiClient {
  Map<String, String>? saved;
  Map<String, String>? preview;
  bool? approved;
  List<String>? blanks;

  @override
  Future<List<LedgerClient>> listClients({bool all = false}) async => const [
    LedgerClient(id: 1, name: 'Acme', taxId: 'B002'),
  ];

  @override
  Future<List<String>> previewIssues(
    int id,
    Map<String, String> fields, {
    bool confirmClient = false,
  }) async {
    preview = Map.of(fields);
    return [];
  }

  @override
  Future<void> reviewDoc({
    required int id,
    required int revision,
    required Map<String, String> fields,
    required bool approve,
    bool categoryManual = false,
    bool confirmClient = false,
    bool rememberRule = false,
    String ruleKeyword = '',
  }) async {
    saved = fields;
    approved = approve;
  }

  @override
  Future<AiFillResult> aiFill(int id, List<String> blank) async {
    blanks = blank;
    return const AiFillResult(fields: _extra);
  }

  @override
  Future<List<OdooVendorBillResult>> odooVendorBillStatus(
    List<int> docIds,
  ) async => [];

  @override
  Future<List<Map<String, dynamic>>> documentLinks(int id) async => [
    {
      'id': 2,
      'name': 'other.xml',
      'state': 'candidate',
      'actions': [],
      'reasons': ['supplier_tax_id'],
      'fields': {'document_type': 'receipt', ..._extra},
    },
  ];
}

Finder _field(String key) => find.byKey(Key('review-field-$key'));
const _draft = Key('review-save-draft-button');
const _approve = Key('review-approve-button');

Future<_Api> _mount(
  WidgetTester tester, [
  Map<String, String> fields = const {},
  String status = 'review',
]) async {
  tester.view.physicalSize = const Size(1440, 1050);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = _Api();
  final doc = DesktopDoc.fromJson({
    'id': 1,
    'status': status,
    'name': 'invoice.xml',
    'kind': 'application/xml',
    'raw': '<Invoice/>',
    'fields': {
      'supplier': 'Vendor',
      'date': '2026-12-01',
      'total': '113.00',
      'currency': 'USD',
      'category': categories.first,
      'client_id': '1',
      'document_type': 'invoice',
      for (final key in _extra.keys) key: '',
      ...fields,
    },
  });
  await tester.pumpWidget(
    MaterialApp(
      home: DesktopReviewDialog(
        api: api,
        initialDoc: doc,
        aiStatus: const AiStatus(enabled: true),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

void main() {
  setUp(() => appLocale.value = english);
  tearDown(() => appLocale.value = chinese);

  testWidgets('shared service values match the review picker across locales', (
    tester,
  ) async {
    await _mount(tester);
    final field = find.byKey(const Key('review-invoice-kind'));
    final picker = tester.widget<DropdownButton<String>>(
      find.descendant(
        of: field,
        matching: find.byWidgetPredicate((w) => w is DropdownButton<String>),
      ),
    );
    expect(picker.items!.map((i) => i.value), ['', ...invoiceKindValues]);
    expect(
      invoiceKindValues.map(invoiceKindLabel),
      contains('Special VAT invoice'),
    );
    expect(categoryLabel(_cloud), 'Cloud services');
    appLocale.value = chinese;
    expect(invoiceKindValues.map(invoiceKindLabel), invoiceKindValues);
    expect(categoryLabel(_cloud), _cloud);
    expect(tr('Supplier tax ID'), isNot('Supplier tax ID'));
    expect(tr('Buyer tax ID'), isNot('Buyer tax ID'));
  });

  testWidgets(
    'cloud category survives a draft without changing its service value',
    (tester) async {
      final api = await _mount(tester, {'category': _cloud});
      await tester.tap(find.byKey(_draft));
      await tester.pumpAndSettle();
      expect(api.saved?['category'], _cloud);
    },
  );

  testWidgets(
    'review sends corrected identities, type and amounts to checks and approval',
    (tester) async {
      final api = await _mount(tester, {
        'category': _cloud,
        'supplier_tax_id': 'X',
        'buyer_tax_id': 'X',
      });
      await tester.tap(_field('document_type'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Receipt').last);
      await tester.pumpAndSettle();
      for (final entry in _extra.entries) {
        await tester.ensureVisible(_field(entry.key));
        await tester.enterText(_field(entry.key), entry.value);
        await tester.pump();
      }
      await tester.tap(find.byKey(_approve));
      await tester.pumpAndSettle();
      expect(api.approved, isTrue);
      expect(api.saved, api.preview);
      for (final entry in {
        ..._extra,
        'category': _cloud,
        'document_type': 'receipt',
        'direction': 'purchase',
      }.entries) {
        expect(api.saved?[entry.key], entry.value, reason: entry.key);
      }
    },
  );

  testWidgets('approved documents keep the extra fields read-only', (
    tester,
  ) async {
    await _mount(tester, _extra, 'approved');
    for (final entry in _extra.entries) {
      final field = tester.widget<TextField>(_field(entry.key));
      expect(field.readOnly, isTrue);
      expect(field.controller!.text, entry.value);
    }
    expect(
      tester.widget<DropdownButton<String>>(_field('document_type')).onChanged,
      isNull,
    );
    expect(find.byKey(_draft), findsNothing);
  });

  testWidgets('invalid optional amounts block approval only', (tester) async {
    final api = await _mount(tester, {
      'subtotal': '-1',
      'paid': '0.001',
      'balance': 'bad',
    });
    await tester.tap(find.byKey(_approve));
    await tester.pumpAndSettle();
    expect(api.preview, isNull);
    expect(
      find.text('Enter a nonnegative amount with up to two decimal places'),
      findsNWidgets(3),
    );
    await tester.tap(find.byKey(_draft));
    await tester.pumpAndSettle();
    expect(api.saved?['paid'], '0.001');
  });

  testWidgets('AI requests and applies blank party fields and subtotal only', (
    tester,
  ) async {
    final api = await _mount(tester, {'buyer': 'Original'});
    await tester.tap(find.byKey(const Key('review-ai-fill')));
    await tester.pumpAndSettle();
    expect(
      api.blanks,
      containsAll(['supplier_tax_id', 'buyer_tax_id', 'subtotal']),
    );
    expect(api.blanks, isNot(contains('buyer')));
    await tester.tap(find.byKey(_draft));
    await tester.pumpAndSettle();
    expect(api.saved?['buyer'], 'Original');
    expect(api.saved?['subtotal'], '100.00');
    expect(api.saved?['buyer_tax_id'], 'B002');
    expect(api.saved?['paid'], isEmpty);
  });

  for (final kind in ['advance', 'personal_advance']) {
    testWidgets('$kind allows a draft but not approval without a payer', (
      tester,
    ) async {
      final api = await _mount(tester, {'expense_kind': kind});
      await tester.tap(find.byKey(_approve));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter the name of the person who paid.'),
        findsOneWidget,
      );
      expect(api.saved, isNull);
      await tester.tap(find.byKey(_draft));
      await tester.pumpAndSettle();
      expect(api.approved, isFalse);
      expect(api.saved?['expense_kind'], kind);
      expect(api.saved?['advanced_by'], isEmpty);
    });
  }

  testWidgets('comparison includes both tax IDs and all retained amounts', (
    tester,
  ) async {
    await _mount(tester);
    await tester.tap(find.text('Receipt links and duplicate comparison'));
    await tester.pumpAndSettle();
    for (final value in ['Receipt', ..._extra.values]) {
      expect(
        find.descendant(of: find.byType(Table), matching: find.text(value)),
        findsOneWidget,
        reason: value,
      );
    }
  });
}
