import 'package:billdesk_mobile/bill.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('missing or exempt tax does not take the next total', () {
    final missing = extractFields('税额：\n价税合计（小写）：113.00');
    expect(missing['tax'], '');
    expect(missing['total'], '113.00');

    final exempt = extractFields('税额：免税\n价税合计（小写）：100.00');
    expect(exempt['tax'], '');
    expect(exempt['total'], '100.00');

    final unseparated = extractFields('税额：\n价税合计（小写）￥100.00');
    expect(unseparated['tax'], '');
    expect(unseparated['total'], '100.00');

    final bare = extractFields('税额\n价税合计（小写）￥100.00');
    expect(bare['tax'], '');
    expect(bare['total'], '100.00');

    final exemptBare = extractFields('税额：免税\n价税合计（小写）￥100.00');
    expect(exemptBare['tax'], '');
    expect(exemptBare['total'], '100.00');
  });

  test('missing total does not take invoice number or date', () {
    final numbered = extractFields('价税合计：\n发票号码：12345678');
    expect(numbered['total'], '');
    expect(numbered['number'], '12345678');

    final dated = extractFields('税额：\n开票日期：2026-10-13');
    expect(dated['tax'], '');
    expect(dated['date'], '2026-10-13');

    final numberedBare = extractFields('价税合计\n发票号码 12345678');
    expect(numberedBare['total'], '');
    expect(numberedBare['number'], '12345678');

    final datedTotal = extractFields('价税合计\n开票日期 2026-10-13');
    expect(datedTotal['total'], '');
    expect(datedTotal['date'], '2026-10-13');

    final datedSameLine = extractFields('价税合计 开票日期 2026-10-13');
    expect(datedSameLine['total'], '');
    expect(datedSameLine['date'], '2026-10-13');

    final numberedSameLine = extractFields('价税合计 发票号码 12345678');
    expect(numberedSameLine['total'], '');
    expect(numberedSameLine['number'], '12345678');
  });

  test('missing amount stays blank', () {
    expect(extractFields('税额：')['tax'], '');
    expect(extractFields('税额：\n')['tax'], '');
    expect(extractFields('价税合计：')['total'], '');
    expect(extractFields('税额：\n金额：100.00')['tax'], '');
    expect(extractFields('税额')['tax'], '');
    expect(extractFields('价税合计')['total'], '');
    expect(extractFields('税额\n金额\n100.00')['tax'], '');
    expect(extractFields('税额 金额 100.00')['tax'], '');
  });

  test('explicit zero and multiline amount stay with their label', () {
    final zero = extractFields('税额：0.00\n价税合计（小写）：100.00');
    expect(zero['tax'], '0.00');
    expect(zero['total'], '100.00');

    final split = extractFields('税额：\n13.00\n价税合计（小写）：113.00');
    expect(split['tax'], '13.00');
    expect(split['total'], '113.00');

    final written = extractFields(
      '价税合计（大写）：壹仟元\n（小写）\n￥1,280.00\n税额：73.00',
    );
    expect(written['total'], '1280.00');
    expect(written['tax'], '73.00');

    final zeroBare = extractFields('税额 0.00\n价税合计（小写）￥100.00');
    expect(zeroBare['tax'], '0.00');
    expect(zeroBare['total'], '100.00');

    final splitBare = extractFields('税额\n13.00\n价税合计（小写）￥113.00');
    expect(splitBare['tax'], '13.00');
    expect(splitBare['total'], '113.00');

    expect(extractFields('含税总额：¥108.00')['total'], '108.00');
    expect(extractFields('含税总额 ¥108.00')['total'], '108.00');
    expect(extractFields('含税总额\n108.00')['total'], '108.00');
  });
}
