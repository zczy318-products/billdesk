import unittest

from processing import extract


class AmountBoundaryTest(unittest.TestCase):
    def test_missing_or_exempt_tax_does_not_take_the_next_total(self):
        missing = extract("税额：\n价税合计（小写）：113.00")
        self.assertEqual(missing["tax"], "")
        self.assertEqual(missing["total"], "113.00")
        exempt = extract("税额：免税\n价税合计（小写）：100.00")
        self.assertEqual(exempt["tax"], "")
        self.assertEqual(exempt["total"], "100.00")

    def test_missing_total_does_not_take_invoice_number_or_date(self):
        numbered = extract("价税合计：\n发票号码：12345678")
        self.assertEqual(numbered["total"], "")
        self.assertEqual(numbered["number"], "12345678")
        dated = extract("税额：\n开票日期：2026-10-13")
        self.assertEqual(dated["tax"], "")
        self.assertEqual(dated["date"], "2026-10-13")

    def test_missing_amount_stays_blank(self):
        self.assertEqual(extract("税额：")["tax"], "")
        self.assertEqual(extract("税额：\n")["tax"], "")
        self.assertEqual(extract("价税合计：")["total"], "")
        self.assertEqual(extract("税额：\n金额：100.00")["tax"], "")

    def test_explicit_zero_and_multiline_amount_stay_with_their_label(self):
        zero = extract("税额：0.00\n价税合计（小写）：100.00")
        self.assertEqual(zero["tax"], "0.00")
        self.assertEqual(zero["total"], "100.00")
        split = extract("税额：\n13.00\n价税合计（小写）：113.00")
        self.assertEqual(split["tax"], "13.00")
        self.assertEqual(split["total"], "113.00")
        written = extract("价税合计（大写）：壹仟元\n（小写）\n￥1,280.00\n税额：73.00")
        self.assertEqual(written["total"], "1280.00")
        self.assertEqual(written["tax"], "73.00")
        same_line = extract("价税合计（大写）：壹佰元整（小写）：¥113.00\n税额：13.00")
        self.assertEqual(same_line["total"], "113.00")
        self.assertEqual(same_line["tax"], "13.00")

    def test_line_labels_without_colon_do_not_leak(self):
        missing = extract("税额\n价税合计（小写）￥100.00")
        self.assertEqual(missing["tax"], "")
        self.assertEqual(missing["total"], "100.00")
        numbered = extract("价税合计：\n发票号码 12345678")
        self.assertEqual(numbered["total"], "")
        self.assertEqual(numbered["number"], "12345678")
        dated = extract("税额：\n开票日期 2026-10-13")
        self.assertEqual(dated["tax"], "")
        self.assertEqual(dated["date"], "2026-10-13")
        split = extract("税额\n13.00\n价税合计（小写）￥113.00")
        self.assertEqual(split["tax"], "13.00")
        self.assertEqual(split["total"], "113.00")


if __name__ == "__main__":
    unittest.main()
