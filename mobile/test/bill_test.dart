import 'package:billdesk_mobile/bill.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'extracts amounts with full-width delimiters and separate label lines',
    () {
      final f = extractFields(
        '供应商：青屿办公用品有限公司\n日期：2026年12月1日\n商品名称：打印纸\n价税合计（大写）：壹仟元\n（小写）\n￥1,280.00\n税额：73.00',
      );
      expect(f['supplier'], '青屿办公用品有限公司');
      expect(f['total'], '1280.00');
      expect(f['date'], '2026-12-01');
      expect(reviewProblem(f), isNull);
      expect(reviewProblem({...f, 'tax': '1500'}), isNotNull);
    },
  );
  test(
    'leaves unknown totals empty and validates calendar dates and cents',
    () {
      expect(extractFields('商品名称：钢笔\n单价：125.00')['total'], '');
      expect(billDate('2026-02-30'), isNull);
      expect(extractFields('日期：2026-1201')['date'], '2026-12-01');
      expect(extractFields('日期：2026-1331')['date'], '');
      expect(cents('1.234'), isNull);
      expect(cents('not money'), isNull);
      expect(documentProblem('Grand total: USD 128.00'), isNull);
      expect(extractFields('Grand total: USD 128.00')['currency'], 'USD');
      expect(extractFields('Grand total: USD 128.00')['total'], '128.00');
      expect(documentProblem('发票号码：12345\n发票号码：67890'), isNotNull);
      expect(documentProblem('含税总额：¥108.00'), isNull);
      expect(money(cents('0.01')! + cents('2.10')!), '2.11');
    },
  );
  test('keeps the seller and leaves ambiguous invoice values blank', () {
    const invoice = '''
电子发票（普通发票）
发票号码：24317000000987654321
开票日期：2026年03月18日
购买方信息
名称：青屿科技有限公司
纳税人识别号：91310000MA0BUYER01
销售方信息
名称：沪东文具商行
纳税人识别号：91310000MA0SELLER1
商品名称：打印纸
金额：100.00
税额：13.00
价税合计（大写）：壹佰壹拾叁圆整
（小写）：¥113.00
''';
    final fields = extractFields(invoice);
    expect(fields['supplier'], '沪东文具商行');
    expect(fields['number'], '24317000000987654321');
    expect(fields['date'], '2026-03-18');
    expect(fields['item'], '打印纸');
    expect(fields['total'], '113.00');
    expect(fields['tax'], '13.00');
    expect(fields['category'], '办公采购');
    expect(suggestCategory('打印纸'), ('办公采购', '依据「打印纸」建议为办公采购'));
    expect(extractFields('$invoice\n发票号码：11112222333344445555')['number'], '');
    expect(extractFields('价税合计（小写）：¥10.00\n价税合计（小写）：¥12.00')['total'], '');
    expect(extractFields('商品名称：办公运费')['category'], '');
    expect(suggestCategory('办公运费').$2, contains('多个'));
    expect(extractFields('购买方名称：上海销售公司')['supplier'], '');
    final issues = approvalIssues({
      'supplier': '',
      'date': '',
      'number': '',
      'item': '',
      'category': '',
      'total': '',
      'tax': '2',
    }, duplicate: true);
    expect(issues, contains('缺少供应商'));
    expect(issues, contains('请选择类别'));
    expect(issues, contains('同一供应商已有此编号的已复核单据'));
  });
}
