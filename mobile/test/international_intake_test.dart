import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/desk_style.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('camera transcript keeps the buyer and seller tax IDs separate', () {
    final fields = extractFields('电子发票\n购买纳税识别号：91310000987654321B\n'
        '销售方纳税人识别号：91330100111122223C');
    expect(fields['buyer_tax_id'], '91310000987654321B');
    expect(fields['supplier_tax_id'], '91330100111122223C');
  });

  const english = '''
Invoice
Supplier: Acme Ltd
Invoice number: INV-1001
Invoice date: 1 December 2026
Bill to: Qingzhang Co
Description: Consulting
Subtotal: USD 100.00
Tax: USD 10.00
Total: USD 110.00
Amount paid: USD 40.00
Balance due: USD 70.00
''';

  test('parses an English invoice without using paid or balance as the total', () {
    final fields = extractFields(english);
    expect(fields['supplier'], 'Acme Ltd');
    expect(fields['buyer'], 'Qingzhang Co');
    expect(fields['number'], 'INV-1001');
    expect(fields['date'], '2026-12-01');
    expect(fields['currency'], 'USD');
    expect(fields['document_type'], 'invoice');
    expect(fields['subtotal'], '100.00');
    expect(fields['tax'], '10.00');
    expect(fields['total'], '110.00');
    expect(fields['paid'], '40.00');
    expect(fields['balance'], '70.00');
  });

  test('keeps old Chinese bills in CNY and blanks unknown currency', () {
    final chinese = extractFields(
      '供应商：青屿办公用品有限公司\n开票日期：2026年12月1日\n价税合计（小写）：¥100.00',
    );
    expect(chinese['currency'], 'CNY');
    expect(currencyCodeOf({'supplier': '旧账单', 'total': '12.00'}), 'CNY');
    expect(canonicalCurrency('FOO'), '');
    expect(canonicalCurrency(r'$'), '');
    expect(currencyCodeOf({'currency': 'FOO', 'total': '12.00'}), '');
    expect(
      formatOriginalAmount('CNY', 128000),
      '¥ 1,280.00',
    );
    expect(formatOriginalAmount('USD', 11000), 'USD 110.00');
    expect(formatOriginalAmount('', 11000), '110.00');
  });

  test('requires review for an ambiguous date or a bare dollar sign', () {
    final dated = extractFields('Supplier: Acme Ltd\nDate: 01/02/2026\nTotal: USD 10.00');
    expect(dated['date'], '');
    expect(
      reviewProblem({...dated, 'category': '其他'}, raw: 'Date: 01/02/2026\nTotal: USD 10.00'),
      contains('日期有歧义'),
    );
    expect(
      reviewProblem(
        {...dated, 'date': '2026-02-01', 'category': '其他'},
        raw: 'Date: 01/02/2026\nTotal: USD 10.00',
      ),
      isNull,
    );

    final dollar = extractFields('Supplier: Acme Ltd\nInvoice date: 13/02/2026\nTotal: \$80.00');
    expect(dollar['currency'], '');
    expect(dollar['date'], '2026-02-13');
    expect(dollar['total'], '80.00');
    expect(
      reviewProblem({...dollar, 'category': '其他'}, raw: 'Total: \$80.00'),
      contains('币种'),
    );
    expect(
      reviewProblem(
        {...dollar, 'currency': 'USD', 'category': '其他'},
        raw: 'Total: \$80.00',
      ),
      isNull,
    );
  });

  test('blocks quotes, pro formas, and credit notes from ordinary approval', () {
    for (final sample in [
      'Quotation\nSupplier: Acme Ltd\nInvoice date: 1 December 2026\nTotal: USD 50.00',
      'Pro forma invoice\nSupplier: Acme Ltd\nInvoice date: 1 December 2026\nTotal: USD 50.00',
      'Credit note\nSupplier: Acme Ltd\nInvoice date: 1 December 2026\nTotal: USD 50.00',
    ]) {
      final fields = extractFields(sample);
      expect(fields['total'], '50.00');
      expect(documentProblem(sample), isNotNull);
      expect(
        reviewProblem({...fields, 'category': '其他'}, raw: sample),
        isNotNull,
      );
      expect(
        approvalIssues({...fields, 'category': '其他'}, raw: sample),
        isNotEmpty,
      );
    }
  });

  test('pairing keeps new fields when an older edit omits them', () {
    final stored = {
      'supplier': 'Acme Ltd',
      'date': '2026-12-01',
      'number': 'INV-1001',
      'item': 'Consulting',
      'category': '技术服务',
      'total': '110.00',
      'tax': '10.00',
      'currency': 'USD',
      'paid': '40.00',
      'balance': '70.00',
      'subtotal': '100.00',
      'buyer': 'Qingzhang Co',
      'document_type': 'invoice',
    };
    final merged = mergeBillFields(stored, {
      'supplier': 'Acme Ltd Edited',
      'total': '110.00',
    });
    expect(merged['supplier'], 'Acme Ltd Edited');
    expect(merged['currency'], 'USD');
    expect(merged['paid'], '40.00');
    expect(merged['balance'], '70.00');
    expect(merged['subtotal'], '100.00');
    expect(merged['buyer'], 'Qingzhang Co');
    expect(merged['document_type'], 'invoice');

    final legacy = mergeBillFields(
      {'supplier': '青屿', 'total': '10.00'},
      {'supplier': '青屿办公'},
      raw: '发票\n价税合计：¥10.00',
    );
    expect(legacy['currency'], 'CNY');
    expect(
      mergeBillFields({}, {'currency': 'not-a-currency', 'total': '3.00'})['currency'],
      '',
    );
  });

  test('groups local totals by currency and leaves unknown amounts separate', () {
    final groups = totalsByCurrency([
      {'total': '10.00'},
      {'currency': 'USD', 'total': '2.00'},
      {'currency': 'USD', 'total': '3.50'},
      {'currency': 'FOO', 'total': '8.00'},
      {'currency': 'EUR', 'total': '1.00'},
    ]);
    expect(groups.map((group) => group.code).toList(), ['CNY', 'EUR', 'USD', '']);
    expect(groups[0].amountCents, 1000);
    expect(groups[1].amountCents, 100);
    expect(groups[2].amountCents, 550);
    expect(groups[3].amountCents, 800);
  });
}
