"""OFD e-invoice intake on synthetic archives built in memory.

The fixtures follow the GB/T 33190 layout (OFD.xml -> Document.xml -> pages,
CustomTags, Attachments). They are not copies of any vendor's real output.
"""
import csv
import io
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path
from unittest.mock import patch
from xml.sax.saxutils import escape

from fastapi.testclient import TestClient

import app as service
from ofd_reader import MAX_MEMBERS, OfdError, read_ofd
from processing import read_document, review_issues, sniff_document
from test_classification_api import A, SELLER, einvoice
from test_pre_erp import Immediate
from test_workspace_login import initialize_admin

NS = "http://www.ofdspec.org/2016"
TAG_NS = "urn:example:einvoice:tags"
NUMBER = "26332000000123456789"


def _page_xml(objects, template_id=None):
    body = "".join(
        f'<ofd:TextObject ID="{oid}" Boundary="{x} {y} 90 6" Font="1" Size="3.5">'
        f'<ofd:TextCode X="0" Y="4">{escape(text)}</ofd:TextCode></ofd:TextObject>'
        for oid, x, y, text in objects
    )
    template = f'<ofd:Template TemplateID="{template_id}" ZOrder="Background"/>' if template_id else ""
    return (f'<?xml version="1.0" encoding="UTF-8"?><ofd:Page xmlns:ofd="{NS}">{template}'
            f'<ofd:Content><ofd:Layer ID="900">{body}</ofd:Layer></ofd:Content></ofd:Page>')


def _tag_xml(tags):
    """``tags`` maps a local name to an object id, a literal string, or a nested dict."""
    def render(name, value):
        if isinstance(value, dict):
            return f"<fp:{name}>" + "".join(render(k, v) for k, v in value.items()) + f"</fp:{name}>"
        if isinstance(value, int):
            return f'<fp:{name}><ofd:ObjectRef PageRef="1">{value}</ofd:ObjectRef></fp:{name}>'
        return f"<fp:{name}>{escape(value)}</fp:{name}>"
    inner = "".join(render(k, v) for k, v in tags.items())
    return f'<?xml version="1.0" encoding="UTF-8"?><fp:eInvoice xmlns:fp="{TAG_NS}" xmlns:ofd="{NS}">{inner}</fp:eInvoice>'


def ofd(pages, tags=None, attachment=None, template=None, extra=()):
    """Build an OFD archive. ``pages`` is a list of [(id, x, y, text), ...] per page."""
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("OFD.xml", (
            f'<?xml version="1.0" encoding="UTF-8"?><ofd:OFD xmlns:ofd="{NS}" Version="1.1" DocType="OFD">'
            '<ofd:DocBody><ofd:DocInfo><ofd:DocID>synthetic</ofd:DocID></ofd:DocInfo>'
            '<ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody></ofd:OFD>'))
        common = '<ofd:TemplatePage ID="50" BaseLoc="Tpls/Tpl_0/Content.xml"/>' if template else ""
        page_refs = "".join(
            f'<ofd:Page ID="{index + 1}" BaseLoc="Pages/Page_{index}/Content.xml"/>' for index in range(len(pages)))
        archive.writestr("Doc_0/Document.xml", (
            f'<?xml version="1.0" encoding="UTF-8"?><ofd:Document xmlns:ofd="{NS}">'
            f'<ofd:CommonData><ofd:MaxUnitID>999</ofd:MaxUnitID>{common}</ofd:CommonData>'
            f'<ofd:Pages>{page_refs}</ofd:Pages>'
            + ('<ofd:CustomTags>Tags/CustomTags.xml</ofd:CustomTags>' if tags else "")
            + ('<ofd:Attachments>Attachs/Attachments.xml</ofd:Attachments>' if attachment else "")
            + '</ofd:Document>'))
        for index, objects in enumerate(pages):
            archive.writestr(f"Doc_0/Pages/Page_{index}/Content.xml",
                             _page_xml(objects, "50" if template else None))
        if template:
            archive.writestr("Doc_0/Tpls/Tpl_0/Content.xml", _page_xml(template))
        if tags:
            archive.writestr("Doc_0/Tags/CustomTags.xml", (
                f'<?xml version="1.0" encoding="UTF-8"?><ofd:CustomTags xmlns:ofd="{NS}">'
                f'<ofd:CustomTag NameSpace="{TAG_NS}"><ofd:FileLoc>CustomTag.xml</ofd:FileLoc></ofd:CustomTag>'
                '</ofd:CustomTags>'))
            archive.writestr("Doc_0/Tags/CustomTag.xml", _tag_xml(tags))
        if attachment:
            archive.writestr("Doc_0/Attachs/Attachments.xml", (
                f'<?xml version="1.0" encoding="UTF-8"?><ofd:Attachments xmlns:ofd="{NS}">'
                '<ofd:Attachment ID="1" Name="invoice" Format="xml"><ofd:FileLoc>invoice.xml</ofd:FileLoc>'
                '</ofd:Attachment></ofd:Attachments>'))
            archive.writestr("Doc_0/Attachs/invoice.xml", attachment)
        for name, payload in extra:
            archive.writestr(name, payload)
    return buffer.getvalue()


def value_page(number=NUMBER, buyer=A, seller=SELLER, total="106.00", tax="6.00", subtotal="100.00",
               item="云服务器年度订阅", red=False):
    """Values only, no printed labels: fields can only come from the semantic tags."""
    rows = [(1, 10, 8, "红字发票" if red else "电子发票（普通发票）"), (3, 140, 16, number),
            (5, 140, 22, "2026年12月09日"), (7, 30, 40, buyer[0]), (9, 30, 46, buyer[1]),
            (11, 120, 40, seller[0]), (13, 120, 46, seller[1]), (15, 10, 70, item),
            (17, 120, 70, "¥" + subtotal), (19, 160, 70, "¥" + tax), (21, 140, 90, "¥" + total)]
    return rows


TAGS = {
    "InvoiceNo": 3, "IssueDate": 5,
    "Buyer": {"BuyerName": 7, "BuyerTaxID": 9},
    "Seller": {"SellerName": 11, "SellerTaxID": 13},
    "GoodsInfos": {"GoodsInfo": {"Item": 15}},
    "TaxExclusiveTotalAmount": 17, "TaxTotalAmount": 19, "TaxInclusiveTotalAmount": 21,
    "Note": "synthetic",
}


def tagged_ofd(**page):
    return ofd([value_page(**page)], tags=TAGS)


def labelled_template():
    return [(101, 10, 16, "发票号码："), (102, 10, 22, "开票日期："),
            (103, 10, 40, "购买方名称："), (104, 10, 46, "购买方纳税人识别号："),
            (105, 10, 56, "销售方名称："), (106, 10, 62, "销售方纳税人识别号："),
            (107, 10, 76, "项目名称："), (108, 10, 84, "合计金额："), (109, 10, 92, "税额："),
            (110, 10, 100, "价税合计（小写）：")]


def labelled_values():
    return [(1, 10, 6, "电子发票（普通发票）"), (2, 60, 16, NUMBER), (3, 60, 22, "2026年12月09日"),
            (4, 60, 40, A[0]), (5, 60, 46, A[1]), (6, 60, 56, SELLER[0]), (7, 60, 62, SELLER[1]),
            (8, 60, 76, "云服务器年度订阅"), (9, 60, 84, "¥100.00"), (10, 60, 92, "¥6.00"),
            (11, 60, 100, "¥106.00")]


def zip_with(entries, method=zipfile.ZIP_DEFLATED):
    buffer = io.BytesIO()
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", UserWarning)
        with zipfile.ZipFile(buffer, "w", method) as archive:
            for name, payload in entries:
                archive.writestr(zipfile.ZipInfo(name), payload, compress_type=method)
    return buffer.getvalue()


def read(data):
    return read_document(data, sniff_document(data), lambda _: None)


class OfdParsingTest(unittest.TestCase):
    def test_custom_tags_with_namespaces_map_to_fields(self):
        data = tagged_ofd()
        self.assertEqual(sniff_document(data), "application/ofd")
        text, source, pages, fields = read(data)
        self.assertEqual((source, pages), ("OFD 解析", 1))
        self.assertIn(NUMBER, text)
        self.assertEqual(fields["number"], NUMBER)
        self.assertEqual(fields["date"], "2026-12-09")
        self.assertEqual((fields["supplier"], fields["supplier_tax_id"]), SELLER)
        self.assertEqual((fields["buyer"], fields["buyer_tax_id"]), A)
        self.assertEqual((fields["subtotal"], fields["tax"], fields["total"]), ("100.00", "6.00", "106.00"))
        self.assertEqual(fields["item"], "云服务器年度订阅")
        self.assertEqual(fields["category"], "云服务费")
        self.assertEqual((fields["currency"], fields["document_type"]), ("CNY", "invoice"))
        self.assertEqual(review_issues(fields), [])

    def test_embedded_einvoice_xml_is_preferred(self):
        xml = einvoice(NUMBER)
        # The page shows a different total; the embedded XML is the authority.
        data = ofd([value_page(total="999.00")], tags=TAGS, attachment=xml)
        text, source, _pages, fields = read(data)
        self.assertEqual(source, "OFD 内嵌数电 XML")
        self.assertIn("999.00", text)
        self.assertEqual(fields["total"], "106.00")
        self.assertEqual(fields["number"], NUMBER)
        self.assertEqual((fields["supplier"], fields["buyer_tax_id"]), (SELLER[0], A[1]))

    def test_unlisted_attachment_under_attachs_is_found(self):
        data = ofd([value_page()], extra=[("Doc_0/Attachs/original.xml", einvoice(NUMBER))])
        self.assertEqual(read(data)[1], "OFD 内嵌数电 XML")

    def test_text_fallback_uses_template_labels_in_reading_order(self):
        data = ofd([labelled_values()], template=labelled_template())
        text, source, _pages, fields = read(data)
        self.assertEqual(source, "OFD 文本")
        self.assertIn("发票号码： " + NUMBER, text.splitlines())
        self.assertEqual(fields["number"], NUMBER)
        self.assertEqual(fields["date"], "2026-12-09")
        self.assertEqual(fields["supplier"], SELLER[0])
        self.assertEqual(fields["supplier_tax_id"], SELLER[1])
        self.assertEqual((fields["buyer"], fields["buyer_tax_id"]), A)
        self.assertEqual((fields["total"], fields["tax"], fields["subtotal"]), ("106.00", "6.00", "100.00"))
        self.assertEqual((fields["currency"], fields["document_type"]), ("CNY", "invoice"))

    def test_red_invoice_is_a_credit_note(self):
        _text, _source, _pages, fields = read(tagged_ofd(total="-106.00", tax="-6.00", subtotal="-100.00"))
        self.assertEqual(fields["total"], "-106.00")
        self.assertEqual(fields["document_type"], "credit_note")
        self.assertIn("报价、形式发票、贷项或无法识别的单据不能入账", review_issues(fields))
        _text, _source, _pages, marked = read(tagged_ofd(red=True))
        self.assertEqual(marked["document_type"], "credit_note")

    def test_missing_and_conflicting_tags_stay_blank(self):
        tags = {key: value for key, value in TAGS.items() if key != "IssueDate"}
        tags["TaxTotalAmount"] = "六元"
        _text, source, _pages, fields = read(ofd([value_page()], tags=tags))
        self.assertEqual(source, "OFD 解析")
        self.assertEqual(fields["date"], "")
        self.assertEqual(fields["tax"], "")
        self.assertIn("日期缺失或无效", review_issues(fields))

    def test_tags_without_number_fall_back_to_text(self):
        tags = {"SellerName": 11}
        _text, source, _pages, fields = read(ofd([value_page()], tags=tags))
        self.assertEqual(source, "OFD 文本")
        self.assertEqual(fields["number"], "")

    def test_archive_without_document_stays_unsupported(self):
        text, source, pages, fields = read(zip_with([("OFD.xml", b"<ofd/>")]))
        self.assertEqual((text, source, pages), ("", "OFD 原件", 0))
        self.assertEqual(fields["document_type"], "unsupported")

    def test_malformed_and_hostile_archives_fail_cleanly(self):
        root = (f'<ofd:OFD xmlns:ofd="{NS}"><ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml'
                '</ofd:DocRoot></ofd:DocBody></ofd:OFD>').encode()
        valid = tagged_ofd()
        cases = {
            "truncated": valid[:200],
            "traversal": zip_with([("OFD.xml", root), ("../evil.xml", b"<x/>")]),
            "absolute": zip_with([("OFD.xml", root), ("/etc/evil.xml", b"<x/>")]),
            "backslash": zip_with([("OFD.xml", root), ("Doc_0\\..\\evil.xml", b"<x/>")]),
            "duplicate": zip_with([("OFD.xml", root), ("OFD.xml", root)]),
            "dtd": zip_with([("OFD.xml", b'<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/passwd">]><x>&e;</x>')]),
            "not_xml": zip_with([("OFD.xml", b"<ofd:OFD><unclosed>")]),
            "big_member": zip_with([("OFD.xml", root),
                                    ("Doc_0/Document.xml", b"<a>" + b" " * 3_000_000 + b"</a>")]),
            "bomb": zip_with([("OFD.xml", root)] + [(f"Res/{i}.bin", b"\0" * 1_048_576) for i in range(260)]),
            "members": zip_with([("OFD.xml", root)] + [(f"Res/{i}", b"") for i in range(MAX_MEMBERS)]),
            "pages": ofd([[(1, 10, 10, "x")]] * 26),
        }
        for label, data in cases.items():
            with self.subTest(label):
                if label != "truncated":
                    self.assertEqual(sniff_document(data), "application/ofd")
                with self.assertRaises(OfdError) as caught:
                    read_ofd(data)
                self.assertRegex(str(caught.exception), r"[\u4e00-\u9fff]")
                self.assertLess(len(str(caught.exception)), 40)
        self.assertLess(len(cases["bomb"]), 2_000_000)

    def test_text_is_capped(self):
        rows = [(i, 10, i * 2, "长" * 400) for i in range(1, 600)]
        text, _source, _pages, _fields = read(ofd([rows]))
        self.assertLessEqual(len(text), 200_000)


class OfdServiceTest(unittest.TestCase):
    def setUp(self):
        self.data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(service, "DATA", self.data))
        self.enterContext(patch.object(service, "workers", Immediate()))
        self.web = self.enterContext(TestClient(service.app, base_url="http://127.0.0.1"))
        initialize_admin(self.web, self.data)

    def upload(self, name, data):
        response = self.web.post("/api/import", files={"file": (name, data, "application/octet-stream")})
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def detail(self, doc):
        response = self.web.get(f"/api/docs/{doc}/detail")
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_ofd_is_classified_approved_and_exported(self):
        client = self.web.post("/api/clients", json={"name": A[0], "tax_id": A[1]}).json()
        row = self.detail(self.upload("invoice.ofd", tagged_ofd())["id"])
        self.assertEqual(row["status"], "review")
        self.assertEqual(row["kind"], "application/ofd")
        self.assertEqual(row["source"], "OFD 解析")
        self.assertIn(NUMBER, row["raw"])
        self.assertEqual(row["fields"]["client_id"], str(client["id"]))
        self.assertEqual(row["fields"]["direction"], "purchase")
        self.assertEqual(row["issues"], [])
        saved = self.web.post(f"/api/docs/{row['id']}/review", json={
            "revision": row["revision"], "approve": True, "fields": row["fields"],
        })
        self.assertEqual(saved.status_code, 200, saved.text)
        self.assertEqual(self.detail(row["id"])["status"], "approved")
        table = list(csv.reader(io.StringIO(self.web.get("/api/export.csv").content.decode("utf-8-sig"))))
        self.assertEqual(len(table), 2)
        self.assertEqual(table[1][0], NUMBER)
        self.assertEqual(table[1][5], "106.00")
        self.assertEqual(table[1][10], A[0])
        original = self.web.get(f"/api/docs/{row['id']}/original")
        self.assertEqual(original.content, tagged_ofd())
        self.assertIn("attachment", original.headers["content-disposition"])

    def test_xml_then_ofd_become_one_row_with_attachment(self):
        first = self.upload("invoice.xml", einvoice(NUMBER))
        second = self.upload("invoice.ofd", tagged_ofd())
        ledger = self.detail(first["id"])
        linked = self.detail(second["id"])
        self.assertEqual(linked["status"], "linked")
        self.assertEqual([item["kind"] for item in ledger["attachments"]], ["application/ofd"])
        self.assertEqual([item["kind"] for item in ledger["originals"]], ["application/xml", "application/ofd"])
        listed = self.web.get("/api/docs").json()
        self.assertEqual(len([doc for doc in listed if doc["status"] in ("review", "approved")]), 1)
        again = self.upload("copy.ofd", tagged_ofd())
        self.assertEqual(again["result"], "duplicate")
        self.assertEqual(len(self.detail(first["id"])["attachments"]), 1)

    def test_ofd_then_xml_attaches_and_contradiction_is_flagged(self):
        first = self.upload("invoice.ofd", tagged_ofd())
        second = self.upload("invoice.xml", einvoice(NUMBER))
        self.assertEqual(self.detail(second["id"])["status"], "linked")
        self.assertEqual([item["kind"] for item in self.detail(first["id"])["attachments"]],
                         ["application/xml"])
        altered = einvoice(NUMBER).replace(b">106.00<", b">116.00<").replace(b">6.00<", b">16.00<")
        clash = self.upload("clash.xml", altered)
        self.assertEqual(self.detail(clash["id"])["status"], "mismatch")
        self.assertTrue(self.detail(first["id"])["mismatch"])

    def test_second_approved_copy_is_blocked_as_duplicate(self):
        first = self.detail(self.upload("a.ofd", tagged_ofd())["id"])
        self.web.post(f"/api/docs/{first['id']}/review", json={
            "revision": first["revision"], "approve": True, "fields": first["fields"],
        }).raise_for_status()
        # Different bytes, same invoice, no reliable pairing because the date is missing.
        tags = {key: value for key, value in TAGS.items() if key != "IssueDate"}
        copy = self.detail(self.upload("b.ofd", ofd([value_page()], tags=tags))["id"])
        self.assertEqual(copy["status"], "review")
        self.assertIn("同一供应商已有此编号的已复核单据", copy["issues"])

    def test_broken_ofd_row_fails_with_short_message(self):
        broken = tagged_ofd()[:300]
        stored = self.upload("broken.ofd", broken)
        row = self.detail(stored["id"])
        self.assertEqual(row["status"], "failed")
        self.assertEqual(row["detail"], "OFD 文件已损坏，无法读取")


if __name__ == "__main__":
    unittest.main()
