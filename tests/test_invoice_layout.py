import io
import unittest

from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.cidfonts import UnicodeCIDFont
from reportlab.pdfgen import canvas

from invoice_layout import invoice_transcript
from processing import read_document


def make_invoice(tax, extra_values=()):
    buffer = io.BytesIO()
    pdf = canvas.Canvas(buffer, pagesize=(600, 400))
    pdfmetrics.registerFont(UnicodeCIDFont("STSong-Light"))
    pdf.setFont("STSong-Light", 10)
    # The form is one drawing pass and the filled-in values are another.
    labels = [
        (220, 370, "电子发票"), (370, 350, "发票号码："), (370, 330, "开票日期："),
        (12, 290, "购"), (30, 290, "名称："), (302, 290, "销"), (320, 290, "名称："),
        (30, 255, "纳税人识别号："), (320, 255, "纳税人识别号："),
        (45, 225, "项目名称"), (140, 225, "规格型号"),
        (210, 225, "单位"), (265, 225, "数量"), (320, 225, "单价"),
        (397, 225, "金额"), (462, 225, "税率"), (530, 225, "税额"),
        (45, 130, "合计"), (45, 110, "价税合计（大写）"), (380, 110, "（小写）"),
        (40, 55, "备注"), (40, 20, "开票人："),
    ]
    values = [
        (430, 350, "20000000000000000001"), (430, 330, "2026年09月03日"),
        (68, 290, "示例购买方"), (358, 290, "示例技术"), (358, 278, "工作室"),
        (115, 255, "TESTBUYER123456789"), (410, 255, "TESTSELLER12345678"),
        (15, 207, "技术咨询"), (15, 194, "服务"), (145, 207, "规格甲"),
        (215, 207, "项"), (272, 207, "2"), (320, 207, "48.0000"),
        (397, 207, "96.00"), (460, 207, "6%"), (530, 207, "5.76"),
        (345, 130, "￥100.00"), (520, 130, tax), (435, 110, "￥106.00"),
        (182, 110, "壹佰零陆元整"), (100, 55, "仅供测试"), (95, 20, "测试员"),
    ]
    for x, y, text in [*labels, *values, *extra_values]:
        pdf.drawString(x, y, text)
    pdf.save()
    return buffer.getvalue()


class InvoiceLayoutTest(unittest.TestCase):
    def test_printed_transcript_keeps_parties_and_each_line_together(self):
        second = [(15, 174, "办公用品"), (397, 174, "4.00"), (462, 174, "6%"), (530, 174, "0.24")]
        source = invoice_transcript(make_invoice("￥6.00", second))
        self.assertEqual(source["buyer"], {"name": "示例购买方", "tax_id": "TESTBUYER123456789"})
        self.assertEqual(source["seller"], {"name": "示例技术工作室", "tax_id": "TESTSELLER12345678"})
        self.assertEqual(source["items"], [
            dict(item="技术咨询服务", spec="规格甲", unit="项", quantity="2", price="48.0000",
                 net="96.00", rate="6%", tax="5.76"),
            dict(item="办公用品", net="4.00", rate="6%", tax="0.24"),
        ])
        for key, value in dict(total="¥106.00", net="¥100.00", tax="¥6.00", uppercase="壹佰零陆元整",
                               notes="仅供测试", issuer="测试员").items():
            self.assertEqual(source[key], value)

    def test_detached_values_and_wrapped_cells(self):
        raw, source, pages, fields = read_document(make_invoice("￥6.00"), "application/pdf", lambda _: None)
        self.assertIn("示例购买方", raw)
        self.assertEqual((source, pages), ("PDF 文本", 1))
        self.assertEqual(fields, dict(supplier="示例技术工作室", date="2026-09-03",
                                      number="20000000000000000001", item="技术咨询服务",
                                      category="技术服务", total="106.00", tax="6.00", currency="CNY",
                                      document_type="invoice", subtotal="100.00", buyer="示例购买方",
                                      buyer_tax_id="TESTBUYER123456789", supplier_tax_id="TESTSELLER12345678"))

    def test_ambiguous_tax_stays_blank(self):
        for tax in ("***", "￥8.00"):
            with self.subTest(tax=tax):
                fields = read_document(make_invoice(tax), "application/pdf", lambda _: None)[3]
                self.assertEqual(fields["total"], "106.00")
                self.assertEqual(fields["tax"], "")
